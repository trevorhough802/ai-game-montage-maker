//! Built-in signal extractors.

use std::collections::VecDeque;
use std::sync::Arc;

use rayon::prelude::*;

use super::{Frame, FrameSignal};
use crate::geometry::{NormRect, PixelRect};
use crate::preset::HsvRange;

#[inline]
pub fn rgb_to_hsv(r: u8, g: u8, b: u8) -> (f32, f32, f32) {
    let r = r as f32 / 255.0;
    let g = g as f32 / 255.0;
    let b = b as f32 / 255.0;
    let max = r.max(g).max(b);
    let min = r.min(g).min(b);
    let d = max - min;
    let h = if d == 0.0 {
        0.0
    } else if max == r {
        60.0 * (((g - b) / d).rem_euclid(6.0))
    } else if max == g {
        60.0 * ((b - r) / d + 2.0)
    } else {
        60.0 * ((r - g) / d + 4.0)
    };
    let s = if max == 0.0 { 0.0 } else { d / max };
    (h, s, max)
}

#[inline]
fn luma(p: [u8; 3]) -> f32 {
    (0.299 * p[0] as f32 + 0.587 * p[1] as f32 + 0.114 * p[2] as f32) / 255.0
}

#[inline]
fn luma_at(px: &[u8], i: usize) -> f32 {
    luma([px[i], px[i + 1], px[i + 2]])
}

/// Saturation and value exactly as [`rgb_to_hsv`] computes them, without the
/// (costlier) hue.
#[inline]
fn sat_val(r: u8, g: u8, b: u8) -> (f32, f32) {
    let r = r as f32 / 255.0;
    let g = g as f32 / 255.0;
    let b = b as f32 / 255.0;
    let max = r.max(g).max(b);
    let min = r.min(g).min(b);
    let s = if max == 0.0 { 0.0 } else { (max - min) / max };
    (s, max)
}

fn rect(frame: &Frame, roi: &NormRect) -> PixelRect {
    roi.to_pixels(frame.width, frame.height, false)
}

/// Row `y` of `r` as packed RGB bytes.
#[inline]
fn row<'a>(f: &'a Frame, r: &PixelRect, y: u32) -> &'a [u8] {
    let start = ((y * f.width + r.x) * 3) as usize;
    &f.rgb[start..start + (r.w * 3) as usize]
}

/// Fraction of pixels in the region whose color is inside an HSV range.
pub struct ColorPresence {
    pub roi: NormRect,
    pub color: HsvRange,
    /// One bit per 24-bit RGB color: is it inside `color`? Built on first use
    /// (2 MiB, ~20 ms across all cores) so each pixel costs one table lookup
    /// instead of a float RGB->HSV conversion. Exactly matches the HSV test.
    lut: Option<(HsvRange, Arc<Vec<u64>>)>,
}

impl ColorPresence {
    pub fn new(roi: NormRect, color: HsvRange) -> Self {
        ColorPresence {
            roi,
            color,
            lut: None,
        }
    }

    fn table(&mut self) -> Arc<Vec<u64>> {
        match &self.lut {
            Some((c, t)) if *c == self.color => t.clone(),
            _ => {
                let t = Arc::new(color_lut(&self.color));
                self.lut = Some((self.color, t.clone()));
                t
            }
        }
    }
}

/// Bitset over all 2^24 RGB colors, indexed by `r << 16 | g << 8 | b`.
pub fn color_lut(color: &HsvRange) -> Vec<u64> {
    const PER_R: usize = 65536 / 64;
    let mut bits = vec![0u64; 256 * PER_R];
    bits.par_chunks_mut(PER_R)
        .enumerate()
        .for_each(|(r, words)| {
            for g in 0..256usize {
                for b in 0..256usize {
                    let (h, s, v) = rgb_to_hsv(r as u8, g as u8, b as u8);
                    if color.contains(h, s, v) {
                        let i = (g << 8) | b;
                        words[i >> 6] |= 1 << (i & 63);
                    }
                }
            }
        });
    bits
}

impl FrameSignal for ColorPresence {
    fn measure(&mut self, f: &Frame) -> f32 {
        let r = rect(f, &self.roi);
        let lut = self.table();
        let lut = lut.as_slice();
        let mut hits = 0u32;
        for y in r.y..r.y + r.h {
            for p in row(f, &r, y).chunks_exact(3) {
                let i = ((p[0] as usize) << 16) | ((p[1] as usize) << 8) | p[2] as usize;
                hits += ((lut[i >> 6] >> (i & 63)) & 1) as u32;
            }
        }
        hits as f32 / (r.w * r.h) as f32
    }
}

