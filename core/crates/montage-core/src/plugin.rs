//! Extension points.
//!
//! New detection techniques (an ONNX model that reads the kill feed, OCR of the
//! elimination counter, a game-specific audio fingerprint...) plug in as
//! signal factories. A preset then refers to them with
//! `{"kind": "plugin", "plugin": "<name>", "roi": {...}, "params": {...}}`.

use std::collections::BTreeMap;
use std::sync::Arc;

use serde_json::Value;

use crate::detect::signals::{BrightText, ColorPresence, RoiChange};
use crate::detect::FrameSignal;
use crate::geometry::NormRect;
use crate::preset::SignalKind;
use crate::{Error, Result};

pub type SignalFactory =
    Arc<dyn Fn(Option<NormRect>, &Value) -> Result<Box<dyn FrameSignal>> + Send + Sync>;

/// Holds plugin signal factories. Built-in kinds are always available.
#[derive(Clone, Default)]
pub struct Registry {
    signals: BTreeMap<String, SignalFactory>,
}

impl Registry {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn register_signal(&mut self, name: impl Into<String>, factory: SignalFactory) {
        self.signals.insert(name.into(), factory);
    }

    pub fn plugin_names(&self) -> Vec<String> {
        self.signals.keys().cloned().collect()
    }

    pub fn build_signal(&self, kind: &SignalKind) -> Result<Box<dyn FrameSignal>> {
        Ok(match kind {
            SignalKind::ColorPresence { roi, color } => Box::new(ColorPresence {
                roi: *roi,
                color: *color,
            }),
            SignalKind::BrightText {
                roi,
                min_value,
                max_saturation,
            } => Box::new(BrightText {
                roi: *roi,
                min_value: *min_value,
                max_saturation: *max_saturation,
            }),
            SignalKind::RoiChange { roi } => Box::new(RoiChange::new(*roi)),
            SignalKind::Plugin {
                plugin,
                roi,
                params,
            } => {
                let f = self
                    .signals
                    .get(plugin)
                    .ok_or_else(|| Error::NotFound(format!("signal plugin '{plugin}'")))?;
                f(*roi, params)?
            }
            SignalKind::AudioPeak { .. } => {
                return Err(Error::Other("audio signals are not frame signals".into()))
            }
        })
    }
}
