//! Game presets.
//!
//! A preset tells the detector *where* to look on screen (regions of interest
//! on the game's HUD), *what* to measure there (signals), how measurements
//! become gameplay *events* (eliminations, headshots...), how events combine
//! into *combos* (double/triple kills) and how moments are cut into clips.
//!
//! Presets are plain JSON so they can be edited in the app, shared, and
//! updated when a game patch moves the HUD. Collections are maps keyed by id
//! (not arrays) so a user's edits can be stored as an RFC 7396 JSON Merge
//! Patch on top of the shipped preset: when we publish a new Fortnite preset,
//! the user's tweaks are re-applied on top of it instead of being lost.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::geometry::NormRect;
use crate::{version, Error, Result};

pub const PRESET_SCHEMA_VERSION: u32 = 1;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Preset {
    pub schema_version: u32,
    /// Stable identifier, e.g. `fortnite`.
    pub id: String,
    pub name: String,
    /// Dotted calendar version (`2026.12.0`); bumped whenever the preset changes.
    pub version: String,
    #[serde(default)]
    pub description: String,
    /// Free-text note on which game versions / HUD layouts this targets.
    #[serde(default)]
    pub game_compat: String,
    /// Aspect ratio the regions were authored against (e.g. 16:9).
    #[serde(default = "default_aspect")]
    pub reference_aspect: [u32; 2],
    #[serde(default)]
    pub analysis: AnalysisSettings,
    pub signals: BTreeMap<String, SignalDef>,
    pub events: BTreeMap<String, EventDef>,
    #[serde(default)]
    pub combos: BTreeMap<String, ComboDef>,
    #[serde(default)]
    pub clip: ClipSettings,
    #[serde(default)]
    pub montage: MontageSettings,
    /// Regions users commonly want blurred (names, party chat, etc.).
    #[serde(default)]
    pub blur_suggestions: BTreeMap<String, BlurSuggestion>,
    /// Anything a newer app or plugin wrote that this build does not know.
    #[serde(flatten)]
    pub extra: serde_json::Map<String, Value>,
}

fn default_aspect() -> [u32; 2] {
    [16, 9]
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct AnalysisSettings {
    /// Frames per second sampled for analysis (not the video's frame rate).
    pub sample_fps: f32,
    /// Frames are scaled to this width before analysis; regions are normalized
    /// so this only trades accuracy for speed.
    pub analysis_width: u32,
    /// Also analyze the audio track (gunfire / elimination sound cues).
    pub use_audio: bool,
}

impl Default for AnalysisSettings {
    fn default() -> Self {
        Self {
            sample_fps: 10.0,
            analysis_width: 960,
            use_audio: true,
        }
    }
}

/// A measurement taken every sampled frame (or audio window).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SignalDef {
    #[serde(default)]
    pub label: String,
    #[serde(flatten)]
    pub kind: SignalKind,
    /// Exponential smoothing factor 0..1 (0 = none).
    #[serde(default)]
    pub smoothing: f32,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum SignalKind {
    /// Fraction of pixels in `roi` whose HSV color falls inside the range.
    /// Good for colored HUD text such as yellow headshot damage numbers.
    ColorPresence { roi: NormRect, color: HsvRange },
    /// Fraction of bright, low-saturation (white-ish) pixels that sit on a
    /// strong edge. Picks up HUD text popping in (e.g. the elimination callout).
    BrightText {
        roi: NormRect,
        #[serde(default = "default_min_value")]
        min_value: f32,
        #[serde(default = "default_max_sat")]
        max_saturation: f32,
    },
    /// Mean absolute luma change in `roi` between consecutive samples.
    /// Good for counters (the elimination count ticking up).
    RoiChange { roi: NormRect },
    /// Short-window loudness relative to a rolling baseline (0..1).
    AudioPeak {
        #[serde(default = "default_window")]
        window_s: f32,
        #[serde(default = "default_baseline")]
        baseline_s: f32,
    },
    /// Provided by a plugin registered in [`crate::plugin::Registry`].
    Plugin {
        plugin: String,
        #[serde(default)]
        roi: Option<NormRect>,
        #[serde(default)]
        params: Value,
    },
}

fn default_min_value() -> f32 {
    0.85
}
fn default_max_sat() -> f32 {
    0.25
}
fn default_window() -> f32 {
    0.1
}
fn default_baseline() -> f32 {
    3.0
}

impl SignalKind {
    pub fn roi(&self) -> Option<NormRect> {
        match self {
            SignalKind::ColorPresence { roi, .. }
            | SignalKind::BrightText { roi, .. }
            | SignalKind::RoiChange { roi } => Some(*roi),
            SignalKind::Plugin { roi, .. } => *roi,
            SignalKind::AudioPeak { .. } => None,
        }
    }
    pub fn is_audio(&self) -> bool {
        matches!(self, SignalKind::AudioPeak { .. })
    }
}

/// HSV range. Hue in degrees 0..360 (may wrap, e.g. 340..20 for red),
/// saturation and value 0..1.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct HsvRange {
    pub h_min: f32,
    pub h_max: f32,
    pub s_min: f32,
    #[serde(default = "one")]
    pub s_max: f32,
    pub v_min: f32,
    #[serde(default = "one")]
    pub v_max: f32,
}
fn one() -> f32 {
    1.0
}

