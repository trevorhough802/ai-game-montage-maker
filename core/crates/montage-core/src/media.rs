//! Media access through FFmpeg.
//!
//! The desktop build ships (or finds) `ffmpeg`/`ffprobe` binaries; the Android
//! build bundles an FFmpeg compiled with MediaCodec. Both talk to this module
//! through pipes, which keeps licensing simple (LGPL FFmpeg as a separate
//! process) and lets one crashed decode not take down the app.
//!
//! [`MediaBackend`] is the seam for a future in-process backend (e.g. NDK
//! `AMediaCodec` on Android or NVDEC via the Video Codec SDK on Windows).

use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc::{sync_channel, Receiver};

use serde::{Deserialize, Serialize};

use crate::detect::{Analysis, Analyzer, Frame};
use crate::hw::DecoderChoice;
use crate::{Error, Result};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct MediaInfo {
    pub duration_s: f64,
    pub width: u32,
    pub height: u32,
    pub fps: f64,
    pub video_codec: String,
    pub has_audio: bool,
    /// Decoded pixel format (e.g. `yuv420p`, `yuv420p10le`). Decides whether
    /// frames can be scaled on the GPU before download. Empty when unknown.
    #[serde(default)]
    pub pix_fmt: String,
}

/// Where to find the FFmpeg tools.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct FfmpegPaths {
    pub ffmpeg: PathBuf,
    pub ffprobe: PathBuf,
}

impl Default for FfmpegPaths {
    fn default() -> Self {
        FfmpegPaths {
            ffmpeg: "ffmpeg".into(),
            ffprobe: "ffprobe".into(),
        }
    }
}

/// Progress report for long-running jobs, 0..1.
pub type Progress<'a> = &'a (dyn Fn(f32, &str) + Sync);

/// Frames from a decoder. `Send` so decoding can run on worker threads.
pub type FrameIter = Box<dyn Iterator<Item = Result<Frame>> + Send>;
pub type AudioIter = Box<dyn Iterator<Item = Result<Vec<f32>>> + Send>;

/// Part of a file to decode: from `start_s`, for `len_s` seconds (`None` = to the end).
#[derive(Debug, Clone, Copy, PartialEq, Default)]
pub struct TimeRange {
    pub start_s: f64,
    pub len_s: Option<f64>,
}

pub trait MediaBackend: Sync {
    fn probe(&self, path: &Path) -> Result<MediaInfo>;
    /// Decode frames at `fps`, scaled to `width` (height keeps aspect ratio).
    /// Frame times are seconds from the start of the file, also for a range.
    fn frames(
        &self,
        path: &Path,
        fps: f32,
        width: u32,
        info: &MediaInfo,
        range: TimeRange,
    ) -> Result<FrameIter>;
    /// Decode audio as mono f32 at `sample_rate`, in chunks.
    fn audio(&self, path: &Path, sample_rate: u32) -> Result<AudioIter>;
    /// How many parts of `info` to decode at the same time during analysis.
    fn analysis_segments(&self, _info: &MediaInfo) -> usize {
        1
    }
}

pub struct FfmpegBackend {
    pub paths: FfmpegPaths,
    pub decoder: Option<DecoderChoice>,
    /// Parallel decode segments for analysis; 0 = automatic
    /// (env `GMM_ANALYSIS_SEGMENTS` overrides).
    pub segments: usize,
}

impl FfmpegBackend {
    pub fn new(paths: FfmpegPaths, decoder: Option<DecoderChoice>) -> Self {
        FfmpegBackend {
            paths,
            decoder,
            segments: 0,
        }
    }
}

/// Files shorter than this are analyzed in one piece.
const MIN_PARALLEL_S: f64 = 60.0;

/// Pick how many parts of a file to decode at once.
///
/// One FFmpeg H.264/HEVC decoder does not keep a 24-core CPU busy (frame
/// threading tops out well below that), and NVDEC/Quick Sync have spare
/// throughput for a second stream, so long files are split. Measured on a
/// 4-core VM, 2 parts cut CPU decode time by ~20%; more cores gain more.
pub fn auto_segments(
    duration_s: f64,
    cpu_threads: usize,
    decoder: Option<&DecoderChoice>,
) -> usize {
    if duration_s < MIN_PARALLEL_S {
        return 1;
    }
    let by_length = (duration_s / 30.0) as usize;
    let want = match decoder.and_then(|d| d.hwaccel.as_deref()) {
        // Phones have few hardware decoder instances; keep one.
        Some("mediacodec") => 1,
        Some(_) => 2,
        None => (cpu_threads / 6).clamp(2, 4),
    };
    want.min(by_length).max(1)
}

