//! Region blur / redaction.
//!
//! A blur region covers a rectangle of the *source* media for a time range.
//! The rectangle can move: keyframes are linearly interpolated. Times are in
//! source seconds so a region stays attached to the footage even when the
//! montage is re-cut or reordered.

use serde::{Deserialize, Serialize};

use crate::geometry::NormRect;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct BlurRegion {
    pub id: String,
    #[serde(default)]
    pub label: String,
    pub media_id: String,
    pub start_s: f64,
    pub end_s: f64,
    /// Sorted by time. With one keyframe the region is static. Loading
    /// sorts them and drops keyframes with a non-finite time, so hand-edited
    /// or AI-written projects can't make the rectangle jump around.
    #[serde(deserialize_with = "sorted_keyframes")]
    pub keyframes: Vec<BlurKeyframe>,
    #[serde(default)]
    pub style: BlurStyle,
    /// 1..100; maps to blur radius / pixel block size.
    #[serde(default = "default_strength")]
    pub strength: u32,
    #[serde(default = "yes")]
    pub enabled: bool,
}

fn sorted_keyframes<'de, D>(d: D) -> Result<Vec<BlurKeyframe>, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let mut k = Vec::<BlurKeyframe>::deserialize(d)?;
    k.retain(|kf| kf.t.is_finite());
    k.sort_by(|a, b| a.t.total_cmp(&b.t));
    Ok(k)
}

fn default_strength() -> u32 {
    40
}
fn yes() -> bool {
    true
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct BlurKeyframe {
    pub t: f64,
    pub rect: NormRect,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum BlurStyle {
    #[default]
    Gaussian,
    Pixelate,
    /// Solid black box.
    Redact,
}

/// A static piece of a (possibly moving) blur region.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct BlurSegment {
    pub start_s: f64,
    pub end_s: f64,
    pub rect: NormRect,
}

impl BlurRegion {
    pub fn new_static(
        id: impl Into<String>,
        media_id: impl Into<String>,
        start_s: f64,
        end_s: f64,
        rect: NormRect,
    ) -> Self {
        BlurRegion {
            id: id.into(),
            label: String::new(),
            media_id: media_id.into(),
            start_s,
            end_s,
            keyframes: vec![BlurKeyframe { t: start_s, rect }],
            style: BlurStyle::Gaussian,
            strength: default_strength(),
            enabled: true,
        }
    }

    pub fn rect_at(&self, t: f64) -> Option<NormRect> {
        let k = &self.keyframes;
        let first = k.first()?;
        if k.len() == 1 || t <= first.t {
            return Some(first.rect);
        }
        for w in k.windows(2) {
            if t <= w[1].t {
                let span = (w[1].t - w[0].t).max(1e-9);
                return Some(w[0].rect.lerp(&w[1].rect, ((t - w[0].t) / span) as f32));
            }
        }
        Some(k.last()?.rect)
    }

    /// Approximate the region by static segments of at most `step_s`
    /// (static regions produce a single segment), clipped to `[from, to]`.
    pub fn segments(&self, from: f64, to: f64, step_s: f64) -> Vec<BlurSegment> {
        let s = self.start_s.max(from);
        let e = self.end_s.min(to);
        if !self.enabled || e <= s {
            return vec![];
        }
        if self.keyframes.len() <= 1 {
            return self
                .rect_at(s)
                .map(|rect| BlurSegment {
                    start_s: s,
                    end_s: e,
                    rect,
                })
                .into_iter()
                .collect();
        }
        let step = step_s.max(1.0 / 30.0);
        let mut out = vec![];
        let mut t = s;
        while t < e {
            let n = (t + step).min(e);
            if let Some(rect) = self.rect_at((t + n) / 2.0) {
                out.push(BlurSegment {
                    start_s: t,
                    end_s: n,
                    rect,
                });
            }
            t = n;
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn moving_region_interpolates() {
        let mut r = BlurRegion::new_static("b1", "v1", 0.0, 2.0, NormRect::new(0.0, 0.0, 0.1, 0.1));
        r.keyframes.push(BlurKeyframe {
            t: 2.0,
            rect: NormRect::new(0.5, 0.0, 0.1, 0.1),
        });
        let mid = r.rect_at(1.0).unwrap();
        assert!((mid.x - 0.25).abs() < 1e-4);
        let segs = r.segments(0.0, 10.0, 0.5);
        assert_eq!(segs.len(), 4);
        assert!(segs[0].rect.x < segs[3].rect.x);
    }

    #[test]
    fn static_region_one_segment_clipped() {
        let r = BlurRegion::new_static("b1", "v1", 5.0, 50.0, NormRect::new(0.1, 0.1, 0.2, 0.2));
        let segs = r.segments(10.0, 20.0, 0.25);
        assert_eq!(segs.len(), 1);
        assert_eq!((segs[0].start_s, segs[0].end_s), (10.0, 20.0));
    }

    #[test]
    fn loading_sorts_out_of_order_keyframes() {
        let json = r#"{"id":"b1","media_id":"v1","start_s":0.0,"end_s":2.0,"keyframes":[
            {"t":2.0,"rect":{"x":0.5,"y":0.0,"w":0.1,"h":0.1}},
            {"t":0.0,"rect":{"x":0.0,"y":0.0,"w":0.1,"h":0.1}}]}"#;
        let r: BlurRegion = serde_json::from_str(json).unwrap();
        assert_eq!(r.keyframes[0].t, 0.0);
        let mid = r.rect_at(1.0).unwrap();
        assert!((mid.x - 0.25).abs() < 1e-4);
    }
}
