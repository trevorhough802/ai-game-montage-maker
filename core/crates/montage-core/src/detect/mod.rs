//! Detection pipeline.
//!
//! ```text
//!  frames (RGB, sampled at preset.analysis.sample_fps) ─┐
//!                                                       ├─► signals ─► events ─► moments
//!  audio (mono f32)  ───────────────────────────────────┘     (per preset)
//! ```
//!
//! [`Analyzer`] is fed frames and audio by whatever decoder the platform uses
//! (FFmpeg with CUDA/QSV on Windows, MediaCodec on Android) so this module has
//! no I/O and is fully unit-testable. Signal extraction for all regions of a
//! frame runs in parallel on the CPU thread pool (rayon), which scales across
//! all P- and E-cores of CPUs like the i9-14900K.

pub mod events;
pub mod signals;

use std::collections::BTreeMap;

use rayon::prelude::*;
use serde::{Deserialize, Serialize};

use crate::plugin::Registry;
use crate::preset::{Preset, SignalKind};
use crate::Result;

pub use events::{detect_events, find_moments, ComboHit, Event, Moment};

/// One decoded RGB24 frame.
#[derive(Debug, Clone)]
pub struct Frame {
    /// Presentation time in seconds from the start of the media.
    pub t: f64,
    pub width: u32,
    pub height: u32,
    /// Packed RGB, `width * height * 3` bytes.
    pub rgb: Vec<u8>,
}

impl Frame {
    pub fn new(t: f64, width: u32, height: u32, rgb: Vec<u8>) -> Self {
        debug_assert_eq!(rgb.len(), (width * height * 3) as usize);
        Frame {
            t,
            width,
            height,
            rgb,
        }
    }
    /// Solid-color frame, handy for tests and synthetic input.
    pub fn solid(t: f64, width: u32, height: u32, rgb: [u8; 3]) -> Self {
        let mut buf = Vec::with_capacity((width * height * 3) as usize);
        for _ in 0..width * height {
            buf.extend_from_slice(&rgb);
        }
        Frame {
            t,
            width,
            height,
            rgb: buf,
        }
    }
    #[inline]
    pub fn pixel(&self, x: u32, y: u32) -> [u8; 3] {
        let i = ((y * self.width + x) * 3) as usize;
        [self.rgb[i], self.rgb[i + 1], self.rgb[i + 2]]
    }
}

/// A time series of one signal.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct SignalSeries {
    pub times: Vec<f64>,
    pub values: Vec<f32>,
}

impl SignalSeries {
    pub fn push(&mut self, t: f64, v: f32) {
        self.times.push(t);
        self.values.push(v);
    }
    pub fn len(&self) -> usize {
        self.times.len()
    }
    pub fn is_empty(&self) -> bool {
        self.times.is_empty()
    }
    /// Keep only the samples whose time passes `keep`.
    pub fn retain(&mut self, mut keep: impl FnMut(f64) -> bool) {
        let mut j = 0;
        for i in 0..self.times.len() {
            if keep(self.times[i]) {
                self.times[j] = self.times[i];
                self.values[j] = self.values[i];
                j += 1;
            }
        }
        self.times.truncate(j);
        self.values.truncate(j);
    }
}

/// Result of analyzing one media file with one preset.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Analysis {
    pub preset_id: String,
    pub preset_version: String,
    pub duration_s: f64,
    pub signals: BTreeMap<String, SignalSeries>,
    pub events: Vec<Event>,
    pub moments: Vec<Moment>,
}

/// Something that turns a frame into a number for one signal.
pub trait FrameSignal: Send {
    fn measure(&mut self, frame: &Frame) -> f32;
}

/// Streaming analyzer: push frames and audio, then call [`Analyzer::finish`].
pub struct Analyzer {
    preset: Preset,
    visual: Vec<(String, f32, Box<dyn FrameSignal>)>,
    audio: Vec<(String, signals::AudioPeak)>,
    series: BTreeMap<String, SignalSeries>,
    last_t: f64,
}

impl Analyzer {
    pub fn new(preset: Preset, registry: &Registry) -> Result<Self> {
        preset.validate()?;
        let mut visual = vec![];
        let mut audio = vec![];
        for (id, def) in &preset.signals {
            match &def.kind {
                SignalKind::AudioPeak {
                    window_s,
                    baseline_s,
                } => {
                    audio.push((id.clone(), signals::AudioPeak::new(*window_s, *baseline_s)));
                }
                kind => visual.push((id.clone(), def.smoothing, registry.build_signal(kind)?)),
            }
        }
        Ok(Analyzer {
            preset,
            visual,
            audio,
            series: BTreeMap::new(),
            last_t: 0.0,
        })
    }

    pub fn preset(&self) -> &Preset {
        &self.preset
    }

    pub fn wants_audio(&self) -> bool {
        self.preset.analysis.use_audio && !self.audio.is_empty()
    }

    /// Measure every visual signal on `frame` (in parallel).
    pub fn push_frame(&mut self, frame: &Frame) {
        let values: Vec<f32> = self
            .visual
            .par_iter_mut()
            .map(|(_, _, s)| s.measure(frame))
            .collect();
        for ((id, smoothing, _), v) in self.visual.iter().zip(values) {
            let series = self.series.entry(id.clone()).or_default();
            let v = match series.values.last() {
                Some(prev) if *smoothing > 0.0 => prev * smoothing + v * (1.0 - smoothing),
                _ => v,
            };
            series.push(frame.t, v);
        }
        self.last_t = self.last_t.max(frame.t);
    }

    /// Feed mono audio samples in [-1, 1]. Calls must be contiguous in time.
    pub fn push_audio(&mut self, samples: &[f32], sample_rate: u32) {
        for (id, peak) in &mut self.audio {
            let series = self.series.entry(id.clone()).or_default();
            for (t, v) in peak.push(samples, sample_rate) {
                series.push(t, v);
                self.last_t = self.last_t.max(t);
            }
        }
    }

    /// Move out the signal curves measured so far (used to combine the work of
    /// parallel workers, see [`crate::media::analyze_file`]).
    pub fn take_series(&mut self) -> BTreeMap<String, SignalSeries> {
        std::mem::take(&mut self.series)
    }

    /// Append curves measured elsewhere. Parts must be added in time order.
    pub fn extend_series(&mut self, parts: BTreeMap<String, SignalSeries>) {
        for (id, part) in parts {
            if let Some(t) = part.times.last() {
                self.last_t = self.last_t.max(*t);
            }
            let series = self.series.entry(id).or_default();
            series.times.extend(part.times);
            series.values.extend(part.values);
        }
    }

    pub fn finish(self, duration_s: Option<f64>) -> Analysis {
        let duration_s = duration_s.unwrap_or(self.last_t);
        let events = detect_events(&self.preset, &self.series);
        let moments = find_moments(&self.preset, &events);
        Analysis {
            preset_id: self.preset.id.clone(),
            preset_version: self.preset.version.clone(),
            duration_s,
            signals: self.series,
            events,
            moments,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn series_retain_and_extend() {
        let mut s = SignalSeries::default();
        for i in 0..10 {
            s.push(i as f64, i as f32);
        }
        s.retain(|t| (3.0..6.0).contains(&t));
        assert_eq!(s.times, vec![3.0, 4.0, 5.0]);
        assert_eq!(s.values, vec![3.0, 4.0, 5.0]);
    }
}
