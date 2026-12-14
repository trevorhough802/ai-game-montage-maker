//! Turn scored moments into a montage timeline.

use serde::{Deserialize, Serialize};

use crate::detect::Moment;
use crate::preset::{ClipOrder, ClipSettings, MontageSettings};

/// One clip on the montage timeline, cut from a media file.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct TimelineClip {
    pub id: String,
    pub media_id: String,
    /// Source in/out points, seconds.
    pub in_s: f64,
    pub out_s: f64,
    #[serde(default = "one")]
    pub speed: f32,
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub score: f32,
    /// Moments (by id) this clip came from; empty for manually added clips.
    #[serde(default)]
    pub moment_ids: Vec<String>,
    #[serde(default)]
    pub locked: bool,
}
fn one() -> f32 {
    1.0
}

impl TimelineClip {
    pub fn duration(&self) -> f64 {
        (self.out_s - self.in_s).max(0.0) / self.speed.max(0.01) as f64
    }
}

/// Moments of one media file, as input to [`build_timeline`].
pub struct MediaMoments<'a> {
    pub media_id: &'a str,
    pub duration_s: f64,
    pub moments: &'a [Moment],
}

pub fn build_timeline(
    inputs: &[MediaMoments<'_>],
    clip: &ClipSettings,
    montage: &MontageSettings,
) -> Vec<TimelineClip> {
    // 1. Candidate clips per media, merged when they overlap or nearly touch.
    let mut cands: Vec<TimelineClip> = vec![];
    for m in inputs {
        let mut per: Vec<TimelineClip> = vec![];
        // Score of the single best moment in each clip of `per`, which names the clip.
        let mut best: Vec<f32> = vec![];
        let mut sorted: Vec<&Moment> = m
            .moments
            .iter()
            .filter(|x| x.score >= montage.min_score)
            .collect();
        sorted.sort_by(|a, b| a.start_s.total_cmp(&b.start_s));
        for mo in sorted {
            let in_s = (mo.start_s - clip.pre_roll_s as f64).max(0.0);
            let out_s = (mo.end_s + clip.post_roll_s as f64).min(m.duration_s.max(mo.end_s));
            if let Some(last) = per.last_mut() {
                if in_s - last.out_s <= clip.merge_gap_s as f64 {
                    last.out_s = last.out_s.max(out_s);
                    last.score += mo.score;
                    let top = best.last_mut().expect("one best score per clip");
                    if mo.score > *top {
                        *top = mo.score;
                        last.title = mo.title.clone();
                    }
                    last.moment_ids.push(mo.id.clone());
                    continue;
                }
            }
            per.push(TimelineClip {
                id: String::new(),
                media_id: m.media_id.to_string(),
                in_s,
                out_s,
                speed: 1.0,
                title: mo.title.clone(),
                score: mo.score,
                moment_ids: vec![mo.id.clone()],
                locked: false,
            });
            best.push(mo.score);
        }
        // Cap clip length, keeping the end (the payoff) of long fights.
        for c in &mut per {
            let max = clip.max_clip_s as f64;
            if max > 0.0 && c.out_s - c.in_s > max {
                c.in_s = c.out_s - max;
            }
        }
        cands.extend(per);
    }

    // 2. Fit the target duration: keep the best clips.
    let mut chosen = cands;
    if montage.target_duration_s > 0.0 {
        chosen.sort_by(|a, b| b.score.total_cmp(&a.score));
        let mut total = 0.0;
        let budget = montage.target_duration_s as f64;
        chosen.retain(|c| {
            if total == 0.0 || total + c.duration() <= budget {
                total += c.duration();
                true
            } else {
                false
            }
        });
    }

    // 3. Order.
    let media_order = |id: &str| {
        inputs
            .iter()
            .position(|m| m.media_id == id)
            .unwrap_or(usize::MAX)
    };
    match montage.order {
        ClipOrder::Chronological => chosen.sort_by(|a, b| {
            media_order(&a.media_id)
                .cmp(&media_order(&b.media_id))
                .then(a.in_s.total_cmp(&b.in_s))
        }),
        ClipOrder::ScoreDescending => chosen.sort_by(|a, b| b.score.total_cmp(&a.score)),
        ClipOrder::ScoreAscending => chosen.sort_by(|a, b| a.score.total_cmp(&b.score)),
    }
    for (i, c) in chosen.iter_mut().enumerate() {
        c.id = format!("c{}", i + 1);
    }
    chosen
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeMap;

    fn moment(id: &str, s: f64, e: f64, score: f32) -> Moment {
        Moment {
            id: id.into(),
            start_s: s,
            end_s: e,
            score,
            title: id.into(),
            events: vec![],
            combos: vec![],
            counts: BTreeMap::new(),
        }
    }

    #[test]
    fn merges_and_budgets() {
        let ms = vec![
            moment("a", 10.0, 12.0, 10.0),
            moment("b", 17.0, 18.0, 15.0), // within merge gap of a's clip
            moment("c", 100.0, 101.0, 50.0),
            moment("d", 200.0, 200.0, 5.0), // below min score
            moment("e", 300.0, 300.0, 12.0),
        ];
        let clip = ClipSettings {
            pre_roll_s: 4.0,
            post_roll_s: 2.0,
            merge_gap_s: 2.0,
            max_clip_s: 30.0,
        };
        let mut mon = MontageSettings {
            target_duration_s: 0.0,
            min_score: 10.0,
            order: ClipOrder::Chronological,
        };
        let input = [MediaMoments {
            media_id: "v1",
            duration_s: 400.0,
            moments: &ms,
        }];
        let tl = build_timeline(&input, &clip, &mon);
        assert_eq!(tl.len(), 3);
        assert_eq!((tl[0].in_s, tl[0].out_s), (6.0, 20.0));
        assert_eq!(tl[0].moment_ids, vec!["a", "b"]);
        // A merged clip is named after its best moment, not the first one.
        assert_eq!(tl[0].title, "b");

        mon.target_duration_s = 22.0; // fits c (7s) + a/b (14s), not e
        let tl = build_timeline(&input, &clip, &mon);
        assert_eq!(
            tl.iter()
                .map(|c| c.moment_ids[0].as_str())
                .collect::<Vec<_>>(),
            vec!["a", "c"]
        );
    }

    #[test]
    fn caps_long_clips_keeping_the_end() {
        let ms = vec![moment("a", 10.0, 100.0, 99.0)];
        let clip = ClipSettings {
            pre_roll_s: 4.0,
            post_roll_s: 2.0,
            merge_gap_s: 2.0,
            max_clip_s: 20.0,
        };
        let mon = MontageSettings {
            target_duration_s: 0.0,
            min_score: 0.0,
            order: ClipOrder::Chronological,
        };
        let tl = build_timeline(
            &[MediaMoments {
                media_id: "v",
                duration_s: 200.0,
                moments: &ms,
            }],
            &clip,
            &mon,
        );
        assert_eq!((tl[0].in_s, tl[0].out_s), (82.0, 102.0));
    }
}
