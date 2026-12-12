//! High-level operations shared by the CLI and the app (via FFI).

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::AtomicBool;

use crate::ai;
use crate::detect::Analyzer;
use crate::export::{self, ClipSource, ExportPlan};
use crate::hw::{EncoderChoice, HwReport};
use crate::media::{analyze_file, FfmpegBackend, FfmpegPaths, MediaBackend, Progress};
use crate::plugin::Registry;
use crate::preset::{Preset, PresetRegistry};
use crate::project::Project;
use crate::{Error, Result};

/// The project's preset with its per-project overrides applied.
pub fn effective_preset(presets: &PresetRegistry, project: &Project) -> Result<Preset> {
    let base = presets.get(&project.preset.id)?;
    match &project.preset.overrides {
        Some(o) => base.with_patch(o),
        None => Ok(base),
    }
}

/// Analyze every media file in the project (or only `only`), then rebuild the timeline.
#[allow(clippy::too_many_arguments)]
pub fn analyze_project(
    project: &mut Project,
    project_path: &Path,
    preset: &Preset,
    registry: &Registry,
    paths: &FfmpegPaths,
    hw: Option<&HwReport>,
    only: Option<&str>,
    progress: Progress<'_>,
    cancel: &AtomicBool,
) -> Result<()> {
    let backend = FfmpegBackend::new(paths.clone(), hw.and_then(|h| h.decoder.clone()));
    let ids: Vec<String> = project
        .media
        .iter()
        .map(|m| m.id.clone())
        .filter(|id| only.map(|o| o == id).unwrap_or(true))
        .collect();
    let n = ids.len().max(1) as f32;
    for (k, id) in ids.iter().enumerate() {
        let path = project
            .resolve_media(id, project_path)
            .ok_or_else(|| Error::NotFound(format!("media file for '{id}' (use relink)")))?;
        // "Stage · detail" -> "Stage (k/n) · detail" so the UI can show the
        // stage and the speed separately.
        let sub = |p: f32, msg: &str| {
            let (stage, detail) = msg.split_once(" · ").unwrap_or((msg, ""));
            let mut text = format!("{stage} ({}/{})", k + 1, ids.len());
            if !detail.is_empty() {
                text.push_str(" · ");
                text.push_str(detail);
            }
            progress((k as f32 + p) / n, &text)
        };
        let make = || Analyzer::new(preset.clone(), registry);
        let result = analyze_file(&backend, &path, &make, &sub, cancel);
        // Hardware decode can fail on odd files; retry once in software.
        let (info, mut analysis) = match result {
            Err(Error::Media(_))
                if backend
                    .decoder
                    .as_ref()
                    .and_then(|d| d.hwaccel.as_ref())
                    .is_some() =>
            {
                let sw = FfmpegBackend::new(paths.clone(), None);
                analyze_file(&sw, &path, &make, &sub, cancel)?
            }
            r => r?,
        };
        // Raw signal curves are large; keep them out of the saved project.
        analysis.signals.clear();
        if let Some(m) = project.media.iter_mut().find(|m| &m.id == id) {
            m.info = Some(info);
        }
        project.analyses.insert(id.clone(), analysis);
    }
    ai::rebuild(project, preset);
    Ok(())
}

/// Pick the encoder for a project's export settings.
pub fn pick_encoder(project: &Project, hw: &HwReport) -> Result<EncoderChoice> {
    if let Some(name) = &project.export.encoder_override {
        return hw
            .working_encoders
            .iter()
            .find(|e| &e.ffmpeg_name == name)
            .cloned()
            .ok_or_else(|| Error::NotFound(format!("working encoder '{name}'")));
    }
    hw.best_encoder(project.export.codec)
        .cloned()
        .ok_or_else(|| Error::Media("no working video encoder found (is FFmpeg installed?)".into()))
}

pub fn plan_project_export(
    project: &Project,
    project_path: &Path,
    hw: &HwReport,
    paths: &FfmpegPaths,
    output: &Path,
) -> Result<ExportPlan> {
    let backend = FfmpegBackend::new(paths.clone(), None);
    let mut resolved: BTreeMap<String, (PathBuf, crate::media::MediaInfo)> = BTreeMap::new();
    for clip in &project.timeline {
        if resolved.contains_key(&clip.media_id) {
            continue;
        }
        let path = project
            .resolve_media(&clip.media_id, project_path)
            .ok_or_else(|| Error::NotFound(format!("media file for '{}'", clip.media_id)))?;
        let info = match project.media(&clip.media_id).and_then(|m| m.info.clone()) {
            Some(i) => i,
            None => backend.probe(&path)?,
        };
        resolved.insert(clip.media_id.clone(), (path, info));
    }
    let sources: BTreeMap<String, ClipSource> = resolved
        .iter()
        .map(|(k, (p, i))| (k.clone(), ClipSource { path: p, info: i }))
        .collect();
    let encoder = pick_encoder(project, hw)?;
    export::plan(
        &project.timeline,
        &sources,
        &project.blur_regions,
        &project.export,
        &encoder,
        hw.decoder.as_ref(),
        output,
    )
}

/// Plan and render. If a hardware decode/encode fails, retries on the CPU.
pub fn export_project(
    project: &Project,
    project_path: &Path,
    hw: &HwReport,
    paths: &FfmpegPaths,
    output: &Path,
    progress: Progress<'_>,
    cancel: &AtomicBool,
) -> Result<(PathBuf, ExportPlan)> {
    let plan = plan_project_export(project, project_path, hw, paths, output)?;
    let first = export::run(&paths.ffmpeg, &plan, output, progress, cancel);
    // GPU-resident filtering failed: keep NVDEC + NVENC, filter on the CPU.
    let (plan, result) = match first {
        Err(Error::Media(_)) if plan.gpu_frames => {
            progress(0.0, "GPU filters failed, retrying with CPU filters");
            let mut hw2 = hw.clone();
            if let Some(d) = hw2.decoder.as_mut() {
                d.gpu_export = false;
            }
            let plan = plan_project_export(project, project_path, &hw2, paths, output)?;
            let r = export::run(&paths.ffmpeg, &plan, output, progress, cancel);
            (plan, r)
        }
        r => (plan, r),
    };
    match result {
        Ok(p) => Ok((p, plan)),
        Err(Error::Media(msg)) => {
            let mut sw = hw.clone();
            sw.decoder = None;
            sw.working_encoders.retain(|e| !e.hardware);
            if sw.working_encoders.len() == hw.working_encoders.len() && hw.decoder.is_none() {
                return Err(Error::Media(msg));
            }
            progress(0.0, "Hardware path failed, retrying on CPU");
            let mut p2 = project.clone();
            p2.export.encoder_override = None;
            let plan = plan_project_export(&p2, project_path, &sw, paths, output)?;
            let out = export::run(&paths.ffmpeg, &plan, output, progress, cancel)?;
            Ok((out, plan))
        }
        Err(e) => Err(e),
    }
}
