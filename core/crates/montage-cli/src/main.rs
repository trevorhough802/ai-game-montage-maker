//! `gmm`: command line front-end for the montage engine.
//!
//! Useful for batch jobs, scripting, and testing presets on real footage
//! without the UI:
//!
//! ```text
//! gmm hw
//! gmm analyze match.mp4 --project match.gmmproj
//! gmm edit match.gmmproj '[{"op":"add_suggested_blur","suggestion":"killfeed"}]'
//! gmm export match.gmmproj -o montage.mp4
//! ```

use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::AtomicBool;

use anyhow::{bail, Context, Result};
use clap::{Parser, Subcommand};
use montage_core::ai::{self, EditCommand};
use montage_core::engine;
use montage_core::hw;
use montage_core::media::FfmpegPaths;
use montage_core::plugin::Registry;
use montage_core::preset::PresetRegistry;
use montage_core::project::Project;

#[derive(Parser)]
#[command(name = "gmm", version, about = "AI game montage maker (command line)")]
struct Cli {
    /// FFmpeg executable.
    #[arg(long, global = true, default_value = "ffmpeg")]
    ffmpeg: PathBuf,
    /// FFprobe executable.
    #[arg(long, global = true, default_value = "ffprobe")]
    ffprobe: PathBuf,
    /// Preset storage folder (user edits and downloaded updates).
    #[arg(long, global = true)]
    presets_dir: Option<PathBuf>,
    /// Disable hardware acceleration.
    #[arg(long, global = true)]
    cpu_only: bool,
    #[command(subcommand)]
    cmd: Cmd,
}

#[derive(Subcommand)]
enum Cmd {
    /// Show hardware acceleration available on this machine.
    Hw,
    /// List presets, or print one as JSON.
    Presets { id: Option<String> },
    /// Detect highlights in one or more videos and build a montage timeline.
    Analyze {
        videos: Vec<PathBuf>,
        #[arg(long, default_value = "fortnite")]
        preset: String,
        /// Project file to create or update (default: next to the first video).
        #[arg(long)]
        project: Option<PathBuf>,
    },
    /// Apply edit commands (JSON array or @file.json) to a project.
    Edit { project: PathBuf, commands: String },
    /// Print the FFmpeg command that would render the project.
    Plan {
        project: PathBuf,
        #[arg(short, long, default_value = "montage.mp4")]
        output: PathBuf,
    },
    /// Render the montage.
    Export {
        project: PathBuf,
        #[arg(short, long, default_value = "montage.mp4")]
        output: PathBuf,
    },
    /// Find moved media by fingerprint.
    Relink {
        project: PathBuf,
        search_dir: PathBuf,
    },
}

fn progress(p: f32, msg: &str) {
    eprint!("\r{:>5.1}%  {msg:<40}", p * 100.0);
    let _ = std::io::stderr().flush();
}

fn main() -> Result<()> {
    let cli = Cli::parse();
    let paths = FfmpegPaths {
        ffmpeg: cli.ffmpeg.clone(),
        ffprobe: cli.ffprobe.clone(),
    };
    let presets = match &cli.presets_dir {
        Some(d) => PresetRegistry::open(d)?,
        None => PresetRegistry::builtin_only(),
    };
    let hw_report = || {
        let mut r = hw::probe_ffmpeg(&cli.ffmpeg.to_string_lossy());
        if cli.cpu_only {
            r.decoder = None;
            r.working_encoders.retain(|e| !e.hardware);
        }
        r
    };
    let cancel = AtomicBool::new(false);

    match cli.cmd {
        Cmd::Hw => println!("{}", serde_json::to_string_pretty(&hw_report())?),
        Cmd::Presets { id: None } => {
            for p in presets.list() {
                println!(
                    "{:<16} {:<20} {:<12} {:?}{}",
                    p.id,
                    p.name,
                    p.version,
                    p.source,
                    if p.has_user_edits { " (edited)" } else { "" }
                );
            }
        }
        Cmd::Presets { id: Some(id) } => println!("{}", presets.get(&id)?.to_json_pretty()?),
        Cmd::Analyze {
            videos,
            preset,
            project,
        } => {
            if videos.is_empty() {
                bail!("give at least one video");
            }
            let project_path = project.unwrap_or_else(|| videos[0].with_extension("gmmproj"));
            let mut proj = if project_path.exists() {
                Project::load(&project_path)?
            } else {
                let p = presets.get(&preset)?;
                let name = project_path
                    .file_stem()
                    .map(|s| s.to_string_lossy().into_owned())
                    .unwrap_or_default();
                Project::new(name, &p.id, &p.version)
            };
            for v in &videos {
                proj.add_media(v, &project_path)
                    .with_context(|| format!("adding {}", v.display()))?;
            }
            let effective = engine::effective_preset(&presets, &proj)?;
            let hw = hw_report();
            engine::analyze_project(
                &mut proj,
                &project_path,
                &effective,
                &Registry::new(),
                &paths,
                Some(&hw),
                None,
                &progress,
                &cancel,
            )?;
            eprintln!();
            proj.save(&project_path)?;
            for (mid, a) in &proj.analyses {
                println!(
                    "{mid}: {} events, {} moments",
                    a.events.len(),
                    a.moments.len()
                );
                for m in &a.moments {
                    println!(
                        "  {:>8.2}s  {:<20} score {:>5.1}",
                        m.start_s, m.title, m.score
                    );
                }
            }
            let total: f64 = proj.timeline.iter().map(|c| c.duration()).sum();
            println!(
                "Timeline: {} clips, {:.1}s. Saved {}",
                proj.timeline.len(),
                total,
                project_path.display()
            );
        }
        Cmd::Edit { project, commands } => {
            let text = match commands.strip_prefix('@') {
                Some(f) => std::fs::read_to_string(f)?,
                None => commands,
            };
            let cmds: Vec<EditCommand> = serde_json::from_str(&text)
                .context("commands must be a JSON array of edit commands")?;
            let mut proj = Project::load(&project)?;
            let mut preset = engine::effective_preset(&presets, &proj)?;
            let report = ai::apply(&mut proj, &mut preset, &cmds)?;
            proj.save(&project)?;
            for m in report.messages {
                println!("{m}");
            }
        }
        Cmd::Plan { project, output } => {
            let proj = Project::load(&project)?;
            let plan = engine::plan_project_export(&proj, &project, &hw_report(), &paths, &output)?;
            println!(
                "{} {}",
                paths.ffmpeg.display(),
                plan.args
                    .iter()
                    .map(|a| shell_quote(a))
                    .collect::<Vec<_>>()
                    .join(" ")
            );
        }
        Cmd::Export { project, output } => {
            let proj = Project::load(&project)?;
            let (out, plan) = engine::export_project(
                &proj,
                &project,
                &hw_report(),
                &paths,
                &output,
                &progress,
                &cancel,
            )?;
            eprintln!();
            println!(
                "Rendered {:.1}s with {} at {}x{} to {}",
                plan.duration_s,
                plan.encoder,
                plan.width,
                plan.height,
                out.display()
            );
        }
        Cmd::Relink {
            project,
            search_dir,
        } => {
            let mut proj = Project::load(&project)?;
            let ids = proj.relink_missing(&project, Path::new(&search_dir))?;
            proj.save(&project)?;
            println!("Relinked: {ids:?}");
        }
    }
    Ok(())
}

fn shell_quote(s: &str) -> String {
    if s.chars()
        .all(|c| c.is_ascii_alphanumeric() || "-_./:=+".contains(c))
    {
        s.to_string()
    } else {
        format!("'{}'", s.replace('\'', "'\\''"))
    }
}
