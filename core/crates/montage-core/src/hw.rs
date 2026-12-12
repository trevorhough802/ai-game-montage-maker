//! Hardware acceleration: find out what this machine can do and pick the
//! fastest working decoder and encoder.
//!
//! | Platform | Decode (analysis + export)         | Encode                                  |
//! |----------|------------------------------------|-----------------------------------------|
//! | Windows  | CUDA/NVDEC, QSV, D3D11VA            | NVENC (H.264/HEVC/AV1), QSV, AMF, x264   |
//! | Android  | MediaCodec                         | MediaCodec                              |
//! | Linux    | CUDA, VAAPI                        | NVENC, x264                             |
//! | macOS    | VideoToolbox                       | VideoToolbox                            |
//!
//! On an i9-14900K + NVIDIA setup the expected pick is NVDEC decode, NVENC
//! encode, and all 32 CPU threads for analysis and filtering. The 14900K's
//! integrated UHD 770 also offers Quick Sync, used as the fallback when no
//! NVIDIA GPU is present.
//!
//! Probing is split into a pure part ([`choose`]) that works on lists of names
//! and is unit-tested, and an FFmpeg part ([`probe_ffmpeg`]) that runs the
//! binary and test-encodes a few frames to make sure an encoder really works
//! (an NVENC build of FFmpeg on a PC without an NVIDIA GPU lists NVENC but
//! fails to open it).

use std::process::Stdio;

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum Codec {
    #[default]
    H264,
    Hevc,
    Av1,
}

