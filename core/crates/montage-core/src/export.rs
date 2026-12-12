//! Render planning and execution.
//!
//! The montage is rendered by FFmpeg in one pass:
//!
//! ```text
//!  -ss in -t dur -i clip1 ─► [blur regions] ─► scale/pad/fps ─┐
//!  -ss in -t dur -i clip2 ─► [blur regions] ─► scale/pad/fps ─┼─► concat ─► encoder (NVENC/QSV/MediaCodec/x264)
//!  ...                                                       ─┘
//! ```
//!
//! Every clip is its own input with input-side seeking, so a 3-hour recording
//! is never decoded from the beginning. Hardware decode is enabled per input.
//! [`plan`] is a pure function (tested without FFmpeg); [`run`] executes a plan
//! and reports progress.

use std::collections::BTreeMap;
use std::io::{BufRead, BufReader};
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::atomic::{AtomicBool, Ordering};

use serde::{Deserialize, Serialize};

use crate::blur::{BlurRegion, BlurStyle};
use crate::geometry::NormRect;
use crate::hw::{Codec, DecoderChoice, EncoderChoice, Vendor};
use crate::media::{MediaInfo, Progress};
use crate::montage::TimelineClip;
use crate::{Error, Result};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct ExportSettings {
    pub codec: Codec,
    /// `None` = size of the first clip's source.
    pub width: Option<u32>,
    pub height: Option<u32>,
    /// `None` = 60 fps.
    pub fps: Option<f64>,
    /// 0 (smallest) ..= 100 (best).
    pub quality: u8,
    pub audio_bitrate_kbps: u32,
    /// Force a specific FFmpeg encoder (power users).
    pub encoder_override: Option<String>,
    /// Use hardware decoding for inputs when available.
    pub hw_decode: bool,
}

impl Default for ExportSettings {
    fn default() -> Self {
        ExportSettings {
            codec: Codec::H264,
            width: None,
            height: None,
            fps: None,
            quality: 80,
            audio_bitrate_kbps: 192,
            encoder_override: None,
            hw_decode: true,
        }
    }
}

/// What a clip needs from its source media.
pub struct ClipSource<'a> {
    pub path: &'a Path,
    pub info: &'a MediaInfo,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ExportPlan {
    /// Arguments after the `ffmpeg` executable.
    pub args: Vec<String>,
    pub duration_s: f64,
    pub encoder: String,
    pub width: u32,
    pub height: u32,
    pub fps: f64,
    /// Video frames stay in GPU memory from decode to encode.
    #[serde(default)]
    pub gpu_frames: bool,
}

fn n(v: f64) -> String {
    let s = format!("{v:.4}");
    let s = s.trim_end_matches('0').trim_end_matches('.');
    if s.is_empty() || s == "-0" {
        "0".into()
    } else {
        s.into()
    }
}

fn crop_expr(r: &NormRect) -> String {
    // Expressions keep this independent of the source resolution; values are
    // forced even for 4:2:0 chroma.
    format!(
        "crop=w='2*trunc(iw*{w}/2)':h='2*trunc(ih*{h}/2)':x='2*trunc(iw*{x}/2)':y='2*trunc(ih*{y}/2)'",
        w = n(r.w as f64), h = n(r.h as f64), x = n(r.x as f64), y = n(r.y as f64)
    )
}

/// Map 0..100 quality to encoder-specific arguments.
pub fn encoder_args(
    enc: &EncoderChoice,
    quality: u8,
    width: u32,
    height: u32,
    fps: f64,
) -> Vec<String> {
    let q = quality.min(100) as f64 / 100.0;
    let cq = (35.0 - 20.0 * q).round() as u32; // 35 (small) .. 15 (best)
                                               // Bitrate model for encoders without a constant-quality mode.
    let bits = (width as f64 * height as f64 * fps * (0.05 + 0.15 * q)) as u64;
    let s = |v: &[&str]| v.iter().map(|x| x.to_string()).collect::<Vec<_>>();
    let mut a = s(&["-c:v", &enc.ffmpeg_name]);
    a.extend(match (enc.vendor, enc.ffmpeg_name.as_str()) {
        (Vendor::Nvidia, _) => s(&[
            "-preset",
            "p5",
            "-tune",
            "hq",
            "-rc",
            "vbr",
            "-cq",
            &cq.to_string(),
            "-b:v",
            "0",
            "-spatial-aq",
            "1",
        ]),
        (Vendor::IntelQsv, _) => s(&["-preset", "slow", "-global_quality", &cq.to_string()]),
        (Vendor::Amd, _) => s(&[
            "-quality",
            "quality",
            "-rc",
            "cqp",
            "-qp_i",
            &cq.to_string(),
            "-qp_p",
            &cq.to_string(),
        ]),
        (Vendor::MediaCodec, _) => s(&["-b:v", &bits.to_string()]),
        (Vendor::VideoToolbox, _) => s(&["-q:v", &((q * 100.0).round() as u32).max(1).to_string()]),
        (Vendor::Software, "libsvtav1") => s(&["-preset", "8", "-crf", &(cq + 10).to_string()]),
        (Vendor::Software, _) => s(&["-preset", "medium", "-crf", &cq.to_string()]),
    });
    a
}