/// Fraction of pixels that are bright, unsaturated and on a strong edge.
pub struct BrightText {
    pub roi: NormRect,
    pub min_value: f32,
    pub max_saturation: f32,
}

impl FrameSignal for BrightText {
    fn measure(&mut self, f: &Frame) -> f32 {
        let r = rect(f, &self.roi);
        if r.w < 2 || r.h < 2 {
            return 0.0;
        }
        let stride = (f.width * 3) as usize;
        let mut hits = 0u32;
        for y in r.y..r.y + r.h - 1 {
            let start = ((y * f.width + r.x) * 3) as usize;
            // This row plus one pixel to the right, and the row below.
            let px = &f.rgb[start..start + stride + (r.w * 3) as usize];
            for i in (0..((r.w - 1) * 3) as usize).step_by(3) {
                let (s, v) = sat_val(px[i], px[i + 1], px[i + 2]);
                if v < self.min_value || s > self.max_saturation {
                    continue;
                }
                let l = luma_at(px, i);
                let edge = (l - luma_at(px, i + 3))
                    .abs()
                    .max((l - luma_at(px, i + stride)).abs());
                if edge > 0.25 {
                    hits += 1;
                }
            }
        }
        hits as f32 / ((r.w - 1) * (r.h - 1)) as f32
    }
}

/// Mean absolute luma difference from the previous frame.
pub struct RoiChange {
    pub roi: NormRect,
    prev: Option<(u32, u32, Vec<f32>)>,
    /// Reused buffer for the current frame (no allocation per frame).
    cur: Vec<f32>,
}

impl RoiChange {
    pub fn new(roi: NormRect) -> Self {
        RoiChange {
            roi,
            prev: None,
            cur: Vec::new(),
        }
    }
}

impl FrameSignal for RoiChange {
    fn measure(&mut self, f: &Frame) -> f32 {
        let r = rect(f, &self.roi);
        let mut cur = std::mem::take(&mut self.cur);
        cur.clear();
        for y in r.y..r.y + r.h {
            cur.extend(
                row(f, &r, y)
                    .chunks_exact(3)
                    .map(|p| luma([p[0], p[1], p[2]])),
            );
        }
        let v = match &self.prev {
            Some((w, h, prev)) if *w == r.w && *h == r.h => {
                cur.iter()
                    .zip(prev)
                    .map(|(a, b)| (a - b).abs())
                    .sum::<f32>()
                    / cur.len() as f32
            }
            _ => 0.0,
        };
        // Swap so the old buffer is reused next frame.
        if let Some((_, _, old)) = self.prev.replace((r.w, r.h, cur)) {
            self.cur = old;
        }
        v
    }
}

/// Loudness of short windows relative to a rolling baseline, mapped to 0..1.
/// A window 4x louder (RMS) than the recent average maps to 1.0.
pub struct AudioPeak {
    window_s: f32,
    baseline_windows: usize,
    acc: f64,
    acc_n: usize,
    consumed: u64,
    history: VecDeque<f32>,
    history_sum: f32,
}

impl AudioPeak {
    pub fn new(window_s: f32, baseline_s: f32) -> Self {
        let window_s = window_s.max(0.01);
        AudioPeak {
            window_s,
            baseline_windows: ((baseline_s / window_s).round() as usize).max(1),
            acc: 0.0,
            acc_n: 0,
            consumed: 0,
            history: VecDeque::new(),
            history_sum: 0.0,
        }
    }