impl Codec {
    pub fn as_str(&self) -> &'static str {
        match self {
            Codec::H264 => "h264",
            Codec::Hevc => "hevc",
            Codec::Av1 => "av1",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Vendor {
    Nvidia,
    IntelQsv,
    Amd,
    MediaCodec,
    VideoToolbox,
    Software,
}

/// An encoder FFmpeg can use, in our order of preference.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct EncoderChoice {
    pub ffmpeg_name: String,
    pub codec: Codec,
    pub vendor: Vendor,
    pub hardware: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DecoderChoice {
    /// Value for `-hwaccel`, `None` = software decode.
    pub hwaccel: Option<String>,
    pub vendor: Vendor,
    /// GPU scaling filter (`scale_cuda`, `scale_qsv`, `scale_vaapi`) that
    /// passed a test decode -> scale -> download on this machine. When set,
    /// analysis keeps frames on the GPU until they are analysis-sized.
    #[serde(default)]
    pub gpu_scale: Option<String>,
    /// A test export kept frames on the GPU from NVDEC through scaling and
    /// concat into NVENC. When set, export skips the GPU -> RAM -> GPU round
    /// trip for clips that need no CPU-only filter (blur, letterboxing).
    #[serde(default)]
    pub gpu_export: bool,
}

impl DecoderChoice {
    pub fn software() -> Self {
        DecoderChoice {
            hwaccel: None,
            vendor: Vendor::Software,
            gpu_scale: None,
            gpu_export: false,
        }
    }
}

/// GPU scaler that can follow `-hwaccel <hwaccel>` with frames left on the GPU.
pub fn gpu_scaler_for(hwaccel: &str) -> Option<&'static str> {
    match hwaccel {
        "cuda" => Some("scale_cuda"),
        "qsv" => Some("scale_qsv"),
        "vaapi" => Some("scale_vaapi"),
        _ => None,
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, Default)]
pub struct HwReport {
    pub os: String,
    pub cpu_threads: usize,
    pub ffmpeg_version: Option<String>,
    pub gpu_names: Vec<String>,
    pub hwaccels: Vec<String>,
    /// Encoders that passed a real test encode.
    pub working_encoders: Vec<EncoderChoice>,
    pub decoder: Option<DecoderChoice>,
    pub notes: Vec<String>,
}

impl HwReport {
    /// Best working encoder for `codec`, falling back to H.264.
    pub fn best_encoder(&self, codec: Codec) -> Option<&EncoderChoice> {
        self.working_encoders
            .iter()
            .find(|e| e.codec == codec)
            .or_else(|| {
                self.working_encoders
                    .iter()
                    .find(|e| e.codec == Codec::H264)
            })
    }
}

/// Encoders in order of preference per codec.
pub fn encoder_candidates(os: &str) -> Vec<EncoderChoice> {
    let e = |n: &str, c, v, hw| EncoderChoice {
        ffmpeg_name: n.into(),
        codec: c,
        vendor: v,
        hardware: hw,
    };
    use Codec::*;
    use Vendor::*;
    let mut out = vec![];
    for codec in [H264, Hevc, Av1] {
        let c = codec.as_str();
        match os {
            "android" => out.push(e(&format!("{c}_mediacodec"), codec, MediaCodec, true)),
            "macos" | "ios" => {
                if codec != Av1 {
                    out.push(e(&format!("{c}_videotoolbox"), codec, VideoToolbox, true))
                }
            }
            _ => {
                out.push(e(&format!("{c}_nvenc"), codec, Nvidia, true));
                out.push(e(&format!("{c}_qsv"), codec, IntelQsv, true));
                out.push(e(&format!("{c}_amf"), codec, Amd, true));
            }
        }
        let sw = match codec {
            H264 => "libx264",
            Hevc => "libx265",
            Av1 => "libsvtav1",
        };
        out.push(e(sw, codec, Software, false));
    }
    out
}

/// Pick the decoder from FFmpeg's `-hwaccels` list.
pub fn choose_decoder(os: &str, hwaccels: &[String], has_nvidia: bool) -> DecoderChoice {
    let has = |n: &str| hwaccels.iter().any(|h| h == n);
    let pick = |n: &str, v| DecoderChoice {
        hwaccel: Some(n.into()),
        vendor: v,
        gpu_scale: None,
        gpu_export: false,
    };
    match os {
        "android" if has("mediacodec") => pick("mediacodec", Vendor::MediaCodec),
        "macos" | "ios" if has("videotoolbox") => pick("videotoolbox", Vendor::VideoToolbox),
        _ if has_nvidia && has("cuda") => pick("cuda", Vendor::Nvidia),
        "windows" if has("qsv") => pick("qsv", Vendor::IntelQsv),
        "windows" if has("d3d11va") => pick("d3d11va", Vendor::Software),
        "linux" if has("vaapi") => pick("vaapi", Vendor::Software),
        _ => DecoderChoice::software(),
    }
}

/// Keep candidates FFmpeg lists, in preference order.
pub fn choose(os: &str, listed_encoders: &[String]) -> Vec<EncoderChoice> {
    encoder_candidates(os)
        .into_iter()
        .filter(|c| listed_encoders.iter().any(|l| l == &c.ffmpeg_name))
        .collect()
}

pub fn current_os() -> &'static str {
    std::env::consts::OS
}

pub fn cpu_threads() -> usize {
    std::thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(1)
}

fn run(cmd: &str, args: &[&str]) -> Option<String> {
    let out = crate::media::command(cmd)
        .args(args)
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .output()
        .ok()?;
    out.status
        .success()
        .then(|| String::from_utf8_lossy(&out.stdout).into_owned())
}

fn nvidia_gpus() -> Vec<String> {
    run(
        "nvidia-smi",
        &["--query-gpu=name,driver_version", "--format=csv,noheader"],
    )
    .map(|s| {
        s.lines()
            .map(|l| l.trim().to_string())
            .filter(|l| !l.is_empty())
            .collect()
    })
    .unwrap_or_default()
}

/// Parse `ffmpeg -encoders` output into encoder names.
pub fn parse_encoders(text: &str) -> Vec<String> {
    text.lines()
        .filter_map(|l| {
            let l = l.trim_start();
            let mut it = l.split_whitespace();
            let flags = it.next()?;
            let name = it.next()?;
            (flags.len() == 6 && flags.starts_with('V') && !name.contains('='))
                .then(|| name.to_string())
        })
        .collect()
}

/// Parse `ffmpeg -hwaccels` output.
pub fn parse_hwaccels(text: &str) -> Vec<String> {
    text.lines()
        .map(str::trim)
        .filter(|l| !l.is_empty() && !l.ends_with(':'))
        .map(String::from)
        .collect()
}