fn blur_chain(
    graph: &mut Vec<String>,
    mut cur: String,
    label_prefix: &str,
    regions: &[&BlurRegion],
    clip: &TimelineClip,
) -> String {
    let mut k = 0;
    for r in regions {
        for seg in r.segments(clip.in_s, clip.out_s, 0.2) {
            let (s, e) = (seg.start_s - clip.in_s, seg.end_s - clip.in_s);
            let enable = format!("between(t,{},{})", n(s), n(e));
            let next = format!("{label_prefix}b{k}");
            let strength = r.strength.clamp(1, 100) as f64;
            match r.style {
                BlurStyle::Redact => graph.push(format!(
                    "[{cur}]drawbox=x='iw*{x}':y='ih*{y}':w='iw*{w}':h='ih*{h}':color=black:t=fill:enable='{enable}'[{next}]",
                    x = n(seg.rect.x as f64), y = n(seg.rect.y as f64), w = n(seg.rect.w as f64), h = n(seg.rect.h as f64)
                )),
                style => {
                    let effect = match style {
                        BlurStyle::Pixelate => {
                            let px = (4.0 + strength * 0.6).round() as u32;
                            format!("pixelize=width={px}:height={px}")
                        }
                        _ => format!("gblur=sigma={}", n(2.0 + strength * 0.5)),
                    };
                    graph.push(format!(
                        "[{cur}]split=2[{next}m][{next}c];[{next}c]{crop},{effect}[{next}f];[{next}m][{next}f]overlay=x='2*trunc(main_w*{x}/2)':y='2*trunc(main_h*{y}/2)':enable='{enable}'[{next}]",
                        crop = crop_expr(&seg.rect),
                        x = n(seg.rect.x as f64), y = n(seg.rect.y as f64)
                    ));
                }
            }
            cur = next;
            k += 1;
        }
    }
    cur
}

/// atempo only accepts 0.5..=2.0, so chain it for other speeds.
fn atempo_chain(speed: f64) -> String {
    let mut s = speed;
    let mut parts = vec![];
    while s > 2.0 {
        parts.push("atempo=2".to_string());
        s /= 2.0;
    }
    while s < 0.5 {
        parts.push("atempo=0.5".to_string());
        s /= 0.5;
    }
    parts.push(format!("atempo={}", n(s)));
    parts.join(",")
}

