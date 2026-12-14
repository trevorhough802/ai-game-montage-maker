//! The `.gmmproj` project format.
//!
//! Goals:
//! - **Opens on any platform.** Media paths are stored relative to the project
//!   file with `/` separators. Every media entry also stores a content
//!   fingerprint, so when a project moves from a Windows PC to an Android phone
//!   (different folders, different drive letters) the app can find the footage
//!   again by scanning a folder the user points at.
//! - **Forward compatible.** Unknown fields (from newer app versions or
//!   plugins) are kept and written back untouched. Plugins store their data
//!   under `extensions.<plugin-id>`.
//! - **Plain UTF-8 JSON**, so projects diff and merge in git and are easy to debug.

use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::{Component, Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

use crate::blur::BlurRegion;
use crate::detect::Analysis;
use crate::export::ExportSettings;
use crate::montage::TimelineClip;
use crate::{Error, Result, ENGINE_VERSION};

pub const PROJECT_FORMAT: &str = "gmm-project";
pub const PROJECT_EXTENSION: &str = "gmmproj";
pub const PROJECT_SCHEMA_VERSION: u32 = 1;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Project {
    pub format: String,
    pub schema_version: u32,
    pub id: String,
    pub name: String,
    /// Unix milliseconds.
    pub created_at: u64,
    pub modified_at: u64,
    /// Engine version that last saved the project.
    #[serde(default)]
    pub saved_by: String,
    pub preset: PresetRef,
    #[serde(default)]
    pub media: Vec<MediaRef>,
    /// Detection results per media id.
    #[serde(default)]
    pub analyses: std::collections::BTreeMap<String, Analysis>,
    #[serde(default)]
    pub timeline: Vec<TimelineClip>,
    #[serde(default)]
    pub blur_regions: Vec<BlurRegion>,
    #[serde(default)]
    pub export: ExportSettings,
    /// Plugin data, keyed by plugin id.
    #[serde(default)]
    pub extensions: Map<String, Value>,
    /// Fields this build does not understand (kept on save).
    #[serde(flatten)]
    pub unknown: Map<String, Value>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PresetRef {
    pub id: String,
    pub version: String,
    /// Project-specific overrides as a JSON merge patch on the preset.
    #[serde(default)]
    pub overrides: Option<Value>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct MediaRef {
    pub id: String,
    /// Relative to the project file, `/`-separated, when the media lives
    /// next to or below the project. Otherwise absolute.
    pub path: String,
    /// Where the media was when it was imported (for display only).
    #[serde(default)]
    pub original_path: String,
    pub fingerprint: Fingerprint,
    #[serde(default)]
    pub info: Option<crate::media::MediaInfo>,
}

/// Cheap identity check that survives renames and copies across devices:
/// file size + BLAKE3 hash of the first and last 1 MiB.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Fingerprint {
    pub size: u64,
    pub head_tail_blake3: String,
}

const FP_CHUNK: u64 = 1 << 20;

impl Fingerprint {
    pub fn of_file(path: &Path) -> Result<Self> {
        let mut f = File::open(path).map_err(|e| Error::io(path, e))?;
        let size = f.metadata().map_err(|e| Error::io(path, e))?.len();
        let mut h = blake3::Hasher::new();
        h.update(&size.to_le_bytes());
        let mut buf = vec![0u8; FP_CHUNK.min(size) as usize];
        f.read_exact(&mut buf).map_err(|e| Error::io(path, e))?;
        h.update(&buf);
        if size > FP_CHUNK {
            let start = size.saturating_sub(FP_CHUNK).max(FP_CHUNK);
            f.seek(SeekFrom::Start(start))
                .map_err(|e| Error::io(path, e))?;
            let mut tail = Vec::new();
            f.read_to_end(&mut tail).map_err(|e| Error::io(path, e))?;
            h.update(&tail);
        }
        Ok(Fingerprint {
            size,
            head_tail_blake3: h.finalize().to_hex().to_string(),
        })
    }
}

pub fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

impl Project {
    pub fn new(name: impl Into<String>, preset_id: &str, preset_version: &str) -> Self {
        let now = now_ms();
        Project {
            format: PROJECT_FORMAT.into(),
            schema_version: PROJECT_SCHEMA_VERSION,
            id: uuid::Uuid::new_v4().to_string(),
            name: name.into(),
            created_at: now,
            modified_at: now,
            saved_by: ENGINE_VERSION.into(),
            preset: PresetRef {
                id: preset_id.into(),
                version: preset_version.into(),
                overrides: None,
            },
            media: vec![],
            analyses: Default::default(),
            timeline: vec![],
            blur_regions: vec![],
            export: ExportSettings::default(),
            extensions: Map::new(),
            unknown: Map::new(),
        }
    }

    pub fn from_json(s: &str) -> Result<Self> {
        let v: Value = serde_json::from_str(s)?;
        if v.get("format").and_then(|f| f.as_str()) != Some(PROJECT_FORMAT) {
            return Err(Error::InvalidProject("not a montage maker project".into()));
        }
        let found = v
            .get("schema_version")
            .and_then(|n| n.as_u64())
            .unwrap_or(0) as u32;
        if found > PROJECT_SCHEMA_VERSION {
            return Err(Error::UnsupportedSchema {
                found,
                supported: PROJECT_SCHEMA_VERSION,
            });
        }
        let v = migrate(v, found)?;
        Ok(serde_json::from_value(v)?)
    }

    pub fn to_json(&self) -> Result<String> {
        Ok(serde_json::to_string_pretty(self)?)
    }

    pub fn load(path: &Path) -> Result<Self> {
        let s = std::fs::read_to_string(path).map_err(|e| Error::io(path, e))?;
        Self::from_json(&s)
    }

    /// Atomically write the project (temp file + rename).
    pub fn save(&mut self, path: &Path) -> Result<()> {
        self.modified_at = now_ms();
        self.saved_by = ENGINE_VERSION.into();
        let tmp = path.with_extension(format!("{PROJECT_EXTENSION}.tmp"));
        std::fs::write(&tmp, self.to_json()?).map_err(|e| Error::io(&tmp, e))?;
        std::fs::rename(&tmp, path).map_err(|e| Error::io(path, e))
    }

    /// Add a media file. `project_path` is where the project is (or will be) saved.
    pub fn add_media(&mut self, media_path: &Path, project_path: &Path) -> Result<&MediaRef> {
        let fingerprint = Fingerprint::of_file(media_path)?;
        if let Some(i) = self.media.iter().position(|m| m.fingerprint == fingerprint) {
            return Ok(&self.media[i]);
        }
        let base = project_path.parent().unwrap_or(Path::new(""));
        // Ids must stay unique even if entries were removed or hand-edited, since
        // analyses, clips and blur regions refer to media by id.
        let id = (self.media.len() + 1..)
            .map(|n| format!("v{n}"))
            .find(|id| self.media(id).is_none())
            .expect("an unused media id");
        self.media.push(MediaRef {
            id,
            path: portable_path(media_path, base),
            original_path: media_path.to_string_lossy().into_owned(),
            fingerprint,
            info: None,
        });
        Ok(self.media.last().unwrap())
    }

    pub fn media(&self, id: &str) -> Option<&MediaRef> {
        self.media.iter().find(|m| m.id == id)
    }

    /// Resolve a media entry to a path on this device, or `None` if missing.
    pub fn resolve_media(&self, id: &str, project_path: &Path) -> Option<PathBuf> {
        let m = self.media(id)?;
        let base = project_path.parent().unwrap_or(Path::new(""));
        let p = from_portable(&m.path, base);
        if p.is_file() {
            return Some(p);
        }
        let orig = PathBuf::from(&m.original_path);
        orig.is_file().then_some(orig)
    }

    /// Find missing media by fingerprint under `search_dir` (recursively,
    /// checking only files with the right size). Returns relinked media ids.
    pub fn relink_missing(
        &mut self,
        project_path: &Path,
        search_dir: &Path,
    ) -> Result<Vec<String>> {
        let missing: Vec<usize> = (0..self.media.len())
            .filter(|&i| {
                self.resolve_media(&self.media[i].id.clone(), project_path)
                    .is_none()
            })
            .collect();
        if missing.is_empty() {
            return Ok(vec![]);
        }
        let mut files = vec![];
        walk(search_dir, 6, &mut files);
        let base = project_path.parent().unwrap_or(Path::new("")).to_path_buf();
        let mut relinked = vec![];
        for i in missing {
            let want = self.media[i].fingerprint.clone();
            for f in &files {
                if f.metadata().map(|m| m.len()).ok() != Some(want.size) {
                    continue;
                }
                if Fingerprint::of_file(f).ok().as_ref() == Some(&want) {
                    self.media[i].path = portable_path(f, &base);
                    relinked.push(self.media[i].id.clone());
                    break;
                }
            }
        }
        Ok(relinked)
    }
}

fn walk(dir: &Path, depth: u32, out: &mut Vec<PathBuf>) {
    let Ok(rd) = std::fs::read_dir(dir) else {
        return;
    };
    for e in rd.flatten() {
        let p = e.path();
        if p.is_dir() {
            if depth > 0 {
                walk(&p, depth - 1, out);
            }
        } else {
            out.push(p);
        }
    }
}

/// Relative `/`-separated path when `p` is under `base`, else absolute.
pub fn portable_path(p: &Path, base: &Path) -> String {
    let abs = |x: &Path| std::fs::canonicalize(x).unwrap_or_else(|_| x.to_path_buf());
    let (pa, ba) = (abs(p), abs(base));
    match pa.strip_prefix(&ba) {
        Ok(rel) => rel
            .components()
            .filter_map(|c| match c {
                Component::Normal(s) => Some(s.to_string_lossy().into_owned()),
                _ => None,
            })
            .collect::<Vec<_>>()
            .join("/"),
        Err(_) => strip_verbatim(&pa.to_string_lossy()),
    }
}

/// `canonicalize` on Windows returns verbatim paths (`\\?\D:\clips\a.mp4`).
/// Store the plain form instead: it is what users recognise, and the app's
/// absolute-path check and other tools understand it.
fn strip_verbatim(s: &str) -> String {
    if let Some(rest) = s.strip_prefix(r"\\?\UNC\") {
        format!(r"\\{rest}")
    } else if let Some(rest) = s.strip_prefix(r"\\?\") {
        rest.to_string()
    } else {
        s.to_string()
    }
}

pub fn from_portable(s: &str, base: &Path) -> PathBuf {
    let looks_absolute = s.starts_with('/')
        || s.starts_with('\\')
        || s.get(1..3) == Some(":\\")
        || s.get(1..3) == Some(":/");
    if looks_absolute {
        return PathBuf::from(s);
    }
    let mut p = base.to_path_buf();
    for part in s.split('/') {
        p.push(part);
    }
    p
}

/// Upgrade older schema versions in place. v1 is the first version, so this
/// is where future migrations go (`if from < 2 { ... }`).
fn migrate(v: Value, _from: u32) -> Result<Value> {
    Ok(v)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::geometry::NormRect;

    #[test]
    fn round_trip_keeps_unknown_fields() {
        let mut p = Project::new("Test", "fortnite", "2026.12.0");
        p.blur_regions.push(BlurRegion::new_static(
            "b1",
            "v1",
            0.0,
            5.0,
            NormRect::new(0.1, 0.1, 0.2, 0.1),
        ));
        let mut v: Value = serde_json::to_value(&p).unwrap();
        v["future_feature"] = serde_json::json!({"x": 1});
        v["extensions"]["color-grade"] = serde_json::json!({"lut": "teal"});
        let back = Project::from_json(&v.to_string()).unwrap();
        let again: Value = serde_json::to_value(&back).unwrap();
        assert_eq!(again["future_feature"]["x"], 1);
        assert_eq!(again["extensions"]["color-grade"]["lut"], "teal");
        assert_eq!(back.blur_regions.len(), 1);
    }

    #[test]
    fn rejects_newer_schema() {
        let mut v = serde_json::to_value(Project::new("T", "fortnite", "1")).unwrap();
        v["schema_version"] = 99.into();
        assert!(matches!(
            Project::from_json(&v.to_string()),
            Err(Error::UnsupportedSchema { .. })
        ));
    }

    #[test]
    fn relative_paths_and_relink_after_move() {
        let dir = tempfile::tempdir().unwrap();
        let proj_path = dir.path().join("my.gmmproj");
        std::fs::create_dir_all(dir.path().join("footage")).unwrap();
        let media = dir.path().join("footage").join("match 1.mp4");
        std::fs::write(&media, vec![7u8; 3 * 1024 * 1024 + 17]).unwrap();

        let mut p = Project::new("T", "fortnite", "1");
        let id = p.add_media(&media, &proj_path).unwrap().id.clone();
        assert_eq!(p.media[0].path, "footage/match 1.mp4");
        assert_eq!(
            p.resolve_media(&id, &proj_path).unwrap(),
            dir.path().join("footage").join("match 1.mp4")
        );

        // Simulate opening on another device: file lives somewhere else now.
        let other = tempfile::tempdir().unwrap();
        let moved = other.path().join("Movies").join("renamed.mp4");
        std::fs::create_dir_all(moved.parent().unwrap()).unwrap();
        std::fs::rename(&media, &moved).unwrap();
        p.media[0].original_path = "C:\\Users\\someone\\Videos\\match 1.mp4".into();
        assert!(p.resolve_media(&id, &proj_path).is_none());
        let relinked = p.relink_missing(&proj_path, other.path()).unwrap();
        assert_eq!(relinked, vec![id.clone()]);
        assert!(p.resolve_media(&id, &proj_path).is_some());
    }

    #[test]
    fn windows_paths_are_absolute() {
        assert_eq!(
            from_portable("D:/clips/a.mp4", Path::new("/x")),
            PathBuf::from("D:/clips/a.mp4")
        );
        assert_eq!(
            from_portable("a/b.mp4", Path::new("/x")),
            PathBuf::from("/x/a/b.mp4")
        );
    }

    #[test]
    fn absolute_paths_drop_windows_verbatim_prefix() {
        assert_eq!(strip_verbatim(r"\\?\D:\clips\a.mp4"), r"D:\clips\a.mp4");
        assert_eq!(
            strip_verbatim(r"\\?\UNC\nas\share\a.mp4"),
            r"\\nas\share\a.mp4"
        );
        assert_eq!(strip_verbatim("/home/me/a.mp4"), "/home/me/a.mp4");
    }

    #[test]
    fn media_ids_stay_unique_after_removal() {
        let dir = tempfile::tempdir().unwrap();
        let proj_path = dir.path().join("p.gmmproj");
        let mut p = Project::new("T", "fortnite", "1");
        for (name, byte) in [("a.mp4", 1u8), ("b.mp4", 2), ("c.mp4", 3)] {
            let f = dir.path().join(name);
            std::fs::write(&f, vec![byte; 64]).unwrap();
            if name != "c.mp4" {
                p.add_media(&f, &proj_path).unwrap();
            }
        }
        p.media.remove(0); // leaves only v2
        let id = p
            .add_media(&dir.path().join("c.mp4"), &proj_path)
            .unwrap()
            .id
            .clone();
        assert_eq!(id, "v3");
    }
}
