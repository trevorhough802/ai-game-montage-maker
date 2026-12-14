//! C ABI for the Flutter app.
//!
//! One entry point keeps the boundary small and stable:
//!
//! ```c
//! char* gmm_call(const char* request_json);   // {"method": "...", "params": {...}}
//! void  gmm_free_string(char* s);
//! ```
//!
//! The reply is `{"ok": true, "result": ...}` or `{"ok": false, "error": "..."}`.
//! Long operations (analysis, export) start a background job and return its id;
//! the UI polls `job_status`. All calls are thread-safe.

use std::collections::BTreeMap;
use std::ffi::{c_char, CStr, CString};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use montage_core::ai::{self, EditCommand};
use montage_core::engine;
use montage_core::hw::{self, HwReport};
use montage_core::media::FfmpegPaths;
use montage_core::plugin::Registry;
use montage_core::preset::{Preset, PresetIndex, PresetRegistry};
use montage_core::project::Project;
use once_cell::sync::Lazy;
use serde::Deserialize;
use serde_json::{json, Value};

#[derive(Default)]
struct JobState {
    progress: f32,
    message: String,
    done: bool,
    result: Option<Value>,
    error: Option<String>,
}

struct Job {
    state: Mutex<JobState>,
    cancel: AtomicBool,
    started: std::time::Instant,
}

struct State {
    presets: PresetRegistry,
    paths: FfmpegPaths,
    hw: Option<HwReport>,
    registry: Registry,
}

static STATE: Lazy<Mutex<State>> = Lazy::new(|| {
    Mutex::new(State {
        presets: PresetRegistry::builtin_only(),
        paths: FfmpegPaths::default(),
        hw: None,
        registry: Registry::new(),
    })
});
static JOBS: Lazy<Mutex<BTreeMap<u64, Arc<Job>>>> = Lazy::new(Default::default);
static NEXT_JOB: AtomicU64 = AtomicU64::new(1);

type R = Result<Value, String>;

/// Lock a mutex even if an earlier call panicked while holding it. Panics are
/// already turned into error replies, so a poisoned lock must not make every
/// later engine call fail until the app restarts.
fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

fn err<E: std::fmt::Display>(e: E) -> String {
    e.to_string()
}

fn param<T: for<'de> Deserialize<'de>>(params: &Value, key: &str) -> Result<T, String> {
    serde_json::from_value(params.get(key).cloned().unwrap_or(Value::Null))
        .map_err(|e| format!("parameter '{key}': {e}"))
}

fn opt_param<T: for<'de> Deserialize<'de>>(params: &Value, key: &str) -> Result<Option<T>, String> {
    match params.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(_) => param(params, key).map(Some),
    }
}

fn hw_report(state: &mut State) -> HwReport {
    if state.hw.is_none() {
        state.hw = Some(hw::probe_ffmpeg(&state.paths.ffmpeg.to_string_lossy()));
    }
    state.hw.clone().unwrap()
}

fn start_job<F>(work: F) -> u64
where
    F: FnOnce(&Job) -> R + Send + 'static,
{
    let id = NEXT_JOB.fetch_add(1, Ordering::Relaxed);
    let job = Arc::new(Job {
        state: Mutex::new(JobState::default()),
        cancel: AtomicBool::new(false),
        started: std::time::Instant::now(),
    });
    lock(&JOBS).insert(id, job.clone());
    std::thread::Builder::new()
        .name(format!("gmm-job-{id}"))
        .spawn(move || {
            let out = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| work(&job)))
                .unwrap_or_else(|_| Err("internal error (panic)".into()));
            let mut s = lock(&job.state);
            s.done = true;
            match out {
                Ok(v) => {
                    s.progress = 1.0;
                    s.result = Some(v);
                }
                Err(e) => s.error = Some(e),
            }
        })
        .expect("spawn job thread");
    id
}

fn report_progress(job: &Job) -> impl Fn(f32, &str) + Sync + '_ {
    move |p, m| {
        let mut s = lock(&job.state);
        s.progress = p;
        s.message = m.to_string();
    }
}