/// Build the FFmpeg command for a timeline.
pub fn plan(
    timeline: &[TimelineClip],
    sources: &BTreeMap<String, ClipSource<'_>>,
    blur: &[BlurRegion],
    settings: &ExportSettings,
    encoder: &EncoderChoice,
    decoder: Option<&DecoderChoice>,
    output: &Path,
) -> Result<ExportPlan> {
    if timeline.is_empty() {
        return Err(Error::Other("the timeline is empty".into()));
    }
    let first = sources
        .get(&timeline[0].media_id)
        .ok_or_else(|| Error::NotFound(format!("media '{}'", timeline[0].media_id)))?;
    let width = settings.width.unwrap_or(first.info.width).max(2) & !1;
    let height = settings.height.unwrap_or(first.info.height).max(2) & !1;
    let fps = settings.fps.unwrap_or(60.0);
    let hwaccel = decoder
        .filter(|_| settings.hw_decode)
        .and_then(|d| d.hwaccel.as_deref());
    // Frames stay in GPU memory from decode to NVENC (see `gpu_export`).
    let gpu = settings.hw_decode
        && hwaccel == Some("cuda")
        && decoder.is_some_and(|d| d.gpu_export)
        && encoder.vendor == Vendor::Nvidia;

    let mut args: Vec<String> = [
        "-hide_banner",
        "-y",
        "-nostdin",
        "-loglevel",
        "error",
        "-progress",
        "pipe:1",
        "-nostats",
    ]
    .iter()
    .map(|s| s.to_string())
    .collect();
    if gpu {
        args.extend(
            ["-init_hw_device", "cuda=gmm", "-filter_hw_device", "gmm"]
                .iter()
                .map(|s| s.to_string()),
        );
    }
    let mut graph: Vec<String> = vec![];
    let mut concat_inputs = String::new();
    let mut duration = 0.0;

    for (i, clip) in timeline.iter().enumerate() {
        let src = sources
            .get(&clip.media_id)
            .ok_or_else(|| Error::NotFound(format!("media '{}'", clip.media_id)))?;
        let len = (clip.out_s - clip.in_s).max(0.0);
        if len <= 0.0 {
            return Err(Error::Other(format!("clip {} has no length", clip.id)));
        }
        let speed = (clip.speed as f64).clamp(0.1, 10.0);
        let regions: Vec<&BlurRegion> = blur
            .iter()
            .filter(|b| b.media_id == clip.media_id && b.enabled)
            .filter(|b| !b.segments(clip.in_s, clip.out_s, 0.2).is_empty())
            .collect();
        // A clip can stay on the GPU when it needs only scaling: no blur and
        // the same aspect ratio as the output (letterboxing needs `pad`, which
        // has no CUDA version in the FFmpeg releases we ship).
        let same_aspect =
            src.info.width as u64 * height as u64 == src.info.height as u64 * width as u64;
        let clip_on_gpu = gpu && regions.is_empty() && same_aspect && src.info.width > 0;
        if let Some(hw) = hwaccel {
            args.extend(["-hwaccel".into(), hw.into()]);
            if gpu {
                args.extend(["-hwaccel_device".into(), "gmm".into()]);
            }
            if clip_on_gpu {
                args.extend([
                    "-hwaccel_output_format".into(),
                    "cuda".into(),
                    "-extra_hw_frames".into(),
                    "8".into(),
                ]);
            }
        }
        args.extend([
            "-ss".into(),
            n(clip.in_s),
            "-t".into(),
            n(len),
            "-i".into(),
            src.path.to_string_lossy().into_owned(),
        ]);

        let speed_v = if (speed - 1.0).abs() > 1e-6 {
            format!(",setpts=PTS/{}", n(speed))
        } else {
            String::new()
        };
        if clip_on_gpu {
            graph.push(format!(
                "[{i}:v]setpts=PTS-STARTPTS,scale_cuda=w={width}:h={height}:format=nv12,setsar=1{speed_v},fps={f}[v{i}]",
                f = n(fps)
            ));
        } else {
            graph.push(format!("[{i}:v]setpts=PTS-STARTPTS,format=yuv420p[v{i}s]"));
            let blurred = blur_chain(
                &mut graph,
                format!("v{i}s"),
                &format!("v{i}"),
                &regions,
                clip,
            );
            // In GPU mode every concat input must be a CUDA frame.
            let tail = if gpu {
                "format=nv12,hwupload"
            } else {
                "format=yuv420p"
            };
            graph.push(format!(
                "[{blurred}]scale={width}:{height}:force_original_aspect_ratio=decrease,pad={width}:{height}:(ow-iw)/2:(oh-ih)/2,setsar=1{speed_v},fps={f},{tail}[v{i}]",
                f = n(fps)
            ));
        }
        let out_len = len / speed;
        if src.info.has_audio {
            let tempo = if (speed - 1.0).abs() > 1e-6 {
                format!(",{}", atempo_chain(speed))
            } else {
                String::new()
            };
            graph.push(format!(
                "[{i}:a]asetpts=PTS-STARTPTS,aresample=48000,aformat=sample_fmts=fltp:channel_layouts=stereo{tempo},apad,atrim=0:{d}[a{i}]",
                d = n(out_len)
            ));
        } else {
            graph.push(format!(
                "anullsrc=r=48000:cl=stereo,atrim=0:{d},aformat=sample_fmts=fltp[a{i}]",
                d = n(out_len)
            ));
        }
        concat_inputs.push_str(&format!("[v{i}][a{i}]"));
        duration += out_len;
    }
    graph.push(format!(
        "{concat_inputs}concat=n={}:v=1:a=1[outv][outa]",
        timeline.len()
    ));

    args.extend(["-filter_complex".into(), graph.join(";")]);
    args.extend([
        "-map".into(),
        "[outv]".into(),
        "-map".into(),
        "[outa]".into(),
    ]);
    args.extend(encoder_args(encoder, settings.quality, width, height, fps));
    if !gpu {
        // On the GPU path NVENC reads the CUDA frames (NV12) directly.
        args.extend(["-pix_fmt".into(), "yuv420p".into()]);
    }
    args.extend([
        "-c:a".into(),
        "aac".into(),
        "-b:a".into(),
        format!("{}k", settings.audio_bitrate_kbps),
    ]);
    args.extend(["-movflags".into(), "+faststart".into()]);
    args.push(output.to_string_lossy().into_owned());

    Ok(ExportPlan {
        args,
        duration_s: duration,
        encoder: encoder.ffmpeg_name.clone(),
        width,
        height,
        fps,
        gpu_frames: gpu,
    })
}