/// FFmpeg input arguments and `-vf` chain for analysis frames.
///
/// With a verified GPU scaler (see [`DecoderChoice::gpu_scale`]) frames stay
/// on the GPU through decode, frame-rate reduction and scaling; only the small
/// analysis-size frame is copied to system memory. Without it every
/// full-resolution decoded frame (e.g. 60 x 2560x1440 per second) crosses
/// PCIe and is scaled on the CPU.
pub fn analysis_decode_args(
    decoder: Option<&DecoderChoice>,
    info: &MediaInfo,
    fps: f32,
    width: u32,
    height: u32,
) -> (Vec<String>, String) {
    let hw = decoder.and_then(|d| d.hwaccel.as_deref());
    let gpu = decoder.and_then(|d| d.gpu_scale.as_deref());
    let download = match info.pix_fmt.as_str() {
        "yuv420p" | "yuvj420p" | "nv12" => Some("nv12"),
        "yuv420p10le" | "p010le" => Some("p010le"),
        _ => None,
    };
    match (hw, gpu, download) {
        (Some(hw), Some(scale), Some(dl)) => {
            let surface = match hw {
                "qsv" => "qsv",
                "vaapi" => "vaapi",
                _ => "cuda",
            };
            (
                vec![
                    "-hwaccel".into(),
                    hw.into(),
                    "-hwaccel_output_format".into(),
                    surface.into(),
                    "-extra_hw_frames".into(),
                    "4".into(),
                ],
                format!(
                    "fps={fps},{scale}=w={width}:h={height},hwdownload,format={dl},format=rgb24"
                ),
            )
        }
        (hw, _, _) => (
            hw.map(|h| vec!["-hwaccel".into(), h.into()])
                .unwrap_or_default(),
            format!("fps={fps},scale={width}:{height}:flags=fast_bilinear,format=rgb24"),
        ),
    }
}

fn parse_rate(s: &str) -> f64 {
    match s.split_once('/') {
        Some((a, b)) => {
            let (a, b) = (
                a.parse::<f64>().unwrap_or(0.0),
                b.parse::<f64>().unwrap_or(1.0),
            );
            if b == 0.0 {
                0.0
            } else {
                a / b
            }
        }
        None => s.parse().unwrap_or(0.0),
    }
}

/// Parse `ffprobe -show_streams -show_format -of json` output.
pub fn parse_ffprobe(json: &str) -> Result<MediaInfo> {
    let v: serde_json::Value = serde_json::from_str(json)?;
    let streams = v["streams"].as_array().cloned().unwrap_or_default();
    let video = streams
        .iter()
        .find(|s| s["codec_type"] == "video")
        .ok_or_else(|| Error::Media("no video stream".into()))?;
    let duration_s = v["format"]["duration"]
        .as_str()
        .and_then(|d| d.parse().ok())
        .or_else(|| video["duration"].as_str().and_then(|d| d.parse().ok()))
        .unwrap_or(0.0);
    Ok(MediaInfo {
        duration_s,
        width: video["width"].as_u64().unwrap_or(0) as u32,
        height: video["height"].as_u64().unwrap_or(0) as u32,
        fps: parse_rate(video["avg_frame_rate"].as_str().unwrap_or("0/1")),
        video_codec: video["codec_name"].as_str().unwrap_or("").to_string(),
        has_audio: streams.iter().any(|s| s["codec_type"] == "audio"),
        pix_fmt: video["pix_fmt"].as_str().unwrap_or("").to_string(),
    })
}

/// Height for `width` keeping aspect ratio, rounded to an even number.
pub fn scaled_height(info: &MediaInfo, width: u32) -> u32 {
    if info.width == 0 {
        return (width * 9 / 16) & !1;
    }
    let h = (width as f64 * info.height as f64 / info.width as f64).round() as u32;
    (h & !1).max(2)
}