impl HsvRange {
    pub fn contains(&self, h: f32, s: f32, v: f32) -> bool {
        let hue_ok = if self.h_min <= self.h_max {
            h >= self.h_min && h <= self.h_max
        } else {
            h >= self.h_min || h <= self.h_max
        };
        hue_ok && s >= self.s_min && s <= self.s_max && v >= self.v_min && v <= self.v_max
    }
}

/// Turns a signal into discrete events with hysteresis.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct EventDef {
    pub label: String,
    pub trigger: Trigger,
    /// Minimum time between two events of this type.
    #[serde(default = "default_cooldown")]
    pub cooldown_s: f32,
    /// Points this event adds to a moment's score.
    pub score: f32,
    /// Events used only as supporting evidence are not highlights on their own.
    #[serde(default = "yes")]
    pub highlight: bool,
    /// Optional: only count this event if another event type happens within
    /// `window_s` (e.g. headshot must be near an elimination for a headshot kill).
    #[serde(default)]
    pub requires: Option<Requirement>,
}
fn default_cooldown() -> f32 {
    1.0
}
fn yes() -> bool {
    true
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Trigger {
    pub signal: String,
    /// Fire when the signal rises above this value...
    pub rise_above: f32,
    /// ...and re-arm once it falls below this one.
    pub fall_below: f32,
    /// The signal must stay above `rise_above` this long.
    #[serde(default)]
    pub min_duration_s: f32,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Requirement {
    pub event: String,
    pub window_s: f32,
}

/// N events of one type within a time window (double kill, triple kill...).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ComboDef {
    pub label: String,
    pub event: String,
    pub count: u32,
    pub window_s: f32,
    pub bonus: f32,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ClipSettings {
    pub pre_roll_s: f32,
    pub post_roll_s: f32,
    /// Moments closer than this are merged into one clip.
    pub merge_gap_s: f32,
    pub max_clip_s: f32,
}
impl Default for ClipSettings {
    fn default() -> Self {
        Self {
            pre_roll_s: 4.0,
            post_roll_s: 2.0,
            merge_gap_s: 2.0,
            max_clip_s: 25.0,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct MontageSettings {
    /// 0 = no limit.
    pub target_duration_s: f32,
    pub min_score: f32,
    pub order: ClipOrder,
}
impl Default for MontageSettings {
    fn default() -> Self {
        Self {
            target_duration_s: 90.0,
            min_score: 10.0,
            order: ClipOrder::Chronological,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ClipOrder {
    Chronological,
    /// Best moments first.
    ScoreDescending,
    /// Build up: weaker moments first, best moment last.
    ScoreAscending,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct BlurSuggestion {
    pub label: String,
    pub roi: NormRect,
}

impl Preset {
    pub fn from_json(s: &str) -> Result<Self> {
        let p: Preset = serde_json::from_str(s)?;
        p.validate()?;
        Ok(p)
    }

    pub fn to_json_pretty(&self) -> Result<String> {
        Ok(serde_json::to_string_pretty(self)?)
    }

    /// Check internal references and value ranges.
    pub fn validate(&self) -> Result<()> {
        let bad = |m: String| Err(Error::InvalidPreset(format!("{}: {m}", self.id)));
        if self.schema_version > PRESET_SCHEMA_VERSION {
            return bad(format!(
                "schema_version {} is newer than supported {}",
                self.schema_version, PRESET_SCHEMA_VERSION
            ));
        }
        if self.id.trim().is_empty() {
            return bad("empty id".into());
        }
        // The id names files on disk (`downloaded/<id>.json`,
        // `user/<id>.patch.json`), so a downloaded or hand-written preset
        // must not be able to point outside the preset folder.
        if self.id.len() > 64
            || !self
                .id
                .chars()
                .all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-')
        {
            return bad("id may only use letters, digits, '_' and '-' (max 64)".into());
        }
        if !(1.0..=60.0).contains(&self.analysis.sample_fps) {
            return bad("analysis.sample_fps must be between 1 and 60".into());
        }
        for (id, s) in &self.signals {
            if let Some(r) = s.kind.roi() {
                if !r.is_valid() {
                    return bad(format!("signal '{id}' has a region outside the frame"));
                }
            }
            if !(0.0..1.0).contains(&s.smoothing) {
                return bad(format!("signal '{id}' smoothing must be in [0,1)"));
            }
        }
        for (id, e) in &self.events {
            if !self.signals.contains_key(&e.trigger.signal) {
                return bad(format!(
                    "event '{id}' uses unknown signal '{}'",
                    e.trigger.signal
                ));
            }
            if e.trigger.fall_below > e.trigger.rise_above {
                return bad(format!("event '{id}': fall_below must be <= rise_above"));
            }
            if let Some(r) = &e.requires {
                if !self.events.contains_key(&r.event) {
                    return bad(format!("event '{id}' requires unknown event '{}'", r.event));
                }
            }
        }
        for (id, c) in &self.combos {
            if !self.events.contains_key(&c.event) {
                return bad(format!("combo '{id}' uses unknown event '{}'", c.event));
            }
            if c.count < 2 {
                return bad(format!("combo '{id}' count must be at least 2"));
            }
        }
        Ok(())
    }

    /// Return a copy with a JSON merge patch applied (user edits).
    pub fn with_patch(&self, patch: &Value) -> Result<Preset> {
        let mut doc = serde_json::to_value(self)?;
        merge_patch(&mut doc, patch);
        let p: Preset = serde_json::from_value(doc)?;
        p.validate()?;
        Ok(p)
    }

    /// Compute the merge patch that turns `base` into `self`.
    pub fn diff_from(&self, base: &Preset) -> Result<Value> {
        Ok(make_patch(
            &serde_json::to_value(base)?,
            &serde_json::to_value(self)?,
        ))
    }
}

/// RFC 7396 JSON Merge Patch.
pub fn merge_patch(target: &mut Value, patch: &Value) {
    if let Value::Object(p) = patch {
        if !target.is_object() {
            *target = Value::Object(Default::default());
        }
        let t = target.as_object_mut().expect("object");
        for (k, v) in p {
            if v.is_null() {
                t.remove(k);
            } else {
                merge_patch(t.entry(k.clone()).or_insert(Value::Null), v);
            }
        }
    } else {
        *target = patch.clone();
    }
}

/// Smallest merge patch `p` such that `merge_patch(base, p) == target`.
pub fn make_patch(base: &Value, target: &Value) -> Value {
    match (base, target) {
        (Value::Object(b), Value::Object(t)) => {
            let mut out = serde_json::Map::new();
            for (k, bv) in b {
                match t.get(k) {
                    None => {
                        out.insert(k.clone(), Value::Null);
                    }
                    Some(tv) if tv != bv => {
                        out.insert(k.clone(), make_patch(bv, tv));
                    }
                    _ => {}
                }
            }
            for (k, tv) in t {
                if !b.contains_key(k) {
                    out.insert(k.clone(), tv.clone());
                }
            }
            Value::Object(out)
        }
        _ => target.clone(),
    }
}

/// Presets compiled into the app so it works offline on first launch.
pub fn builtin_presets() -> Vec<Preset> {
    const FORTNITE: &str = include_str!("../../../../presets/fortnite.json");
    vec![Preset::from_json(FORTNITE).expect("bundled fortnite preset is valid")]
}

/// One entry of the published preset index (`presets/index.json`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct IndexEntry {
    pub id: String,
    pub name: String,
    pub version: String,
    /// URL (or path relative to the index) of the preset JSON.
    pub url: String,
    #[serde(default)]
    pub sha256: Option<String>,
    #[serde(default = "default_schema")]
    pub schema_version: u32,
}
fn default_schema() -> u32 {
    1
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PresetIndex {
    pub presets: Vec<IndexEntry>,
}

/// Where a preset in the registry came from.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PresetSource {
    Builtin,
    Downloaded,
    UserCreated,
}

#[derive(Debug, Clone, Serialize)]
pub struct PresetInfo {
    pub id: String,
    pub name: String,
    pub version: String,
    pub source: PresetSource,
    pub has_user_edits: bool,
}

/// Loads presets from three layers, later layers winning:
///
/// 1. built-in presets compiled into the binary,
/// 2. downloaded updates in `<dir>/downloaded/<id>.json` (only if newer),
/// 3. user edits in `<dir>/user/<id>.patch.json` (merge patches) and
///    user-created presets in `<dir>/user/<id>.json`.
pub struct PresetRegistry {
    dir: Option<PathBuf>,
    base: BTreeMap<String, (Preset, PresetSource)>,
    patches: BTreeMap<String, Value>,
}

impl PresetRegistry {
    /// Registry with only the built-in presets and no storage.
    pub fn builtin_only() -> Self {
        let mut base = BTreeMap::new();
        for p in builtin_presets() {
            base.insert(p.id.clone(), (p, PresetSource::Builtin));
        }
        Self {
            dir: None,
            base,
            patches: BTreeMap::new(),
        }
    }

    /// Open (and create) a preset directory.
    pub fn open(dir: impl Into<PathBuf>) -> Result<Self> {
        let dir = dir.into();
        let mut reg = Self::builtin_only();
        for sub in ["downloaded", "user"] {
            let d = dir.join(sub);
            std::fs::create_dir_all(&d).map_err(|e| Error::io(&d, e))?;
        }
        for (path, name) in json_files(&dir.join("downloaded"))? {
            // A damaged download must not stop the engine from starting: fall
            // back to the built-in preset; the next update check replaces it.
            let Ok(p) = read_preset(&path) else {
                continue;
            };
            let newer = reg
                .base
                .get(&p.id)
                .map(|(b, _)| version::is_newer(&p.version, &b.version));
            if newer.unwrap_or(true) && name == p.id {
                reg.base.insert(p.id.clone(), (p, PresetSource::Downloaded));
            }
        }
        for (path, name) in json_files(&dir.join("user"))? {
            // A damaged user file (crash mid-write by an older build, hand
            // edit gone wrong) must not stop the engine from starting. Move it
            // aside instead of deleting it so the user's work can be recovered,
            // and so a later save does not silently overwrite it.
            if let Some(id) = name.strip_suffix(".patch") {
                match read_patch(&path) {
                    Ok(patch) => {
                        reg.patches.insert(id.to_string(), patch);
                    }
                    Err(e) => quarantine(&path, &e),
                }
            } else {
                match read_preset(&path) {
                    Ok(p) => {
                        // A download that took the id of the user's own
                        // preset (older builds allowed it) must not hide it.
                        let free = matches!(
                            reg.base.get(&p.id),
                            None | Some((_, PresetSource::Downloaded))
                        );
                        if free {
                            reg.base
                                .insert(p.id.clone(), (p, PresetSource::UserCreated));
                        }
                    }
                    Err(e) => quarantine(&path, &e),
                }
            }
        }
        // Edits saved against an older preset can stop fitting once the app
        // ships a newer built-in (a signal they tuned was renamed, say). Left
        // in place, every `get` for that preset would fail and analysis would
        // be impossible, so set the edits aside and use the preset as shipped.
        let stale: Vec<String> = reg
            .patches
            .iter()
            .filter(|(id, patch)| {
                reg.base
                    .get(*id)
                    .is_some_and(|(b, _)| b.with_patch(patch).is_err())
            })
            .map(|(id, _)| id.clone())
            .collect();
        for id in stale {
            let path = dir.join("user").join(format!("{id}.patch.json"));
            if let Some(patch) = reg.patches.remove(&id) {
                let e = reg.base[&id].0.with_patch(&patch).unwrap_err();
                quarantine(&path, &e);
            }
        }
        reg.dir = Some(dir);
        Ok(reg)
    }

    pub fn list(&self) -> Vec<PresetInfo> {
        self.base
            .iter()
            .map(|(id, (p, src))| {
                let eff = self.get(id).unwrap_or_else(|_| p.clone());
                PresetInfo {
                    id: id.clone(),
                    name: eff.name,
                    version: p.version.clone(),
                    source: *src,
                    has_user_edits: self.patches.contains_key(id),
                }
            })
            .collect()
    }

    /// The effective preset: base layer plus the user's edits.
    pub fn get(&self, id: &str) -> Result<Preset> {
        let (base, _) = self
            .base
            .get(id)
            .ok_or_else(|| Error::NotFound(format!("preset '{id}'")))?;
        match self.patches.get(id) {
            Some(patch) => base.with_patch(patch),
            None => Ok(base.clone()),
        }
    }

    /// The preset without user edits.
    pub fn get_base(&self, id: &str) -> Result<Preset> {
        self.base
            .get(id)
            .map(|(p, _)| p.clone())
            .ok_or_else(|| Error::NotFound(format!("preset '{id}'")))
    }

    /// Save an edited preset. Built-in/downloaded presets store only the diff,
    /// so future updates still flow through.
    pub fn save_user_edit(&mut self, edited: &Preset) -> Result<()> {
        edited.validate()?;
        match self.base.get(&edited.id) {
            Some((base, src)) if *src != PresetSource::UserCreated => {
                let patch = edited.diff_from(base)?;
                if let Some(dir) = &self.dir {
                    let path = dir.join("user").join(format!("{}.patch.json", edited.id));
                    write_json(&path, &patch)?;
                }
                self.patches.insert(edited.id.clone(), patch);
            }
            _ => {
                if let Some(dir) = &self.dir {
                    let path = dir.join("user").join(format!("{}.json", edited.id));
                    write_json(&path, &serde_json::to_value(edited)?)?;
                }
                self.base.insert(
                    edited.id.clone(),
                    (edited.clone(), PresetSource::UserCreated),
                );
            }
        }
        Ok(())
    }

    /// Throw away the user's edits to a preset.
    pub fn reset_user_edits(&mut self, id: &str) -> Result<()> {
        self.patches.remove(id);
        if let Some(dir) = &self.dir {
            let path = dir.join("user").join(format!("{id}.patch.json"));
            if path.exists() {
                std::fs::remove_file(&path).map_err(|e| Error::io(&path, e))?;
            }
        }
        Ok(())
    }

    /// Entries from a downloaded index that are newer than what we have.
    pub fn updates_available(&self, index: &PresetIndex) -> Vec<IndexEntry> {
        index
            .presets
            .iter()
            .filter(|e| e.schema_version <= PRESET_SCHEMA_VERSION)
            .filter(|e| match self.base.get(&e.id) {
                // A preset the user made themselves is never replaced by a
                // downloaded one that happens to share its id.
                Some((_, PresetSource::UserCreated)) => false,
                Some((p, _)) => version::is_newer(&e.version, &p.version),
                None => true,
            })
            .cloned()
            .collect()
    }

    /// Install a downloaded preset. The user's edits stay and are re-applied;
    /// if they no longer fit the new preset the error says so and nothing changes.
    pub fn install_update(&mut self, preset_json: &str) -> Result<Preset> {
        let p = Preset::from_json(preset_json)?;
        // Installing over a user-created preset would hide it for good (the
        // downloaded layer loads first on the next start), so refuse.
        if let Some((_, PresetSource::UserCreated)) = self.base.get(&p.id) {
            return Err(Error::InvalidPreset(format!(
                "a preset you created already uses the id '{}'",
                p.id
            )));
        }
        // An older download would be used now but dropped again at the next
        // start (`open` keeps only newer ones), so refuse it up front.
        if let Some((cur, _)) = self.base.get(&p.id) {
            if version::is_newer(&cur.version, &p.version) {
                return Err(Error::InvalidPreset(format!(
                    "preset '{}' {} is older than the installed {}",
                    p.id, p.version, cur.version
                )));
            }
        }
        if let Some(patch) = self.patches.get(&p.id) {
            p.with_patch(patch)?;
        }
        if let Some(dir) = &self.dir {
            let path = dir.join("downloaded").join(format!("{}.json", p.id));
            write_atomic(&path, preset_json)?;
        }
        self.base
            .insert(p.id.clone(), (p.clone(), PresetSource::Downloaded));
        self.get(&p.id)
    }
}

fn json_files(dir: &Path) -> Result<Vec<(PathBuf, String)>> {
    let mut out = vec![];
    let rd = match std::fs::read_dir(dir) {
        Ok(rd) => rd,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(out),
        Err(e) => return Err(Error::io(dir, e)),
    };
    for entry in rd {
        let entry = entry.map_err(|e| Error::io(dir, e))?;
        let path = entry.path();
        if path.extension().and_then(|e| e.to_str()) == Some("json") {
            if let Some(stem) = path.file_stem().and_then(|s| s.to_str()) {
                out.push((path.clone(), stem.to_string()));
            }
        }
    }
    out.sort();
    Ok(out)
}

fn read_preset(path: &Path) -> Result<Preset> {
    let text = std::fs::read_to_string(path).map_err(|e| Error::io(path, e))?;
    Preset::from_json(&text)
}

fn read_patch(path: &Path) -> Result<Value> {
    let text = std::fs::read_to_string(path).map_err(|e| Error::io(path, e))?;
    let v: Value = serde_json::from_str(&text)?;
    if !v.is_object() {
        return Err(Error::InvalidPreset(format!(
            "{}: preset edits must be a JSON object",
            path.display()
        )));
    }
    Ok(v)
}

/// Rename an unreadable user file to `<name>.json.corrupt` so it is skipped
/// from now on but kept for manual recovery.
fn quarantine(path: &Path, err: &Error) {
    let dest = path.with_extension("json.corrupt");
    eprintln!(
        "preset: skipping unreadable {} ({err}); kept as {}",
        path.display(),
        dest.display()
    );
    let _ = std::fs::rename(path, &dest);
}

fn write_json(path: &Path, v: &Value) -> Result<()> {
    write_atomic(path, &serde_json::to_string_pretty(v)?)
}

/// Write via a temp file + rename so an interrupted write (crash, power loss,
/// app killed on Android) never leaves a truncated preset behind.
fn write_atomic(path: &Path, text: &str) -> Result<()> {
    let tmp = path.with_extension("json.tmp");
    std::fs::write(&tmp, text).map_err(|e| Error::io(&tmp, e))?;
    std::fs::rename(&tmp, path).map_err(|e| Error::io(path, e))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn builtin_fortnite_is_valid() {
        let reg = PresetRegistry::builtin_only();
        let p = reg.get("fortnite").unwrap();
        assert!(p.events.contains_key("elimination"));
        assert!(p.combos.values().any(|c| c.count == 2));
    }

    #[test]
    fn merge_patch_round_trip() {
        let base = json!({"a": 1, "b": {"c": 2, "d": 3}, "e": [1, 2]});
        let target = json!({"a": 1, "b": {"c": 5}, "e": [3], "f": true});
        let patch = make_patch(&base, &target);
        let mut doc = base.clone();
        merge_patch(&mut doc, &patch);
        assert_eq!(doc, target);
    }

    #[test]
    fn user_edits_survive_preset_update() {
        let dir = tempfile::tempdir().unwrap();
        let mut reg = PresetRegistry::open(dir.path()).unwrap();
        let mut edited = reg.get("fortnite").unwrap();
        edited.clip.pre_roll_s = 7.5;
        reg.save_user_edit(&edited).unwrap();

        // Ship a newer preset that changes something else.
        let mut newer = reg.get_base("fortnite").unwrap();
        newer.version = "2099.1.0".into();
        newer.clip.post_roll_s = 3.25;
        reg.install_update(&newer.to_json_pretty().unwrap())
            .unwrap();

        // Re-open from disk to make sure everything persisted.
        let reg = PresetRegistry::open(dir.path()).unwrap();
        let eff = reg.get("fortnite").unwrap();
        assert_eq!(eff.version, "2099.1.0");
        assert_eq!(eff.clip.pre_roll_s, 7.5);
        assert_eq!(eff.clip.post_roll_s, 3.25);
        assert!(reg.list()[0].has_user_edits);
    }

    #[test]
    fn corrupt_download_falls_back_to_builtin() {
        let dir = tempfile::tempdir().unwrap();
        PresetRegistry::open(dir.path()).unwrap();
        std::fs::write(
            dir.path().join("downloaded").join("fortnite.json"),
            "{\"trunc",
        )
        .unwrap();
        let reg = PresetRegistry::open(dir.path()).unwrap();
        let builtin = PresetRegistry::builtin_only().get("fortnite").unwrap();
        assert_eq!(reg.get("fortnite").unwrap().version, builtin.version);
    }

    #[test]
    fn corrupt_user_files_are_quarantined_not_fatal() {
        let dir = tempfile::tempdir().unwrap();
        PresetRegistry::open(dir.path()).unwrap();
        let user = dir.path().join("user");
        std::fs::write(user.join("fortnite.patch.json"), "{\"clip\": {").unwrap();
        std::fs::write(user.join("mine.json"), "not json").unwrap();
        let reg = PresetRegistry::open(dir.path()).unwrap();
        assert!(!reg.list().iter().any(|i| i.has_user_edits));
        assert!(reg.get("fortnite").is_ok());
        assert!(user.join("fortnite.patch.json.corrupt").exists());
        assert!(user.join("mine.json.corrupt").exists());
        assert!(!user.join("mine.json").exists());
        // Re-opening is clean and leaves the quarantined copies alone.
        PresetRegistry::open(dir.path()).unwrap();
        assert!(user.join("mine.json.corrupt").exists());
    }

    #[test]
    fn edits_that_no_longer_fit_are_set_aside() {
        let dir = tempfile::tempdir().unwrap();
        let user = dir.path().join("user");
        std::fs::create_dir_all(&user).unwrap();
        // Points an event at a signal the shipped preset does not have.
        let patch = r#"{"events":{"elimination":{"trigger":{"signal":"gone"}}}}"#;
        std::fs::write(user.join("fortnite.patch.json"), patch).unwrap();
        let reg = PresetRegistry::open(dir.path()).unwrap();
        assert!(reg.get("fortnite").is_ok());
        assert!(!reg.list()[0].has_user_edits);
        assert!(user.join("fortnite.patch.json.corrupt").exists());
    }

    #[test]
    fn rejects_ids_that_are_not_plain_file_names() {
        let mut p = PresetRegistry::builtin_only().get("fortnite").unwrap();
        for id in ["../evil", "a/b", "a\\b", "x.y"] {
            p.id = id.into();
            assert!(p.validate().is_err(), "{id}");
        }
        p.id = "apex-legends_2".into();
        assert!(p.validate().is_ok());
    }

    #[test]
    fn install_update_leaves_no_temp_file() {
        let dir = tempfile::tempdir().unwrap();
        let mut reg = PresetRegistry::open(dir.path()).unwrap();
        let mut newer = reg.get_base("fortnite").unwrap();
        newer.version = "2099.1.0".into();
        reg.install_update(&newer.to_json_pretty().unwrap())
            .unwrap();
        let names: Vec<_> = std::fs::read_dir(dir.path().join("downloaded"))
            .unwrap()
            .map(|e| e.unwrap().file_name().into_string().unwrap())
            .collect();
        assert_eq!(names, vec!["fortnite.json".to_string()]);
    }

    #[test]
    fn rejects_unknown_signal_reference() {
        let mut p = PresetRegistry::builtin_only().get("fortnite").unwrap();
        p.events.get_mut("elimination").unwrap().trigger.signal = "nope".into();
        assert!(p.validate().is_err());
    }

    #[test]
    fn update_index_filters_older() {
        let reg = PresetRegistry::builtin_only();
        let idx = PresetIndex {
            presets: vec![
                IndexEntry {
                    id: "fortnite".into(),
                    name: "Fortnite".into(),
                    version: "1.0.0".into(),
                    url: "x".into(),
                    sha256: None,
                    schema_version: 1,
                },
                IndexEntry {
                    id: "valorant".into(),
                    name: "Valorant".into(),
                    version: "1.0.0".into(),
                    url: "y".into(),
                    sha256: None,
                    schema_version: 1,
                },
            ],
        };
        let ups = reg.updates_available(&idx);
        assert_eq!(ups.len(), 1);
        assert_eq!(ups[0].id, "valorant");
    }

    #[test]
    fn download_never_replaces_a_user_created_preset() {
        let dir = tempfile::tempdir().unwrap();
        let mut reg = PresetRegistry::open(dir.path()).unwrap();
        let mut mine = reg.get("fortnite").unwrap();
        mine.id = "my_game".into();
        mine.name = "My Game".into();
        mine.version = "1.0.0".into();
        reg.save_user_edit(&mine).unwrap();

        let mut remote = mine.clone();
        remote.name = "Someone Else's Game".into();
        remote.version = "9.0.0".into();
        let idx = PresetIndex {
            presets: vec![IndexEntry {
                id: "my_game".into(),
                name: remote.name.clone(),
                version: remote.version.clone(),
                url: "x".into(),
                sha256: None,
                schema_version: 1,
            }],
        };
        assert!(reg.updates_available(&idx).is_empty());
        assert!(reg
            .install_update(&remote.to_json_pretty().unwrap())
            .is_err());

        let reg = PresetRegistry::open(dir.path()).unwrap();
        assert_eq!(reg.get("my_game").unwrap().name, "My Game");

        // A download left behind by an older build no longer hides it.
        std::fs::write(
            dir.path().join("downloaded").join("my_game.json"),
            remote.to_json_pretty().unwrap(),
        )
        .unwrap();
        let reg = PresetRegistry::open(dir.path()).unwrap();
        assert_eq!(reg.get("my_game").unwrap().name, "My Game");
    }

    #[test]
    fn older_download_is_refused() {
        let dir = tempfile::tempdir().unwrap();
        let mut reg = PresetRegistry::open(dir.path()).unwrap();
        let mut old = reg.get_base("fortnite").unwrap();
        old.version = "0.0.1".into();
        assert!(reg.install_update(&old.to_json_pretty().unwrap()).is_err());
        assert_ne!(reg.get("fortnite").unwrap().version, "0.0.1");
    }
}