fn dispatch(method: &str, p: &Value) -> R {
    match method {
        "engine_info" => Ok(json!({
            "engine_version": montage_core::ENGINE_VERSION,
            "engine_abi": montage_core::ENGINE_ABI,
            "os": hw::current_os(),
            "cpu_threads": hw::cpu_threads(),
            "project_extension": montage_core::project::PROJECT_EXTENSION,
        })),
        "init" => {
            let mut st = lock(&STATE);
            if let Some(dir) = opt_param::<PathBuf>(p, "presets_dir")? {
                st.presets = PresetRegistry::open(dir).map_err(err)?;
            }
            if let Some(f) = opt_param::<PathBuf>(p, "ffmpeg")? {
                st.paths.ffmpeg = f;
                st.hw = None;
            }
            if let Some(f) = opt_param::<PathBuf>(p, "ffprobe")? {
                st.paths.ffprobe = f;
            }
            Ok(json!(true))
        }
        "hw_probe" => {
            let mut st = lock(&STATE);
            if opt_param::<bool>(p, "refresh")?.unwrap_or(false) {
                st.hw = None;
            }
            Ok(serde_json::to_value(hw_report(&mut st)).map_err(err)?)
        }

        // ---- presets ----
        "presets_list" => Ok(serde_json::to_value(lock(&STATE).presets.list()).map_err(err)?),
        "preset_get" => {
            let id: String = param(p, "id")?;
            let st = lock(&STATE);
            let preset = if opt_param::<bool>(p, "base")?.unwrap_or(false) {
                st.presets.get_base(&id)
            } else {
                st.presets.get(&id)
            };
            serde_json::to_value(preset.map_err(err)?).map_err(err)
        }
        "preset_save" => {
            let preset: Preset = param(p, "preset")?;
            STATE
                .lock()
                .unwrap()
                .presets
                .save_user_edit(&preset)
                .map_err(err)?;
            Ok(json!(true))
        }
        "preset_reset" => {
            let id: String = param(p, "id")?;
            STATE
                .lock()
                .unwrap()
                .presets
                .reset_user_edits(&id)
                .map_err(err)?;
            Ok(json!(true))
        }
        "preset_validate" => {
            let preset: Preset = param(p, "preset")?;
            preset.validate().map_err(err)?;
            Ok(json!(true))
        }
        "presets_updates" => {
            let index: PresetIndex = param(p, "index")?;
            serde_json::to_value(lock(&STATE).presets.updates_available(&index)).map_err(err)
        }
        "preset_install" => {
            let text: String = param(p, "json")?;
            serde_json::to_value(
                STATE
                    .lock()
                    .unwrap()
                    .presets
                    .install_update(&text)
                    .map_err(err)?,
            )
            .map_err(err)
        }

        // ---- projects ----
        "project_new" => {
            let name: String = param(p, "name")?;
            let preset_id: String = opt_param(p, "preset_id")?.unwrap_or_else(|| "fortnite".into());
            let preset = lock(&STATE).presets.get(&preset_id).map_err(err)?;
            serde_json::to_value(Project::new(name, &preset.id, &preset.version)).map_err(err)
        }
        "project_load" => {
            let path: PathBuf = param(p, "path")?;
            serde_json::to_value(Project::load(&path).map_err(err)?).map_err(err)
        }
        "project_save" => {
            let path: PathBuf = param(p, "path")?;
            let mut project: Project = param(p, "project")?;
            project.save(&path).map_err(err)?;
            serde_json::to_value(project).map_err(err)
        }
        "project_add_media" => {
            let mut project: Project = param(p, "project")?;
            let project_path: PathBuf = param(p, "project_path")?;
            let media: Vec<PathBuf> = param(p, "media_paths")?;
            for m in &media {
                project.add_media(m, &project_path).map_err(err)?;
            }
            serde_json::to_value(project).map_err(err)
        }
        "project_missing_media" => {
            let project: Project = param(p, "project")?;
            let project_path: PathBuf = param(p, "project_path")?;
            let missing: Vec<&str> = project
                .media
                .iter()
                .filter(|m| project.resolve_media(&m.id, &project_path).is_none())
                .map(|m| m.id.as_str())
                .collect();
            Ok(json!(missing))
        }
        "project_relink" => {
            let mut project: Project = param(p, "project")?;
            let project_path: PathBuf = param(p, "project_path")?;
            let dir: PathBuf = param(p, "search_dir")?;
            let ids = project.relink_missing(&project_path, &dir).map_err(err)?;
            Ok(json!({"project": project, "relinked": ids}))
        }
        "effective_preset" => {
            let project: Project = param(p, "project")?;
            let st = lock(&STATE);
            serde_json::to_value(engine::effective_preset(&st.presets, &project).map_err(err)?)
                .map_err(err)
        }

        // ---- editing ----
        "edit_apply" => {
            let mut project: Project = param(p, "project")?;
            let commands: Vec<EditCommand> = param(p, "commands")?;
            let mut preset =
                engine::effective_preset(&lock(&STATE).presets, &project).map_err(err)?;
            let report = ai::apply(&mut project, &mut preset, &commands).map_err(err)?;
            Ok(json!({"project": project, "report": report}))
        }
        "ai_prompt" => {
            let project: Project = param(p, "project")?;
            let preset = engine::effective_preset(&lock(&STATE).presets, &project).map_err(err)?;
            Ok(
                json!({"system": ai::system_prompt(&preset), "context": ai::project_context(&project)}),
            )
        }
        "ai_parse" => {
            let text: String = param(p, "text")?;
            serde_json::to_value(ai::parse_response(&text).map_err(err)?).map_err(err)
        }

        // ---- jobs ----
        "job_analyze" => {
            let project: Project = param(p, "project")?;
            let project_path: PathBuf = param(p, "project_path")?;
            let only: Option<String> = opt_param(p, "media_id")?;
            let (preset, registry, paths, hw) = {
                let mut st = lock(&STATE);
                let preset = engine::effective_preset(&st.presets, &project).map_err(err)?;
                let hw = hw_report(&mut st);
                (preset, st.registry.clone(), st.paths.clone(), hw)
            };
            let id = start_job(move |job| {
                let mut project = project;
                engine::analyze_project(
                    &mut project,
                    &project_path,
                    &preset,
                    &registry,
                    &paths,
                    Some(&hw),
                    only.as_deref(),
                    &report_progress(job),
                    &job.cancel,
                )
                .map_err(err)?;
                serde_json::to_value(project).map_err(err)
            });
            Ok(json!({"job": id}))
        }
        "job_export" => {
            let project: Project = param(p, "project")?;
            let project_path: PathBuf = param(p, "project_path")?;
            let output: PathBuf = param(p, "output")?;
            let (paths, hw) = {
                let mut st = lock(&STATE);
                let hw = hw_report(&mut st);
                (st.paths.clone(), hw)
            };
            let id = start_job(move |job| {
                let (out, plan) = engine::export_project(
                    &project,
                    &project_path,
                    &hw,
                    &paths,
                    &output,
                    &report_progress(job),
                    &job.cancel,
                )
                .map_err(err)?;
                Ok(json!({"output": out, "encoder": plan.encoder, "duration_s": plan.duration_s}))
            });
            Ok(json!({"job": id}))
        }
        "job_status" => {
            let id: u64 = param(p, "job")?;
            let job = JOBS
                .lock()
                .unwrap()
                .get(&id)
                .cloned()
                .ok_or("unknown job")?;
            let s = lock(&job.state);
            let elapsed = job.started.elapsed().as_secs_f64();
            // Simple linear estimate; only shown once there is enough signal.
            let eta = (s.progress > 0.02 && !s.done)
                .then(|| elapsed * (1.0 - s.progress as f64) / s.progress as f64);
            let (stage, detail) = match s.message.split_once(" · ") {
                Some((a, b)) => (a.to_string(), b.to_string()),
                None => (s.message.clone(), String::new()),
            };
            let v = json!({
                "progress": s.progress, "message": s.message, "stage": stage, "detail": detail,
                "elapsed_s": elapsed, "eta_s": eta,
                "done": s.done, "result": s.result, "error": s.error,
            });
            if s.done {
                drop(s);
                lock(&JOBS).remove(&id);
            }
            Ok(v)
        }
        "job_cancel" => {
            let id: u64 = param(p, "job")?;
            if let Some(job) = lock(&JOBS).get(&id) {
                job.cancel.store(true, Ordering::Relaxed);
            }
            Ok(json!(true))
        }
        other => Err(format!("unknown method '{other}'")),
    }
}

