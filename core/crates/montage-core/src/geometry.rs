use serde::{Deserialize, Serialize};

/// A rectangle in normalized frame coordinates (0..1 on both axes, origin top-left).
///
/// Normalized coordinates keep presets, blur regions and project files
/// independent of capture resolution (1080p, 1440p, 4K, phone captures...).
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct NormRect {
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
}

impl NormRect {
    pub const FULL: NormRect = NormRect {
        x: 0.0,
        y: 0.0,
        w: 1.0,
        h: 1.0,
    };

    pub fn new(x: f32, y: f32, w: f32, h: f32) -> Self {
        NormRect { x, y, w, h }.clamped()
    }

    /// Clamp into the unit square, keeping a minimum size of one thousandth.
    pub fn clamped(self) -> Self {
        let x = self.x.clamp(0.0, 0.999);
        let y = self.y.clamp(0.0, 0.999);
        let w = self.w.clamp(0.001, 1.0 - x);
        let h = self.h.clamp(0.001, 1.0 - y);
        NormRect { x, y, w, h }
    }

    pub fn is_valid(&self) -> bool {
        self.x >= 0.0
            && self.y >= 0.0
            && self.w > 0.0
            && self.h > 0.0
            && self.x + self.w <= 1.0001
            && self.y + self.h <= 1.0001
    }

    /// Convert to integer pixels for a frame of `width` x `height`.
    /// The result always lies inside the frame and is at least 1x1.
    /// When `even` is set, every value is rounded down to an even number,
    /// which chroma-subsampled (yuv420) filters require.
    pub fn to_pixels(&self, width: u32, height: u32, even: bool) -> PixelRect {
        let r = self.clamped();
        let mut x = (r.x * width as f32).floor() as u32;
        let mut y = (r.y * height as f32).floor() as u32;
        let mut w = (r.w * width as f32).round().max(1.0) as u32;
        let mut h = (r.h * height as f32).round().max(1.0) as u32;
        x = x.min(width.saturating_sub(1));
        y = y.min(height.saturating_sub(1));
        w = w.min(width - x);
        h = h.min(height - y);
        if even {
            x &= !1;
            y &= !1;
            w = (w & !1).max(2).min((width - x) & !1);
            h = (h & !1).max(2).min((height - y) & !1);
        }
        PixelRect { x, y, w, h }
    }

    pub fn lerp(&self, other: &NormRect, t: f32) -> NormRect {
        let t = t.clamp(0.0, 1.0);
        NormRect {
            x: self.x + (other.x - self.x) * t,
            y: self.y + (other.y - self.y) * t,
            w: self.w + (other.w - self.w) * t,
            h: self.h + (other.h - self.h) * t,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct PixelRect {
    pub x: u32,
    pub y: u32,
    pub w: u32,
    pub h: u32,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pixels_stay_inside_frame() {
        let r = NormRect {
            x: 0.9,
            y: 0.9,
            w: 0.5,
            h: 0.5,
        };
        let p = r.to_pixels(1920, 1080, true);
        assert!(p.x + p.w <= 1920 && p.y + p.h <= 1080);
        assert_eq!(p.x % 2, 0);
        assert_eq!(p.w % 2, 0);
    }

    #[test]
    fn full_rect_maps_to_full_frame() {
        let p = NormRect::FULL.to_pixels(1280, 720, false);
        assert_eq!(
            p,
            PixelRect {
                x: 0,
                y: 0,
                w: 1280,
                h: 720
            }
        );
    }
}