/// Reads fixed-size chunks from a child's stdout on a background thread so
/// FFmpeg keeps decoding while the caller analyzes the previous chunk (the OS
/// pipe buffer alone holds only a small part of one frame).
struct PipeIter<T> {
    child: Child,
    rx: Receiver<std::io::Result<Vec<u8>>>,
    produce: Box<dyn FnMut(Vec<u8>) -> T + Send>,
    done: bool,
}

impl<T> PipeIter<T> {
    fn new(
        mut child: Child,
        chunk: usize,
        prefetch: usize,
        produce: Box<dyn FnMut(Vec<u8>) -> T + Send>,
    ) -> Self {
        let stdout = child.stdout.take().expect("stdout is piped");
        let (tx, rx) = sync_channel(prefetch.max(1));
        std::thread::spawn(move || {
            let mut reader = stdout;
            loop {
                let mut buf = vec![0u8; chunk];
                let mut filled = 0;
                while filled < chunk {
                    match reader.read(&mut buf[filled..]) {
                        Ok(0) => break,
                        Ok(n) => filled += n,
                        Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
                        Err(e) => {
                            let _ = tx.send(Err(e));
                            return;
                        }
                    }
                }
                if filled == 0 {
                    return;
                }
                let last = filled < chunk;
                buf.truncate(filled);
                // A send error means the consumer is gone: stop reading.
                if tx.send(Ok(buf)).is_err() || last {
                    return;
                }
            }
        });
        PipeIter {
            child,
            rx,
            produce,
            done: false,
        }
    }
}

impl<T> Iterator for PipeIter<T> {
    type Item = Result<T>;
    fn next(&mut self) -> Option<Self::Item> {
        if self.done {
            return None;
        }
        match self.rx.recv() {
            Ok(Ok(buf)) => Some(Ok((self.produce)(buf))),
            Ok(Err(e)) => {
                self.done = true;
                Some(Err(Error::Media(e.to_string())))
            }
            Err(_) => {
                self.done = true;
                let _ = self.child.wait();
                None
            }
        }
    }
}

impl<T> Drop for PipeIter<T> {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

impl MediaBackend for FfmpegBackend {
    fn probe(&self, path: &Path) -> Result<MediaInfo> {
        let out = command(&self.paths.ffprobe)
            .args([
                "-v",
                "error",
                "-show_streams",
                "-show_format",
                "-of",
                "json",
            ])
            .arg(path)
            .stdin(Stdio::null())
            .output()
            .map_err(|e| Error::Media(format!("could not run ffprobe: {e}")))?;
        if !out.status.success() {
            return Err(Error::Media(
                String::from_utf8_lossy(&out.stderr).trim().to_string(),
            ));
        }
        parse_ffprobe(&String::from_utf8_lossy(&out.stdout))
    }

    fn frames(
        &self,
        path: &Path,
        fps: f32,
        width: u32,
        info: &MediaInfo,
        range: TimeRange,
    ) -> Result<FrameIter> {
        let height = scaled_height(info, width);
        let (input_args, vf) =
            analysis_decode_args(self.decoder.as_ref(), info, fps, width, height);
        let mut cmd = command(&self.paths.ffmpeg);
        cmd.args(["-hide_banner", "-loglevel", "error", "-nostdin"]);
        cmd.args(&input_args);
        if range.start_s > 0.0 {
            cmd.args(["-ss", &format!("{:.3}", range.start_s)]);
        }
        if let Some(len) = range.len_s {
            cmd.args(["-t", &format!("{len:.3}")]);
        }
        cmd.arg("-i")
            .arg(path)
            .args(["-an", "-vf", &vf, "-f", "rawvideo", "-"]);
        let child = cmd
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .stdin(Stdio::null())
            .spawn()
            .map_err(|e| Error::Media(format!("could not run ffmpeg: {e}")))?;
        let mut index = 0u64;
        let start = range.start_s;
        let fps = fps as f64;
        let frame_len = (width * height * 3) as usize;
        let iter = PipeIter::new(
            child,
            frame_len,
            // ~4 frames of read-ahead (6 MB at 960x540).
            4,
            Box::new(move |buf| {
                let f = Frame {
                    t: start + index as f64 / fps,
                    width,
                    height,
                    rgb: buf,
                };
                index += 1;
                f
            }),
        );
        // Drop a truncated final frame.
        Ok(Box::new(iter.filter(move |r| {
            r.as_ref().map(|f| f.rgb.len() == frame_len).unwrap_or(true)
        })))
    }