/// Handle one JSON request. Safe Rust entry point (also used by tests).
pub fn call_json(request: &str) -> String {
    let reply = match serde_json::from_str::<Value>(request) {
        Ok(req) => {
            let method = req.get("method").and_then(Value::as_str).unwrap_or("");
            let params = req.get("params").cloned().unwrap_or(Value::Null);
            match std::panic::catch_unwind(|| dispatch(method, &params)) {
                Ok(Ok(v)) => json!({"ok": true, "result": v}),
                Ok(Err(e)) => json!({"ok": false, "error": e}),
                Err(_) => json!({"ok": false, "error": "internal error (panic)"}),
            }
        }
        Err(e) => json!({"ok": false, "error": format!("bad request: {e}")}),
    };
    reply.to_string()
}

/// # Safety
/// `request` must be a valid NUL-terminated UTF-8 string. The returned
/// pointer must be released with [`gmm_free_string`].
#[no_mangle]
pub unsafe extern "C" fn gmm_call(request: *const c_char) -> *mut c_char {
    let text = if request.is_null() {
        ""
    } else {
        CStr::from_ptr(request).to_str().unwrap_or("")
    };
    let reply = call_json(text);
    CString::new(reply)
        .unwrap_or_else(|_| CString::new("{\"ok\":false,\"error\":\"nul in reply\"}").unwrap())
        .into_raw()
}