/// Encode a few frames with `encoder` to check it really works on this machine.
pub fn test_encoder(ffmpeg: &str, encoder: &str) -> bool {
    crate::media::command(ffmpeg)
        .args([
            "-hide_banner",
            "-loglevel",
            "error",
            "-f",
            "lavfi",
            "-i",
            "color=c=black:s=256x256:r=30:d=0.2",
            "-pix_fmt",
            "yuv420p",
            "-c:v",
            encoder,
            "-f",
            "null",
            "-",
        ])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .map(|s| s.success())
        .unwrap_or(false)
}

/// Decode a tiny H.264 clip with `-hwaccel <hwaccel>` to check it works.
pub fn test_decoder(ffmpeg: &str, hwaccel: &str) -> bool {
    test_decode(ffmpeg, &["-hwaccel", hwaccel], None).unwrap_or(true)
}

/// Check that frames can stay on the GPU through decode and scaling, the way
/// analysis uses them (see `media::analysis_decode_args`).
pub fn test_gpu_scale(ffmpeg: &str, hwaccel: &str, scaler: &str) -> bool {
    let surface = match hwaccel {
        "qsv" => "qsv",
        "vaapi" => "vaapi",
        _ => "cuda",
    };
    let vf = format!("fps=10,{scaler}=w=160:h=90,hwdownload,format=nv12,format=rgb24");
    test_decode(
        ffmpeg,
        &[
            "-hwaccel",
            hwaccel,
            "-hwaccel_output_format",
            surface,
            "-extra_hw_frames",
            "4",
        ],
        Some(&vf),
    )
    .unwrap_or(false)
}

/// Decode a generated H.264 clip with `input_args`. `None` when no sample
/// clip can be made (no libx264 in this FFmpeg).
fn test_decode(ffmpeg: &str, input_args: &[&str], vf: Option<&str>) -> Option<bool> {
    static SEQ: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
    let tmp = std::env::temp_dir().join(format!(
        "gmm-hwtest-{}-{}.mp4",
        std::process::id(),
        SEQ.fetch_add(1, std::sync::atomic::Ordering::Relaxed)
    ));
    let made = crate::media::command(ffmpeg)
        .args([
            "-hide_banner",
            "-loglevel",
            "error",
            "-y",
            "-f",
            "lavfi",
            "-i",
            "testsrc2=s=320x240:r=30:d=0.3",
            "-pix_fmt",
            "yuv420p",
            "-c:v",
            "libx264",
        ])
        .arg(&tmp)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .map(|s| s.success())
        .unwrap_or(false);
    if !made {
        return None;
    }
    let mut cmd = crate::media::command(ffmpeg);
    cmd.args(["-hide_banner", "-loglevel", "error"])
        .args(input_args)
        .arg("-i")
        .arg(&tmp);
    if let Some(vf) = vf {
        cmd.args(["-vf", vf]);
    }
    let ok = cmd
        .args(["-f", "null", "-"])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .output()
        .map(|o| o.status.success() && o.stderr.is_empty())
        .unwrap_or(false);
    let _ = std::fs::remove_file(&tmp);
    Some(ok)
}