    fn audio(&self, path: &Path, sample_rate: u32) -> Result<AudioIter> {
        let child = command(&self.paths.ffmpeg)
            .args(["-hide_banner", "-loglevel", "error", "-nostdin", "-i"])
            .arg(path)
            .args([
                "-vn",
                "-ac",
                "1",
                "-ar",
                &sample_rate.to_string(),
                "-f",
                "f32le",
                "-",
            ])
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .stdin(Stdio::null())
            .spawn()
            .map_err(|e| Error::Media(format!("could not run ffmpeg: {e}")))?;
        Ok(Box::new(PipeIter::new(
            child,
            sample_rate as usize * 4, // one second per chunk
            4,
            Box::new(|buf: Vec<u8>| {
                let (samples, _) = buf.as_chunks::<4>();
                samples.iter().map(|b| f32::from_le_bytes(*b)).collect()
            }),
        )))
    }

    fn analysis_segments(&self, info: &MediaInfo) -> usize {
        if self.segments > 0 {
            return self.segments;
        }
        if let Some(n) = std::env::var("GMM_ANALYSIS_SEGMENTS")
            .ok()
            .and_then(|v| v.parse::<usize>().ok())
            .filter(|n| *n > 0)
        {
            return n;
        }
        auto_segments(
            info.duration_s,
            crate::hw::cpu_threads(),
            self.decoder.as_ref(),
        )
    }
}

/// One part of a file analyzed on its own thread.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Segment {
    /// Where decoding starts (a little before `keep_from`, to warm up
    /// smoothing and frame-difference signals).
    pub decode_from: f64,
    /// Samples at or after this time belong to this segment...
    pub keep_from: f64,
    /// ...and before this one (`None` = to the end of the file).
    pub keep_to: Option<f64>,
}

impl Segment {
    fn range(&self) -> TimeRange {
        TimeRange {
            start_s: self.decode_from,
            len_s: self.keep_to.map(|e| e - self.decode_from),
        }
    }
    fn keeps(&self, t: f64, step: f64) -> bool {
        t >= self.keep_from - step / 2.0 && self.keep_to.is_none_or(|e| t < e - step / 2.0)
    }
}

/// Split `duration_s` into `n` segments whose boundaries sit on the sampling
/// grid (multiples of 1/fps), each decoding `warmup_s` early.
pub fn plan_segments(duration_s: f64, fps: f32, n: usize, warmup_s: f64) -> Vec<Segment> {
    let step = 1.0 / fps.max(0.001) as f64;
    let snap = |t: f64| (t / step).round() * step;
    let n = n.max(1);
    let warm = (warmup_s / step).ceil() * step;
    let bounds: Vec<f64> = (0..n)
        .map(|k| snap(duration_s * k as f64 / n as f64))
        .collect();
    (0..n)
        .map(|k| Segment {
            decode_from: (bounds[k] - if k == 0 { 0.0 } else { warm }).max(0.0),
            keep_from: bounds[k],
            keep_to: bounds.get(k + 1).copied(),
        })
        .collect()
}

/// Seconds decoded before each segment so stateful signals settle.
const WARMUP_S: f64 = 2.0;

