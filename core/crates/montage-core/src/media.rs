//! Media access through FFmpeg.
//!
//! The desktop build ships (or finds) `ffmpeg`/`ffprobe` binaries; the Android
//! build bundles an FFmpeg compiled with MediaCodec. Both talk to this module
//! through pipes, which keeps licensing simple (LGPL FFmpeg as a separate
//! process) and lets one crashed decode not take down the app.
//!
//! [`MediaBackend`] is the seam for a future in-process backend (e.g. NDK
//! `AMediaCodec` on Android or NVDEC via the Video Codec SDK on Windows).

use std::io::{BufReader, Read};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};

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

pub trait MediaBackend {
    fn probe(&self, path: &Path) -> Result<MediaInfo>;
    /// Decode frames at `fps`, scaled to `width` (height keeps aspect ratio).
    fn frames(
        &self,
        path: &Path,
        fps: f32,
        width: u32,
        info: &MediaInfo,
    ) -> Result<Box<dyn Iterator<Item = Result<Frame>>>>;
    /// Decode audio as mono f32 at `sample_rate`, in chunks.
    fn audio(
        &self,
        path: &Path,
        sample_rate: u32,
    ) -> Result<Box<dyn Iterator<Item = Result<Vec<f32>>>>>;
}

pub struct FfmpegBackend {
    pub paths: FfmpegPaths,
    pub decoder: Option<DecoderChoice>,
}

impl FfmpegBackend {
    pub fn new(paths: FfmpegPaths, decoder: Option<DecoderChoice>) -> Self {
        FfmpegBackend { paths, decoder }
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

struct PipeIter<T> {
    child: Child,
    reader: BufReader<std::process::ChildStdout>,
    chunk: usize,
    produce: Box<dyn FnMut(Vec<u8>) -> T>,
    done: bool,
}

impl<T> Iterator for PipeIter<T> {
    type Item = Result<T>;
    fn next(&mut self) -> Option<Self::Item> {
        if self.done {
            return None;
        }
        let mut buf = vec![0u8; self.chunk];
        let mut filled = 0;
        while filled < self.chunk {
            match self.reader.read(&mut buf[filled..]) {
                Ok(0) => break,
                Ok(n) => filled += n,
                Err(e) => {
                    self.done = true;
                    return Some(Err(Error::Media(e.to_string())));
                }
            }
        }
        if filled < self.chunk {
            self.done = true;
            let _ = self.child.wait();
            if filled == 0 {
                return None;
            }
            buf.truncate(filled);
        }
        Some(Ok((self.produce)(buf)))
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
    ) -> Result<Box<dyn Iterator<Item = Result<Frame>>>> {
        let height = scaled_height(info, width);
        let mut cmd = command(&self.paths.ffmpeg);
        cmd.args(["-hide_banner", "-loglevel", "error", "-nostdin"]);
        if let Some(hw) = self.decoder.as_ref().and_then(|d| d.hwaccel.as_deref()) {
            cmd.args(["-hwaccel", hw]);
        }
        cmd.arg("-i").arg(path).args([
            "-an",
            "-vf",
            &format!("fps={fps},scale={width}:{height}:flags=fast_bilinear,format=rgb24"),
            "-f",
            "rawvideo",
            "-",
        ]);
        let mut child = cmd
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .stdin(Stdio::null())
            .spawn()
            .map_err(|e| Error::Media(format!("could not run ffmpeg: {e}")))?;
        let stdout = child.stdout.take().unwrap();
        let mut index = 0u64;
        let fps = fps as f64;
        let frame_len = (width * height * 3) as usize;
        let iter = PipeIter {
            child,
            reader: BufReader::with_capacity(1 << 20, stdout),
            chunk: (width * height * 3) as usize,
            produce: Box::new(move |buf| {
                let f = Frame {
                    t: index as f64 / fps,
                    width,
                    height,
                    rgb: buf,
                };
                index += 1;
                f
            }),
            done: false,
        };
        // Drop a truncated final frame.
        Ok(Box::new(iter.filter(move |r| {
            r.as_ref().map(|f| f.rgb.len() == frame_len).unwrap_or(true)
        })))
    }

    fn audio(
        &self,
        path: &Path,
        sample_rate: u32,
    ) -> Result<Box<dyn Iterator<Item = Result<Vec<f32>>>>> {
        let mut child = command(&self.paths.ffmpeg)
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
        let stdout = child.stdout.take().unwrap();
        Ok(Box::new(PipeIter {
            child,
            reader: BufReader::with_capacity(1 << 16, stdout),
            chunk: sample_rate as usize * 4, // one second per chunk
            produce: Box::new(|buf: Vec<u8>| {
                let (samples, _) = buf.as_chunks::<4>();
                samples.iter().map(|b| f32::from_le_bytes(*b)).collect()
            }),
            done: false,
        }))
    }
}

/// Analyze one media file end to end. `cancel` can be set from another thread.
pub fn analyze_file(
    backend: &dyn MediaBackend,
    path: &Path,
    mut analyzer: Analyzer,
    progress: Progress<'_>,
    cancel: &AtomicBool,
) -> Result<(MediaInfo, Analysis)> {
    let info = backend.probe(path)?;
    let settings = analyzer.preset().analysis.clone();
    let total = info.duration_s.max(0.001);

    if info.has_audio && analyzer.wants_audio() {
        progress(0.0, "Analyzing audio");
        for chunk in backend.audio(path, 16_000)? {
            if cancel.load(Ordering::Relaxed) {
                return Err(Error::Other("cancelled".into()));
            }
            analyzer.push_audio(&chunk?, 16_000);
        }
    }
    progress(0.05, "Analyzing video");
    let started = std::time::Instant::now();
    let mut frames = 0u64;
    for frame in backend.frames(path, settings.sample_fps, settings.analysis_width, &info)? {
        if cancel.load(Ordering::Relaxed) {
            return Err(Error::Other("cancelled".into()));
        }
        let frame = frame?;
        analyzer.push_frame(&frame);
        frames += 1;
        if frames.is_multiple_of(25) {
            // Speed as a multiple of real time: 10x = an hour of footage in 6 minutes.
            let speed = frame.t / started.elapsed().as_secs_f64().max(0.001);
            progress(
                0.05 + 0.95 * (frame.t / total).min(1.0) as f32,
                &format!("Analyzing video · {speed:.1}x realtime"),
            );
        }
    }
    if frames == 0 {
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
    }
}