/// Render a tiny two-clip montage the way [`plan`] does with `gpu_export`
/// on (one clip kept on the GPU, one blurred on the CPU and uploaded) to
/// prove this FFmpeg build, driver and GPU support it.
pub fn test_gpu_export(ffmpeg: &str, decoder: &DecoderChoice) -> bool {
    let dir = std::env::temp_dir();
    let id = std::process::id();
    let src = dir.join(format!("gmm-gpuexp-{id}.mp4"));
    let out = dir.join(format!("gmm-gpuexp-{id}-out.mp4"));
    let made = crate::media::command(ffmpeg)
        .args([
            "-hide_banner",
            "-loglevel",
            "error",
            "-y",
            "-f",
            "lavfi",
            "-i",
            "testsrc2=s=320x180:r=30:d=1",
            "-pix_fmt",
            "yuv420p",
            "-c:v",
            "libx264",
        ])
        .arg(&src)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .map(|s| s.success())
        .unwrap_or(false);
    if !made {
        return false;
    }
    let info = MediaInfo {
        duration_s: 1.0,
        width: 320,
        height: 180,
        fps: 30.0,
        video_codec: "h264".into(),
        has_audio: false,
        pix_fmt: "yuv420p".into(),
    };
    let mut sources = BTreeMap::new();
    sources.insert(
        "m".to_string(),
        ClipSource {
            path: &src,
            info: &info,
        },
    );
    let clip = |id: &str, a: f64, b: f64| TimelineClip {
        id: id.into(),
        media_id: "m".into(),
        in_s: a,
        out_s: b,
        speed: 1.0,
        title: String::new(),
        score: 0.0,
        moment_ids: vec![],
        locked: false,
    };
    let timeline = vec![clip("a", 0.0, 0.4), clip("b", 0.5, 0.9)];
    let blur = vec![BlurRegion::new_static(
        "t",
        "m",
        0.5,
        0.9,
        NormRect::new(0.1, 0.1, 0.3, 0.3),
    )];
    let enc = EncoderChoice {
        ffmpeg_name: "h264_nvenc".into(),
        codec: Codec::H264,
        vendor: Vendor::Nvidia,
        hardware: true,
    };
    let settings = ExportSettings {
        width: Some(256),
        height: Some(144),
        fps: Some(30.0),
        ..Default::default()
    };
    let mut dec = decoder.clone();
    dec.gpu_export = true;
    let ok = plan(
        &timeline,
        &sources,
        &blur,
        &settings,
        &enc,
        Some(&dec),
        &out,
    )
    .ok()
    .filter(|p| p.gpu_frames)
    .and_then(|p| {
        crate::media::command(ffmpeg)
            .args(&p.args)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .ok()
    })
    .map(|s| s.success())
    .unwrap_or(false)
        && std::fs::metadata(&out)
            .map(|m| m.len() > 0)
            .unwrap_or(false);
    let _ = std::fs::remove_file(&src);
    let _ = std::fs::remove_file(&out);
    ok
}

