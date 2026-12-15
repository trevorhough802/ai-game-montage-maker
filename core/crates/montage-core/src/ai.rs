//! Natural-language editing.
//!
//! The app sends the user's prompt plus a compact summary of the project to
//! the AI provider the user signed in with (see the Flutter `AiService`). The
//! model answers with JSON: a list of [`EditCommand`]s and a short reply.
//! Commands are validated and applied here, so every provider goes through the
//! same safe, undoable edit path and a model can never touch files directly.

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

use crate::blur::{BlurRegion, BlurStyle};
use crate::geometry::NormRect;
use crate::hw::Codec;
use crate::montage::{build_timeline, MediaMoments};
use crate::preset::{ClipOrder, Preset};
use crate::project::Project;
use crate::{Error, Result};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
pub enum EditCommand {
    /// Re-cut the montage from detected moments with the current settings.
    RebuildMontage,
    SetTargetDuration {
        seconds: f32,
    },
    SetMinScore {
        score: f32,
    },
    SetOrder {
        order: ClipOrder,
    },
    /// Keep only clips whose title contains the text or whose score is high enough.
    KeepClips {
        #[serde(default)]
        title_contains: Option<String>,
        #[serde(default)]
        min_score: Option<f32>,
    },
    RemoveClip {
        clip_id: String,
    },
    MoveClip {
        clip_id: String,
        to_index: usize,
    },
    TrimClip {
        clip_id: String,
        #[serde(default)]
        in_s: Option<f64>,
        #[serde(default)]
        out_s: Option<f64>,
    },
    SetClipSpeed {
        clip_id: String,
        speed: f32,
    },
    /// Blur a rectangle. Omitted media/times mean "all media, whole duration".
    AddBlur {
        #[serde(default)]
        label: String,
        rect: NormRect,
        #[serde(default)]
        media_id: Option<String>,
        #[serde(default)]
        start_s: Option<f64>,
        #[serde(default)]
        end_s: Option<f64>,
        #[serde(default)]
        style: Option<BlurStyle>,
        #[serde(default)]
        strength: Option<u32>,
    },
    /// Blur one of the preset's suggested regions (e.g. `killfeed`).
    AddSuggestedBlur {
        suggestion: String,
        #[serde(default)]
        style: Option<BlurStyle>,
    },
    RemoveBlur {
        blur_id: String,
    },
    SetExport {
        #[serde(default)]
        quality: Option<u8>,
        #[serde(default)]
        codec: Option<Codec>,
        #[serde(default)]
        width: Option<u32>,
        #[serde(default)]
        height: Option<u32>,
        #[serde(default)]
        fps: Option<f64>,
    },
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct AiResponse {
    #[serde(default)]
    pub reply: String,
    #[serde(default)]
    pub commands: Vec<EditCommand>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct ApplyReport {
    pub applied: usize,
    pub messages: Vec<String>,
}

/// Instructions for the model: what it can do and the exact JSON to return.
pub fn system_prompt(preset: &Preset) -> String {
    let suggestions: Vec<String> = preset
        .blur_suggestions
        .iter()
        .map(|(id, s)| format!("{id} ({})", s.label))
        .collect();
    format!(
        r#"You are the editing assistant inside a gameplay montage editor. The user edits a {game} montage.
Reply with ONLY a JSON object, no prose around it:
{{"reply": "<one or two friendly sentences saying what you changed>", "commands": [ ... ]}}

Each command is an object with an "op" field. Available ops:
- {{"op":"rebuild_montage"}}  re-cut the montage from detected moments
- {{"op":"set_target_duration","seconds":60}}  0 means no limit
- {{"op":"set_min_score","score":20}}  higher = only bigger plays (elimination=10, double +15, triple +30, squad wipe +50)
- {{"op":"set_order","order":"chronological"|"score_descending"|"score_ascending"}}
- {{"op":"keep_clips","title_contains":"Triple","min_score":30}}
- {{"op":"remove_clip","clip_id":"c3"}}
- {{"op":"move_clip","clip_id":"c3","to_index":0}}
- {{"op":"trim_clip","clip_id":"c2","in_s":12.5,"out_s":20}}  source seconds
- {{"op":"set_clip_speed","clip_id":"c1","speed":0.5}}  0.5 = slow motion
- {{"op":"add_blur","label":"name","rect":{{"x":0.1,"y":0.1,"w":0.2,"h":0.05}},"media_id":"v1","start_s":0,"end_s":30,"style":"gaussian"|"pixelate"|"redact","strength":40}}
  rect is normalized 0..1, origin top-left. Omit media_id/start_s/end_s for everywhere.
- {{"op":"add_suggested_blur","suggestion":"killfeed","style":"gaussian"}}  known regions: {sugg}
- {{"op":"remove_blur","blur_id":"b1"}}
- {{"op":"set_export","quality":90,"codec":"h264"|"hevc"|"av1","width":1920,"height":1080,"fps":60}}
Clip ids always mean the clips as listed in the context; they do not shift after remove_clip, move_clip or keep_clips in the same reply.
Commands after rebuild_montage see the new clip ids (c1, c2, ... in order).
If the request cannot be done with these ops, return no commands and explain briefly in "reply"."#,
        game = preset.name,
        sugg = if suggestions.is_empty() {
            "none".into()
        } else {
            suggestions.join(", ")
        }
    )
}

/// Compact description of the project state, sent with each prompt.
pub fn project_context(project: &Project) -> Value {
    json!({
        "media": project.media.iter().map(|m| json!({
            "id": m.id,
            "duration_s": m.info.as_ref().map(|i| i.duration_s),
        })).collect::<Vec<_>>(),
        "moments": project.analyses.iter().flat_map(|(mid, a)| a.moments.iter().map(move |m| json!({
            "media_id": mid, "id": m.id, "start_s": m.start_s, "end_s": m.end_s, "title": m.title, "score": m.score,
        }))).collect::<Vec<_>>(),
        "timeline": project.timeline.iter().map(|c| json!({
            "id": c.id, "media_id": c.media_id, "in_s": c.in_s, "out_s": c.out_s, "speed": c.speed, "title": c.title, "score": c.score,
        })).collect::<Vec<_>>(),
        "blur_regions": project.blur_regions.iter().map(|b| json!({
            "id": b.id, "label": b.label, "media_id": b.media_id, "start_s": b.start_s, "end_s": b.end_s,
        })).collect::<Vec<_>>(),
        "export": project.export,
    })
}

/// Pull the JSON object out of a model reply (tolerates code fences / chatter,
/// including stray braces before or after the object).
pub fn parse_response(text: &str) -> Result<AiResponse> {
    let mut first_err = None;
    for (start, _) in text.match_indices('{') {
        // Parse one value from here and ignore whatever trails it.
        let mut values = serde_json::Deserializer::from_str(&text[start..]).into_iter::<Value>();
        match values.next() {
            // Skip stray objects (e.g. a rect quoted in the chatter).
            Some(Ok(v @ Value::Object(_)))
                if v.get("commands").is_some() || v.get("reply").is_some() =>
            {
                match serde_json::from_value::<AiResponse>(v) {
                    Ok(r) => return Ok(r),
                    Err(e) => {
                        first_err.get_or_insert(e);
                    }
                }
            }
            Some(Err(e)) => {
                first_err.get_or_insert(e);
            }
            _ => {}
        }
    }
    Err(match first_err {
        Some(e) => e.into(),
        None => Error::Other("AI reply contained no JSON".into()),
    })
}

/// Length of a media file in source seconds, if known.
fn media_duration(p: &Project, media_id: &str) -> Option<f64> {
    p.media(media_id)
        .and_then(|m| m.info.as_ref())
        .map(|i| i.duration_s)
        .or_else(|| p.analyses.get(media_id).map(|a| a.duration_s))
        .filter(|d| d.is_finite() && *d > 0.0)
}

fn clip_index(p: &Project, id: &str) -> Result<usize> {
    p.timeline
        .iter()
        .position(|c| c.id == id)
        .ok_or_else(|| Error::NotFound(format!("clip '{id}'")))
}

fn renumber(p: &mut Project) {
    for (i, c) in p.timeline.iter_mut().enumerate() {
        c.id = format!("c{}", i + 1);
    }
}

fn next_blur_id(p: &Project) -> String {
    let mut n = p.blur_regions.len() + 1;
    while p.blur_regions.iter().any(|b| b.id == format!("b{n}")) {
        n += 1;
    }
    format!("b{n}")
}

/// Rebuild the timeline from the project's analyses with `preset` settings.
pub fn rebuild(project: &mut Project, preset: &Preset) {
    let inputs: Vec<MediaMoments> = project
        .media
        .iter()
        .filter_map(|m| {
            let a = project.analyses.get(&m.id)?;
            Some(MediaMoments {
                media_id: &m.id,
                duration_s: a.duration_s,
                moments: &a.moments,
            })
        })
        .collect();
    project.timeline = build_timeline(&inputs, &preset.clip, &preset.montage);
}

/// Apply commands in order. `preset` is the effective preset (with project
/// overrides); montage-setting commands update `project.preset.overrides`.
pub fn apply(
    project: &mut Project,
    preset: &mut Preset,
    commands: &[EditCommand],
) -> Result<ApplyReport> {
    let mut report = ApplyReport::default();
    // Clip ids stay as the model saw them for the whole batch, so "remove c2
    // and c3" removes both listed clips rather than c2 and the old c4.
    // They are renumbered once at the end.
    let result = commands.iter().try_for_each(|cmd| {
        let msg = apply_one(project, preset, cmd)?;
        report.applied += 1;
        report.messages.push(msg);
        Ok::<_, Error>(())
    });
    renumber(project);
    result.map(|()| report)
}

fn set_override(project: &mut Project, path: &[&str], v: Value) {
    let mut root = project.preset.overrides.take().unwrap_or_else(|| json!({}));
    let mut cur = &mut root;
    for key in &path[..path.len() - 1] {
        if !cur.get(*key).map(Value::is_object).unwrap_or(false) {
            cur[*key] = json!({});
        }
        cur = cur.get_mut(*key).unwrap();
    }
    cur[path[path.len() - 1]] = v;
    project.preset.overrides = Some(root);
}

fn apply_one(p: &mut Project, preset: &mut Preset, cmd: &EditCommand) -> Result<String> {
    use EditCommand::*;
    Ok(match cmd {
        RebuildMontage => {
            rebuild(p, preset);
            format!("Rebuilt montage: {} clips", p.timeline.len())
        }
        SetTargetDuration { seconds } => {
            preset.montage.target_duration_s = seconds.max(0.0);
            set_override(
                p,
                &["montage", "target_duration_s"],
                json!(preset.montage.target_duration_s),
            );
            format!("Target length set to {seconds}s")
        }
        SetMinScore { score } => {
            preset.montage.min_score = *score;
            set_override(p, &["montage", "min_score"], json!(score));
            format!("Minimum score set to {score}")
        }
        SetOrder { order } => {
            preset.montage.order = *order;
            set_override(p, &["montage", "order"], serde_json::to_value(order)?);
            format!("Order set to {order:?}")
        }
        KeepClips {
            title_contains,
            min_score,
        } => {
            let before = p.timeline.len();
            let needle = title_contains.as_ref().map(|s| s.to_lowercase());
            p.timeline.retain(|c| {
                c.locked
                    || (needle
                        .as_ref()
                        .map(|n| c.title.to_lowercase().contains(n))
                        .unwrap_or(true)
                        && min_score.map(|m| c.score >= m).unwrap_or(true))
            });
            format!("Kept {} of {before} clips", p.timeline.len())
        }
        RemoveClip { clip_id } => {
            let i = clip_index(p, clip_id)?;
            p.timeline.remove(i);
            format!("Removed clip {clip_id}")
        }
        MoveClip { clip_id, to_index } => {
            let i = clip_index(p, clip_id)?;
            let c = p.timeline.remove(i);
            let to = (*to_index).min(p.timeline.len());
            p.timeline.insert(to, c);
            format!("Moved clip {clip_id} to position {}", to + 1)
        }
        TrimClip {
            clip_id,
            in_s,
            out_s,
        } => {
            let i = clip_index(p, clip_id)?;
            let dur = media_duration(p, &p.timeline[i].media_id).unwrap_or(f64::INFINITY);
            let c = &mut p.timeline[i];
            let (ni, no) = (
                in_s.unwrap_or(c.in_s).max(0.0),
                out_s.unwrap_or(c.out_s).min(dur),
            );
            if no <= ni {
                return Err(Error::Other(format!(
                    "trim of {clip_id} would leave no video"
                )));
            }
            c.in_s = ni;
            c.out_s = no;
            format!("Trimmed {clip_id} to {ni:.1}s - {no:.1}s")
        }
        SetClipSpeed { clip_id, speed } => {
            let i = clip_index(p, clip_id)?;
            p.timeline[i].speed = speed.clamp(0.1, 10.0);
            format!("Speed of {clip_id} set to {}x", p.timeline[i].speed)
        }
        AddBlur {
            label,
            rect,
            media_id,
            start_s,
            end_s,
            style,
            strength,
        } => {
            let targets: Vec<String> = match media_id {
                Some(m) => vec![m.clone()],
                None => p.media.iter().map(|m| m.id.clone()).collect(),
            };
            for mid in &targets {
                if p.media(mid).is_none() {
                    return Err(Error::NotFound(format!("media '{mid}'")));
                }
                let dur = media_duration(p, mid).unwrap_or(f64::MAX / 4.0);
                let start = start_s.unwrap_or(0.0).max(0.0);
                let end = end_s.unwrap_or(dur).min(dur);
                if end <= start {
                    return Err(Error::Other(format!(
                        "blur '{label}' on {mid} would cover no time ({start:.1}s - {end:.1}s)"
                    )));
                }
                let mut b = BlurRegion::new_static(
                    next_blur_id(p),
                    mid.clone(),
                    start,
                    end,
                    rect.clamped(),
                );
                b.label = label.clone();
                if let Some(s) = style {
                    b.style = *s;
                }
                if let Some(s) = strength {
                    b.strength = (*s).clamp(1, 100);
                }
                p.blur_regions.push(b);
            }
            format!("Added blur '{label}' to {} video(s)", targets.len())
        }
        AddSuggestedBlur { suggestion, style } => {
            let s = preset
                .blur_suggestions
                .get(suggestion)
                .ok_or_else(|| Error::NotFound(format!("blur suggestion '{suggestion}'")))?
                .clone();
            apply_one(
                p,
                preset,
                &AddBlur {
                    label: s.label,
                    rect: s.roi,
                    media_id: None,
                    start_s: None,
                    end_s: None,
                    style: *style,
                    strength: None,
                },
            )?
        }
        RemoveBlur { blur_id } => {
            let before = p.blur_regions.len();
            p.blur_regions.retain(|b| &b.id != blur_id);
            if p.blur_regions.len() == before {
                return Err(Error::NotFound(format!("blur '{blur_id}'")));
            }
            format!("Removed blur {blur_id}")
        }
        SetExport {
            quality,
            codec,
            width,
            height,
            fps,
        } => {
            let e = &mut p.export;
            if let Some(q) = quality {
                e.quality = (*q).min(100);
            }
            if let Some(c) = codec {
                e.codec = *c;
            }
            if width.is_some() {
                e.width = *width;
            }
            if height.is_some() {
                e.height = *height;
            }
            if fps.is_some() {
                e.fps = *fps;
            }
            "Updated export settings".into()
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::detect::Analysis;
    use crate::detect::Moment;
    use crate::preset::PresetRegistry;
    use crate::project::{Fingerprint, MediaRef};

    fn project() -> Project {
        let mut p = Project::new("t", "fortnite", "1");
        p.media.push(MediaRef {
            id: "v1".into(),
            path: "a.mp4".into(),
            original_path: String::new(),
            fingerprint: Fingerprint {
                size: 1,
                head_tail_blake3: "x".into(),
            },
            info: None,
        });
        let m = |id: &str, t: f64, score: f32, title: &str| Moment {
            id: id.into(),
            start_s: t,
            end_s: t,
            score,
            title: title.into(),
            events: vec![],
            combos: vec![],
            counts: Default::default(),
        };
        p.analyses.insert(
            "v1".into(),
            Analysis {
                duration_s: 600.0,
                moments: vec![
                    m("m1", 30.0, 10.0, "Elimination"),
                    m("m2", 200.0, 55.0, "Triple Elim"),
                    m("m3", 400.0, 12.0, "Elimination"),
                ],
                ..Default::default()
            },
        );
        p
    }

    #[test]
    fn parses_fenced_model_output() {
        let text = "Sure!\n```json\n{\"reply\":\"Done\",\"commands\":[{\"op\":\"set_target_duration\",\"seconds\":30},{\"op\":\"add_suggested_blur\",\"suggestion\":\"killfeed\"}]}\n```";
        let r = parse_response(text).unwrap();
        assert_eq!(r.commands.len(), 2);
    }

    #[test]
    fn applies_a_typical_prompt() {
        let mut p = project();
        let mut preset = PresetRegistry::builtin_only().get("fortnite").unwrap();
        let cmds = vec![
            EditCommand::SetOrder {
                order: ClipOrder::ScoreAscending,
            },
            EditCommand::RebuildMontage,
            EditCommand::SetClipSpeed {
                clip_id: "c3".into(),
                speed: 0.5,
            },
            EditCommand::AddSuggestedBlur {
                suggestion: "killfeed".into(),
                style: Some(BlurStyle::Pixelate),
            },
        ];
        let r = apply(&mut p, &mut preset, &cmds).unwrap();
        assert_eq!(r.applied, 4);
        assert_eq!(p.timeline.len(), 3);
        assert_eq!(p.timeline[2].title, "Triple Elim");
        assert_eq!(p.timeline[2].speed, 0.5);
        assert_eq!(p.blur_regions[0].style, BlurStyle::Pixelate);
        assert_eq!(
            p.preset.overrides.as_ref().unwrap()["montage"]["order"],
            "score_ascending"
        );

        apply(
            &mut p,
            &mut preset,
            &[EditCommand::KeepClips {
                title_contains: Some("triple".into()),
                min_score: None,
            }],
        )
        .unwrap();
        assert_eq!(p.timeline.len(), 1);
        assert_eq!(p.timeline[0].id, "c1");
    }

    #[test]
    fn parses_reply_with_braces_in_chatter() {
        let text = "Plan {draft} for {\"x\":0.1}: done.\n{\"reply\":\"Ok\",\"commands\":[{\"op\":\"rebuild_montage\"}]}\nLet me know {anything} else!";
        let r = parse_response(text).unwrap();
        assert_eq!(r.reply, "Ok");
        assert_eq!(r.commands, vec![EditCommand::RebuildMontage]);
        assert!(parse_response("no json here").is_err());
        assert!(parse_response("{not json}").is_err());
    }

    #[test]
    fn trim_and_blur_stay_inside_the_media() {
        let mut p = project();
        let mut preset = PresetRegistry::builtin_only().get("fortnite").unwrap();
        apply(&mut p, &mut preset, &[EditCommand::RebuildMontage]).unwrap();
        apply(
            &mut p,
            &mut preset,
            &[EditCommand::TrimClip {
                clip_id: "c3".into(),
                in_s: None,
                out_s: Some(9999.0),
            }],
        )
        .unwrap();
        assert_eq!(p.timeline[2].out_s, 600.0);

        let blur = |start_s, end_s| EditCommand::AddBlur {
            label: "x".into(),
            rect: NormRect::new(0.0, 0.0, 0.1, 0.1),
            media_id: Some("v1".into()),
            start_s,
            end_s,
            style: None,
            strength: None,
        };
        apply(&mut p, &mut preset, &[blur(Some(10.0), Some(5000.0))]).unwrap();
        assert_eq!(p.blur_regions[0].end_s, 600.0);
        assert!(apply(&mut p, &mut preset, &[blur(Some(30.0), Some(20.0))]).is_err());
    }

    #[test]
    fn clip_ids_stay_stable_within_one_reply() {
        let mut p = project();
        let mut preset = PresetRegistry::builtin_only().get("fortnite").unwrap();
        rebuild(&mut p, &preset);
        let starts: Vec<f64> = p.timeline.iter().map(|c| c.in_s).collect();
        assert_eq!(starts.len(), 3);
        let remove = |id: &str| EditCommand::RemoveClip { clip_id: id.into() };
        apply(&mut p, &mut preset, &[remove("c1"), remove("c2")]).unwrap();
        assert_eq!(p.timeline.len(), 1);
        assert_eq!(p.timeline[0].in_s, starts[2]);
        assert_eq!(p.timeline[0].id, "c1");
    }

    #[test]
    fn unknown_clip_is_an_error() {
        let mut p = project();
        let mut preset = PresetRegistry::builtin_only().get("fortnite").unwrap();
        assert!(apply(
            &mut p,
            &mut preset,
            &[EditCommand::RemoveClip {
                clip_id: "c99".into()
            }]
        )
        .is_err());
    }
}