/// Analyze one media file end to end. `cancel` can be set from another thread.
///
/// Audio and video are decoded at the same time, and long videos are split
/// into [`MediaBackend::analysis_segments`] parts that decode and analyze in
/// parallel. `make_analyzer` builds a fresh analyzer for each worker.
pub fn analyze_file(
    backend: &dyn MediaBackend,
    path: &Path,
    make_analyzer: &(dyn Fn() -> Result<Analyzer> + Sync),
    progress: Progress<'_>,
    cancel: &AtomicBool,
) -> Result<(MediaInfo, Analysis)> {
    let info = backend.probe(path)?;
    let mut analyzer = make_analyzer()?;
    let settings = analyzer.preset().analysis.clone();
    let total = info.duration_s.max(0.001);
    let step = 1.0 / settings.sample_fps as f64;
    let segments = plan_segments(
        info.duration_s,
        settings.sample_fps,
        backend.analysis_segments(&info),
        WARMUP_S,
    );
    let want_audio = info.has_audio && analyzer.wants_audio();

    // Seconds of video analyzed so far, in milliseconds, summed over workers.
    let done_ms = AtomicU64::new(0);
    let frames_total = AtomicU64::new(0);
    let finished = AtomicU64::new(0);
    let workers = segments.len() as u64 + want_audio as u64;
    let started = std::time::Instant::now();
    progress(0.0, "Analyzing video");

    let (video, audio) = std::thread::scope(|scope| {
        let audio = want_audio.then(|| {
            scope.spawn(|| {
                let r = (|| {
                    let mut a = make_analyzer()?;
                    for chunk in backend.audio(path, 16_000)? {
                        if cancel.load(Ordering::Relaxed) {
                            return Err(Error::Other("cancelled".into()));
                        }
                        a.push_audio(&chunk?, 16_000);
                    }
                    Ok(a.take_series())
                })();
                finished.fetch_add(1, Ordering::Relaxed);
                r
            })
        });
        let video: Vec<_> = segments
            .iter()
            .map(|seg| {
                let (info, settings, done_ms, frames_total, finished) =
                    (&info, &settings, &done_ms, &frames_total, &finished);
                scope.spawn(move || {
                    let r = (|| {
                        let mut a = make_analyzer()?;
                        let mut last = seg.decode_from;
                        for frame in backend.frames(
                            path,
                            settings.sample_fps,
                            settings.analysis_width,
                            info,
                            seg.range(),
                        )? {
                            if cancel.load(Ordering::Relaxed) {
                                return Err(Error::Other("cancelled".into()));
                            }
                            let frame = frame?;
                            a.push_frame(&frame);
                            if seg.keeps(frame.t, step) {
                                frames_total.fetch_add(1, Ordering::Relaxed);
                                let ms = ((frame.t - last.max(seg.keep_from)) * 1000.0).max(0.0);
                                done_ms.fetch_add(ms as u64, Ordering::Relaxed);
                                last = frame.t;
                            }
                        }
                        let mut series = a.take_series();
                        for s in series.values_mut() {
                            s.retain(|t| seg.keeps(t, step));
                        }
                        Ok(series)
                    })();
                    finished.fetch_add(1, Ordering::Relaxed);
                    r
                })
            })
            .collect();

        // Report progress from this thread only; workers just count.
        while finished.load(Ordering::Relaxed) < workers {
            std::thread::sleep(std::time::Duration::from_millis(100));
            let t = done_ms.load(Ordering::Relaxed) as f64 / 1000.0;
            // Speed as a multiple of real time: 10x = an hour of footage in 6 minutes.
            let speed = t / started.elapsed().as_secs_f64().max(0.001);
            progress(
                (t / total).min(0.99) as f32,
                &format!("Analyzing video · {speed:.1}x realtime"),
            );
        }
        let video: Vec<_> = video
            .into_iter()
            .map(|h| {
                h.join()
                    .unwrap_or_else(|_| Err(Error::Other("analysis thread panicked".into())))
            })
            .collect();
        let audio = audio.map(|h| {
            h.join()
                .unwrap_or_else(|_| Err(Error::Other("audio thread panicked".into())))
        });
        (video, audio)
    });

    for part in video {
        analyzer.extend_series(part?);
    }
    if let Some(a) = audio {
        analyzer.extend_series(a?);
    }
    if frames_total.load(Ordering::Relaxed) == 0 {
        return Err(Error::Media(
            "no frames decoded (unsupported file or hardware decoder failed)".into(),
        ));
    }
    progress(1.0, "Done");
    Ok((info.clone(), analyzer.finish(Some(info.duration_s))))
}