/// Run a plan, reporting progress. Returns the output path.
pub fn run(
    ffmpeg: &Path,
    plan: &ExportPlan,
    output: &Path,
    progress: Progress<'_>,
    cancel: &AtomicBool,
) -> Result<PathBuf> {
    let mut child = crate::media::command(ffmpeg)
        .args(&plan.args)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| Error::Media(format!("could not run ffmpeg: {e}")))?;
    let stderr = child.stderr.take().unwrap();
    let err_thread = std::thread::spawn(move || {
        let mut s = String::new();
        let _ = std::io::Read::read_to_string(&mut BufReader::new(stderr), &mut s);
        s
    });
    let stdout = child.stdout.take().unwrap();
    let mut speed = String::new();
    for line in BufReader::new(stdout).lines().map_while(|l| l.ok()) {
        if cancel.load(Ordering::Relaxed) {
            let _ = child.kill();
            let _ = child.wait();
            return Err(Error::Other("cancelled".into()));
        }
        if let Some(v) = line.strip_prefix("speed=") {
            let v = v.trim();
            if v != "N/A" {
                speed = format!(" · {} realtime", v);
            }
        }
        if let Some(us) = line
            .strip_prefix("out_time_us=")
            .and_then(|v| v.trim().parse::<f64>().ok())
        {
            let p = (us / 1e6 / plan.duration_s.max(0.001)).clamp(0.0, 1.0) as f32;
            progress(p, &format!("Rendering{speed}"));
        }
    }
    let status = child.wait().map_err(|e| Error::Media(e.to_string()))?;
    let err = err_thread.join().unwrap_or_default();
    if !status.success() {
        return Err(Error::Media(format!("ffmpeg failed: {}", err.trim())));
    }
    progress(1.0, "Done");
    Ok(output.to_path_buf())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn enc(name: &str, vendor: Vendor) -> EncoderChoice {
        EncoderChoice {
            ffmpeg_name: name.into(),
            codec: Codec::H264,
            vendor,
            hardware: vendor != Vendor::Software,
        }
    }

    #[test]
    fn plan_has_inputs_blur_and_nvenc() {
        let info = MediaInfo {
            duration_s: 600.0,
            width: 1920,
            height: 1080,
            fps: 60.0,
            video_codec: "h264".into(),
            has_audio: true,
            pix_fmt: "yuv420p".into(),
        };
        let p = PathBuf::from("/videos/match.mp4");
        let mut sources = BTreeMap::new();
        sources.insert(
            "v1".to_string(),
            ClipSource {
                path: &p,
                info: &info,
            },
        );
        let clips = vec![
            TimelineClip {
                id: "c1".into(),
                media_id: "v1".into(),
                in_s: 10.0,
                out_s: 20.0,
                speed: 1.0,
                title: String::new(),
                score: 0.0,
                moment_ids: vec![],
                locked: false,
            },
            TimelineClip {
                id: "c2".into(),
                media_id: "v1".into(),
                in_s: 100.0,
                out_s: 104.0,
                speed: 0.5,
                title: String::new(),
                score: 0.0,
                moment_ids: vec![],
                locked: false,
            },
        ];
        let blur = vec![BlurRegion::new_static(
            "b",
            "v1",
            0.0,
            15.0,
            NormRect::new(0.0, 0.55, 0.3, 0.25),
        )];
        let dec = DecoderChoice {
            hwaccel: Some("cuda".into()),
            vendor: Vendor::Nvidia,
            gpu_scale: None,
            gpu_export: false,
        };
        let plan = plan(
            &clips,
            &sources,
            &blur,
            &ExportSettings::default(),
            &enc("h264_nvenc", Vendor::Nvidia),
            Some(&dec),
            Path::new("/out/m.mp4"),
        )
        .unwrap();
        let joined = plan.args.join(" ");
        assert!(joined.contains("-hwaccel cuda -ss 10 -t 10 -i /videos/match.mp4"));
        assert!(joined.contains("-ss 100 -t 4 -i"));
        assert!(
            joined.contains("between(t,0,5)"),
            "blur limited to source 10..15 -> clip 0..5"
        );
        assert!(joined.contains("h264_nvenc"));
        assert!(joined.contains("atempo=0.5"));
        assert!((plan.duration_s - 18.0).abs() < 1e-9);
        // Blur only applies to the first clip.
        let fc = &plan.args[plan
            .args
            .iter()
            .position(|a| a == "-filter_complex")
            .unwrap()
            + 1];
        assert_eq!(fc.matches("gblur").count(), 1);
    }

    #[test]
    fn gpu_plan_keeps_unblurred_clips_on_the_gpu() {
        let info = MediaInfo {
            duration_s: 600.0,
            width: 2560,
            height: 1440,
            fps: 60.0,
            video_codec: "h264".into(),
            has_audio: false,
            pix_fmt: "yuv420p".into(),
        };
        let p = PathBuf::from("/v.mp4");
        let mut sources = BTreeMap::new();
        sources.insert(
            "v1".to_string(),
            ClipSource {
                path: &p,
                info: &info,
            },
        );
        let clip = |id: &str, a: f64, b: f64| TimelineClip {
            id: id.into(),
            media_id: "v1".into(),
            in_s: a,
            out_s: b,
            speed: 1.0,
            title: String::new(),
            score: 0.0,
            moment_ids: vec![],
            locked: false,
        };
        let clips = vec![clip("a", 10.0, 20.0), clip("b", 100.0, 104.0)];
        let blur = vec![BlurRegion::new_static(
            "b",
            "v1",
            99.0,
            200.0,
            NormRect::new(0.0, 0.0, 0.2, 0.2),
        )];
        let dec = DecoderChoice {
            hwaccel: Some("cuda".into()),
            vendor: Vendor::Nvidia,
            gpu_scale: Some("scale_cuda".into()),
            gpu_export: true,
        };
        let settings = ExportSettings {
            width: Some(1920),
            height: Some(1080),
            ..Default::default()
        };
        let nv = enc("h264_nvenc", Vendor::Nvidia);
        let out = Path::new("/o.mp4");
        let gpu = plan(&clips, &sources, &blur, &settings, &nv, Some(&dec), out).unwrap();
        assert!(gpu.gpu_frames);
        let j = gpu.args.join(" ");
        assert!(j.contains("-init_hw_device cuda=gmm -filter_hw_device gmm"));
        assert!(j.contains(
            "-hwaccel cuda -hwaccel_device gmm -hwaccel_output_format cuda -extra_hw_frames 8 -ss 10 "
        ));
        assert!(j.contains("-hwaccel cuda -hwaccel_device gmm -ss 100 "));
        assert!(j.contains(
            "[0:v]setpts=PTS-STARTPTS,scale_cuda=w=1920:h=1080:format=nv12,setsar=1,fps=60[v0]"
        ));
        assert!(
            j.contains("format=nv12,hwupload[v1]"),
            "blurred clip is uploaded"
        );
        assert!(!j.contains("-pix_fmt"));

        // Same project without the verified GPU path: the old CPU graph.
        let mut cpu_dec = dec.clone();
        cpu_dec.gpu_export = false;
        let cpu = plan(&clips, &sources, &blur, &settings, &nv, Some(&cpu_dec), out).unwrap();
        assert!(!cpu.gpu_frames);
        let j = cpu.args.join(" ");
        assert!(!j.contains("scale_cuda") && !j.contains("hwupload"));
        assert!(j.contains("-pix_fmt yuv420p"));
        // Letterboxed sources need pad, so they stay on the CPU path.
        let wide = MediaInfo {
            width: 3440,
            ..info.clone()
        };
        let mut s2 = BTreeMap::new();
        s2.insert(
            "v1".to_string(),
            ClipSource {
                path: &p,
                info: &wide,
            },
        );
        let lb = plan(&clips, &s2, &[], &settings, &nv, Some(&dec), out).unwrap();
        assert!(!lb.args.join(" ").contains("scale_cuda"));
    }

    #[test]
    fn atempo_chains_for_extreme_speeds() {
        assert_eq!(atempo_chain(4.0), "atempo=2,atempo=2");
        assert_eq!(atempo_chain(0.25), "atempo=0.5,atempo=0.5");
    }

    #[test]
    fn quality_maps_per_vendor() {
        let a = encoder_args(&enc("libx264", Vendor::Software), 100, 1920, 1080, 60.0);
        assert_eq!(a[a.len() - 1], "15");
        let a = encoder_args(
            &enc("h264_mediacodec", Vendor::MediaCodec),
            50,
            1920,
            1080,
            60.0,
        );
        assert!(a.contains(&"-b:v".to_string()));
    }
}