    /// Returns (time, value) for each completed window.
    pub fn push(&mut self, samples: &[f32], sample_rate: u32) -> Vec<(f64, f32)> {
        let per_window = ((self.window_s * sample_rate as f32) as usize).max(1);
        let mut out = vec![];
        for &s in samples {
            self.acc += (s as f64) * (s as f64);
            self.acc_n += 1;
            self.consumed += 1;
            if self.acc_n == per_window {
                let rms = (self.acc / self.acc_n as f64).sqrt() as f32;
                let baseline = if self.history.is_empty() {
                    rms
                } else {
                    self.history_sum / self.history.len() as f32
                };
                let ratio = rms / baseline.max(1e-4);
                let v = ((ratio - 1.0) / 3.0).clamp(0.0, 1.0);
                let t = self.consumed as f64 / sample_rate as f64 - self.window_s as f64 / 2.0;
                out.push((t, v));
                self.history.push_back(rms);
                self.history_sum += rms;
                if self.history.len() > self.baseline_windows {
                    self.history_sum -= self.history.pop_front().unwrap_or(0.0);
                }
                self.acc = 0.0;
                self.acc_n = 0;
            }
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn frame_with_box(t: f64, color: [u8; 3], bx: NormRect) -> Frame {
        let (w, h) = (160, 90);
        let mut f = Frame::solid(t, w, h, [20, 30, 40]);
        let r = bx.to_pixels(w, h, false);
        for y in r.y..r.y + r.h {
            for x in r.x..r.x + r.w {
                let i = ((y * w + x) * 3) as usize;
                f.rgb[i..i + 3].copy_from_slice(&color);
            }
        }
        f
    }

    #[test]
    fn hsv_of_pure_yellow() {
        let (h, s, v) = rgb_to_hsv(255, 230, 0);
        assert!((50.0..58.0).contains(&h) && s > 0.99 && v > 0.99);
    }

    #[test]
    fn color_presence_counts_yellow() {
        let roi = NormRect::new(0.0, 0.0, 0.5, 0.5);
        let mut sig = ColorPresence::new(
            roi,
            HsvRange {
                h_min: 42.0,
                h_max: 62.0,
                s_min: 0.5,
                s_max: 1.0,
                v_min: 0.7,
                v_max: 1.0,
            },
        );
        let empty = Frame::solid(0.0, 160, 90, [10, 10, 10]);
        assert_eq!(sig.measure(&empty), 0.0);
        let f = frame_with_box(0.0, [255, 230, 0], NormRect::new(0.0, 0.0, 0.25, 0.25));
        let v = sig.measure(&f);
        assert!((0.2..0.3).contains(&v), "got {v}");
    }

    #[test]
    fn color_lut_matches_hsv_test() {
        // Wrapping red range exercises the h_min > h_max branch too.
        for color in [
            HsvRange {
                h_min: 42.0,
                h_max: 62.0,
                s_min: 0.55,
                s_max: 1.0,
                v_min: 0.8,
                v_max: 1.0,
            },
            HsvRange {
                h_min: 340.0,
                h_max: 20.0,
                s_min: 0.3,
                s_max: 0.9,
                v_min: 0.2,
                v_max: 0.95,
            },
        ] {
            let lut = color_lut(&color);
            for r in (0..256).step_by(3) {
                for g in (0..256).step_by(5) {
                    for b in 0..256 {
                        let (h, s, v) = rgb_to_hsv(r as u8, g as u8, b as u8);
                        let i = (r << 16) | (g << 8) | b;
                        assert_eq!(
                            (lut[i >> 6] >> (i & 63)) & 1 == 1,
                            color.contains(h, s, v),
                            "rgb {r},{g},{b}"
                        );
                    }
                }
            }
        }
    }

    #[test]
    fn bright_text_sees_white_edges() {
        let roi = NormRect::new(0.25, 0.25, 0.5, 0.5);
        let mut sig = BrightText {
            roi,
            min_value: 0.85,
            max_saturation: 0.25,
        };
        assert_eq!(
            sig.measure(&Frame::solid(0.0, 160, 90, [255, 255, 255])),
            0.0
        );
        let f = frame_with_box(0.0, [255, 255, 255], NormRect::new(0.4, 0.4, 0.2, 0.2));
        assert!(sig.measure(&f) > 0.0);
    }

    #[test]
    fn roi_change_detects_counter_tick() {
        let roi = NormRect::new(0.8, 0.0, 0.2, 0.2);
        let mut sig = RoiChange::new(roi);
        let a = Frame::solid(0.0, 160, 90, [0, 0, 0]);
        let b = frame_with_box(0.1, [255, 255, 255], NormRect::new(0.85, 0.05, 0.1, 0.1));
        assert_eq!(sig.measure(&a), 0.0);
        assert!(sig.measure(&b) > 0.1);
        assert_eq!(sig.measure(&b), 0.0);
    }

    #[test]
    fn audio_peak_flags_loud_burst() {
        let sr = 8000;
        let mut p = AudioPeak::new(0.1, 2.0);
        let quiet: Vec<f32> = (0..sr * 2)
            .map(|i| 0.01 * ((i as f32) * 0.3).sin())
            .collect();
        let loud: Vec<f32> = (0..sr / 5)
            .map(|i| 0.8 * ((i as f32) * 0.3).sin())
            .collect();
        let q = p.push(&quiet, sr as u32);
        assert!(q.iter().all(|(_, v)| *v < 0.1));
        let l = p.push(&loud, sr as u32);
        assert!(l.iter().any(|(_, v)| *v > 0.9));
    }
}