/// A `Command` that never flashes a console window on Windows.
pub fn command(program: impl AsRef<std::ffi::OsStr>) -> Command {
    #[allow(unused_mut)]
    let mut c = Command::new(program);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        c.creation_flags(CREATE_NO_WINDOW);
    }
    c
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_ffprobe_json() {
        let j = r#"{"streams":[{"codec_type":"video","codec_name":"h264","width":1920,"height":1080,"avg_frame_rate":"60000/1001"},{"codec_type":"audio"}],"format":{"duration":"123.45"}}"#;
        let i = parse_ffprobe(j).unwrap();
        assert_eq!((i.width, i.height), (1920, 1080));
        assert!((i.fps - 59.94).abs() < 0.01);
        assert!(i.has_audio);
        assert_eq!(scaled_height(&i, 960), 540);
        assert_eq!(i.pix_fmt, "");
    }

    fn info(pix_fmt: &str, duration_s: f64) -> MediaInfo {
        MediaInfo {
            duration_s,
            width: 2560,
            height: 1440,
            fps: 60.0,
            video_codec: "hevc".into(),
            has_audio: true,
            pix_fmt: pix_fmt.into(),
        }
    }

    #[test]
    fn analysis_keeps_frames_on_gpu_when_verified() {
        let mut dec = DecoderChoice {
            hwaccel: Some("cuda".into()),
            vendor: crate::hw::Vendor::Nvidia,
            gpu_scale: Some("scale_cuda".into()),
            gpu_export: false,
        };
        let (args, vf) = analysis_decode_args(Some(&dec), &info("yuv420p", 1.0), 10.0, 960, 540);
        assert_eq!(
            args[..4],
            ["-hwaccel", "cuda", "-hwaccel_output_format", "cuda"]
        );
        assert_eq!(
            vf,
            "fps=10,scale_cuda=w=960:h=540,hwdownload,format=nv12,format=rgb24"
        );
        // 10-bit HEVC downloads as P010.
        let (_, vf) = analysis_decode_args(Some(&dec), &info("yuv420p10le", 1.0), 10.0, 960, 540);
        assert!(vf.contains("hwdownload,format=p010le"));
        // 4:4:4 or unknown: CPU scaling.
        let (args, vf) = analysis_decode_args(Some(&dec), &info("yuv444p", 1.0), 10.0, 960, 540);
        assert_eq!(args, ["-hwaccel", "cuda"]);
        assert!(vf.starts_with("fps=10,scale=960:540"));
        // Scaler not verified on this machine: CPU scaling.
        dec.gpu_scale = None;
        let (args, _) = analysis_decode_args(Some(&dec), &info("yuv420p", 1.0), 10.0, 960, 540);
        assert_eq!(args, ["-hwaccel", "cuda"]);
        let (args, _) = analysis_decode_args(None, &info("yuv420p", 1.0), 10.0, 960, 540);
        assert!(args.is_empty());
    }

    #[test]
    fn segments_cover_the_file_on_the_sample_grid() {
        let segs = plan_segments(100.0, 10.0, 3, 2.0);
        assert_eq!(segs.len(), 3);
        assert_eq!(segs[0].decode_from, 0.0);
        assert_eq!(segs[0].keep_from, 0.0);
        assert_eq!(segs[2].keep_to, None);
        for w in segs.windows(2) {
            assert_eq!(w[0].keep_to, Some(w[1].keep_from));
            assert!((w[1].keep_from - w[1].decode_from - 2.0).abs() < 1e-9);
            let k = w[1].keep_from * 10.0;
            assert!((k - k.round()).abs() < 1e-9, "boundary on the 0.1 s grid");
        }
        // Every sample time is kept by exactly one segment.
        for i in 0..1000 {
            let t = i as f64 / 10.0;
            assert_eq!(segs.iter().filter(|s| s.keeps(t, 0.1)).count(), 1, "t={t}");
        }
    }

    #[test]
    fn auto_segments_scale_with_cores_and_length() {
        assert_eq!(auto_segments(30.0, 32, None), 1);
        assert_eq!(auto_segments(3600.0, 32, None), 4);
        assert_eq!(auto_segments(3600.0, 4, None), 2);
        assert_eq!(auto_segments(70.0, 32, None), 2);
        let cuda = DecoderChoice {
            hwaccel: Some("cuda".into()),
            vendor: crate::hw::Vendor::Nvidia,
            gpu_scale: None,
            gpu_export: false,
        };
        assert_eq!(auto_segments(3600.0, 32, Some(&cuda)), 2);
        let mc = DecoderChoice {
            hwaccel: Some("mediacodec".into()),
            ..cuda
        };
        assert_eq!(auto_segments(3600.0, 8, Some(&mc)), 1);
    }
}