/// Full probe using an FFmpeg binary.
pub fn probe_ffmpeg(ffmpeg: &str) -> HwReport {
    let os = current_os().to_string();
    let mut report = HwReport {
        os: os.clone(),
        cpu_threads: cpu_threads(),
        ..Default::default()
    };
    report.ffmpeg_version =
        run(ffmpeg, &["-hide_banner", "-version"]).and_then(|s| s.lines().next().map(String::from));
    if report.ffmpeg_version.is_none() {
        report.notes.push(format!(
            "FFmpeg not found at '{ffmpeg}'. Export and analysis need it."
        ));
        return report;
    }
    report.gpu_names = nvidia_gpus();
    let has_nvidia = !report.gpu_names.is_empty();
    let encoders = run(ffmpeg, &["-hide_banner", "-encoders"])
        .map(|s| parse_encoders(&s))
        .unwrap_or_default();
    report.hwaccels = run(ffmpeg, &["-hide_banner", "-hwaccels"])
        .map(|s| parse_hwaccels(&s))
        .unwrap_or_default();
    for cand in choose(&os, &encoders) {
        if cand.vendor == Vendor::Nvidia && !has_nvidia {
            continue;
        }
        if test_encoder(ffmpeg, &cand.ffmpeg_name) {
            report.working_encoders.push(cand);
        } else if cand.hardware {
            report.notes.push(format!(
                "{} is listed but failed a test encode",
                cand.ffmpeg_name
            ));
        }
    }
    let mut decoder = choose_decoder(&os, &report.hwaccels, has_nvidia);
    if let Some(hw) = decoder.hwaccel.clone() {
        if !test_decoder(ffmpeg, &hw) {
            report.notes.push(format!(
                "hardware decode '{hw}' failed a test decode; using CPU decode"
            ));
            decoder = DecoderChoice::software();
        } else if let Some(scaler) = gpu_scaler_for(&hw) {
            if test_gpu_scale(ffmpeg, &hw, scaler) {
                decoder.gpu_scale = Some(scaler.to_string());
            } else {
                report.notes.push(format!(
                    "{scaler} is unavailable; analysis frames are scaled on the CPU"
                ));
            }
        }
    }
    if decoder.gpu_scale.as_deref() == Some("scale_cuda")
        && report
            .working_encoders
            .iter()
            .any(|e| e.ffmpeg_name == "h264_nvenc")
    {
        decoder.gpu_export = crate::export::test_gpu_export(ffmpeg, &decoder);
        if !decoder.gpu_export {
            report
                .notes
                .push("GPU-resident export failed a test; export filters run on the CPU".into());
        }
    }
    report.decoder = Some(decoder);
    if !report.working_encoders.iter().any(|e| e.hardware) {
        report
            .notes
            .push("No hardware encoder available; exports use the CPU.".into());
    }
    report
}

#[cfg(test)]
mod tests {
    use super::*;

    fn s(v: &[&str]) -> Vec<String> {
        v.iter().map(|x| x.to_string()).collect()
    }

    #[test]
    fn windows_prefers_nvenc_then_qsv() {
        let listed = s(&[
            "libx264",
            "h264_qsv",
            "h264_nvenc",
            "hevc_nvenc",
            "av1_nvenc",
        ]);
        let c = choose("windows", &listed);
        assert_eq!(c[0].ffmpeg_name, "h264_nvenc");
        assert_eq!(c[1].ffmpeg_name, "h264_qsv");
        assert_eq!(c[2].ffmpeg_name, "libx264");
        assert!(c.iter().any(|e| e.ffmpeg_name == "av1_nvenc"));
    }

    #[test]
    fn android_uses_mediacodec() {
        let c = choose(
            "android",
            &s(&["h264_mediacodec", "hevc_mediacodec", "libx264"]),
        );
        assert_eq!(c[0].vendor, Vendor::MediaCodec);
        let d = choose_decoder("android", &s(&["mediacodec"]), false);
        assert_eq!(d.hwaccel.as_deref(), Some("mediacodec"));
    }

    #[test]
    fn decoder_falls_back() {
        assert_eq!(
            choose_decoder("windows", &s(&["cuda", "qsv", "d3d11va"]), true)
                .hwaccel
                .as_deref(),
            Some("cuda")
        );
        assert_eq!(
            choose_decoder("windows", &s(&["cuda", "qsv", "d3d11va"]), false)
                .hwaccel
                .as_deref(),
            Some("qsv")
        );
        assert_eq!(choose_decoder("linux", &[], false).hwaccel, None);
    }

    #[test]
    fn parses_encoder_list() {
        let text = " V....D h264_nvenc           NVIDIA NVENC H.264 encoder (codec h264)\n A....D aac   AAC\n V....D libx264              libx264 H.264";
        assert_eq!(parse_encoders(text), s(&["h264_nvenc", "libx264"]));
    }
}