/// # Safety
/// `s` must come from [`gmm_call`] and be freed only once.
#[no_mangle]
pub unsafe extern "C" fn gmm_free_string(s: *mut c_char) {
    if !s.is_null() {
        drop(CString::from_raw(s));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn call(method: &str, params: Value) -> Value {
        let v: Value = serde_json::from_str(&call_json(
            &json!({"method": method, "params": params}).to_string(),
        ))
        .unwrap();
        assert_eq!(v["ok"], true, "{method}: {v}");
        v["result"].clone()
    }

    #[test]
    fn engine_survives_panic_while_state_is_locked() {
        let _ = std::thread::spawn(|| {
            let _guard = lock(&STATE);
            panic!("simulated bug while holding engine state");
        })
        .join();
        assert!(STATE.is_poisoned());
        let list = call("presets_list", json!({}));
        assert_eq!(list[0]["id"], "fortnite");
    }

    #[test]
    fn presets_and_projects_over_json() {
        let list = call("presets_list", json!({}));
        assert_eq!(list[0]["id"], "fortnite");
        let project = call("project_new", json!({"name": "Test"}));
        assert_eq!(project["preset"]["id"], "fortnite");
        let out = call(
            "edit_apply",
            json!({"project": project, "commands": [{"op": "set_target_duration", "seconds": 45}]}),
        );
        assert_eq!(
            out["project"]["preset"]["overrides"]["montage"]["target_duration_s"],
            45.0
        );
        let eff = call("effective_preset", json!({"project": out["project"]}));
        assert_eq!(eff["montage"]["target_duration_s"], 45.0);
        let prompt = call("ai_prompt", json!({"project": out["project"]}));
        assert!(prompt["system"].as_str().unwrap().contains("Fortnite"));
    }

    #[test]
    fn errors_are_reported_not_panics() {
        let v: Value = serde_json::from_str(&call_json(r#"{"method":"nope"}"#)).unwrap();
        assert_eq!(v["ok"], false);
        let v: Value = serde_json::from_str(&call_json("not json")).unwrap();
        assert_eq!(v["ok"], false);
    }
}
