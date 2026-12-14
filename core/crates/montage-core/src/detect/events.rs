//! Signals -> events -> scored moments.

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

use super::SignalSeries;
use crate::preset::Preset;

/// A discrete gameplay event, e.g. one elimination.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Event {
    /// Event type id from the preset (`elimination`, `headshot`...).
    pub kind: String,
    /// Time the trigger fired, in seconds.
    pub t: f64,
    /// Peak signal value while the trigger was active (rough confidence).
    pub strength: f32,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ComboHit {
    pub combo: String,
    pub label: String,
    pub start_s: f64,
    pub end_s: f64,
    pub bonus: f32,
}

/// A cluster of events worth a clip.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Moment {
    pub id: String,
    /// First and last highlight event in the cluster.
    pub start_s: f64,
    pub end_s: f64,
    pub score: f32,
    pub title: String,
    /// Indices into [`super::Analysis::events`].
    pub events: Vec<usize>,
    pub combos: Vec<ComboHit>,
    /// Counts per event kind, e.g. `{"elimination": 3, "headshot": 1}`.
    pub counts: BTreeMap<String, u32>,
}

/// Run every event trigger in the preset over the signal series.
pub fn detect_events(preset: &Preset, series: &BTreeMap<String, SignalSeries>) -> Vec<Event> {
    let mut events = vec![];
    for (kind, def) in &preset.events {
        let Some(s) = series.get(&def.trigger.signal) else {
            continue;
        };
        let tr = &def.trigger;
        let mut armed = true;
        let mut candidate: Option<(f64, f32)> = None;
        let mut last_fire = f64::NEG_INFINITY;
        for (&t, &v) in s.times.iter().zip(&s.values) {
            if armed {
                if v > tr.rise_above {
                    let (start, peak) = candidate.get_or_insert((t, v));
                    *peak = peak.max(v);
                    if t - *start >= tr.min_duration_s as f64 - 1e-9 {
                        if *start - last_fire >= def.cooldown_s as f64 {
                            events.push(Event {
                                kind: kind.clone(),
                                t: *start,
                                strength: *peak,
                            });
                            last_fire = *start;
                        }
                        armed = false;
                        candidate = None;
                    }
                } else {
                    candidate = None;
                }
            } else if v < tr.fall_below {
                armed = true;
            }
        }
    }
    events.sort_by(|a, b| a.t.total_cmp(&b.t).then_with(|| a.kind.cmp(&b.kind)));

    // Drop events whose requirement (another event nearby) is not met.
    let reqs: Vec<_> = events
        .iter()
        .map(|e| preset.events.get(&e.kind).and_then(|d| d.requires.clone()))
        .collect();
    let snapshot = events.clone();
    let mut i = 0;
    events.retain(|e| {
        let keep = match &reqs[i] {
            None => true,
            Some(r) => snapshot
                .iter()
                .any(|o| o.kind == r.event && (o.t - e.t).abs() <= r.window_s as f64),
        };
        i += 1;
        keep
    });
    events
}

/// Cluster highlight events into moments, add supporting events and combo bonuses.
pub fn find_moments(preset: &Preset, events: &[Event]) -> Vec<Moment> {
    let clip = &preset.clip;
    let gap = (clip.pre_roll_s + clip.post_roll_s + clip.merge_gap_s) as f64;
    let is_highlight = |e: &Event| {
        preset
            .events
            .get(&e.kind)
            .map(|d| d.highlight)
            .unwrap_or(false)
    };

    // 1. Cluster highlight events.
    let mut clusters: Vec<Vec<usize>> = vec![];
    let mut last_t = f64::NEG_INFINITY;
    for (i, e) in events.iter().enumerate().filter(|(_, e)| is_highlight(e)) {
        if clusters.is_empty() || e.t - last_t > gap {
            clusters.push(vec![]);
        }
        clusters.last_mut().unwrap().push(i);
        last_t = e.t;
    }

    let mut moments = vec![];
    for (n, cluster) in clusters.into_iter().enumerate() {
        let start = events[cluster[0]].t;
        let end = events[*cluster.last().unwrap()].t;
        // 2. Pull in supporting events inside the clip window.
        let lo = start - clip.pre_roll_s as f64;
        let hi = end + clip.post_roll_s as f64;
        let members: Vec<usize> = events
            .iter()
            .enumerate()
            .filter(|(i, e)| cluster.contains(i) || (!is_highlight(e) && e.t >= lo && e.t <= hi))
            .map(|(i, _)| i)
            .collect();
        let mut score = 0.0;
        let mut counts = BTreeMap::new();
        for &i in &members {
            let e = &events[i];
            score += preset.events.get(&e.kind).map(|d| d.score).unwrap_or(0.0);
            *counts.entry(e.kind.clone()).or_insert(0u32) += 1;
        }
        // 3. Combos, biggest first; each event counts toward one combo only.
        let combos = find_combos(preset, events, &cluster);
        score += combos.iter().map(|c| c.bonus).sum::<f32>();
        let title = title_for(preset, events, &cluster, &combos);
        moments.push(Moment {
            id: format!("m{}", n + 1),
            start_s: start,
            end_s: end,
            score,
            title,
            events: members,
            combos,
            counts,
        });
    }
    moments
}

fn find_combos(preset: &Preset, events: &[Event], cluster: &[usize]) -> Vec<ComboHit> {
    let mut defs: Vec<_> = preset.combos.iter().collect();
    defs.sort_by(|a, b| {
        b.1.count
            .cmp(&a.1.count)
            .then(b.1.bonus.total_cmp(&a.1.bonus))
    });
    let mut used = vec![false; events.len()];
    let mut hits = vec![];
    for (id, c) in defs {
        let idx: Vec<usize> = cluster
            .iter()
            .copied()
            .filter(|&i| events[i].kind == c.event)
            .collect();
        let n = c.count as usize;
        let mut s = 0;
        while s + n <= idx.len() {
            let win = &idx[s..s + n];
            let span = events[win[n - 1]].t - events[win[0]].t;
            if span <= c.window_s as f64 && win.iter().all(|&i| !used[i]) {
                win.iter().for_each(|&i| used[i] = true);
                hits.push(ComboHit {
                    combo: id.clone(),
                    label: c.label.clone(),
                    start_s: events[win[0]].t,
                    end_s: events[win[n - 1]].t,
                    bonus: c.bonus,
                });
                s += n;
            } else {
                s += 1;
            }
        }
    }
    hits.sort_by(|a, b| a.start_s.total_cmp(&b.start_s));
    hits
}

fn title_for(preset: &Preset, events: &[Event], cluster: &[usize], combos: &[ComboHit]) -> String {
    if let Some(best) = combos.iter().max_by(|a, b| a.bonus.total_cmp(&b.bonus)) {
        return best.label.clone();
    }
    // Each kind once, in order of first appearance ("Elim + Headshot", not
    // "Elim + Headshot + Elim").
    let mut kinds: Vec<&str> = vec![];
    for &i in cluster {
        let k = events[i].kind.as_str();
        if !kinds.contains(&k) {
            kinds.push(k);
        }
    }
    let labels: Vec<String> = kinds
        .iter()
        .map(|k| {
            preset
                .events
                .get(*k)
                .map(|d| d.label.clone())
                .unwrap_or_else(|| k.to_string())
        })
        .collect();
    labels.join(" + ")
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::preset::PresetRegistry;

    fn series(points: &[(f64, f32)]) -> SignalSeries {
        let mut s = SignalSeries::default();
        for &(t, v) in points {
            s.push(t, v);
        }
        s
    }

    /// Signal sampled at 10 fps, high during the given pulses.
    fn pulses(duration: f64, at: &[f64], len: f64, hi: f32) -> SignalSeries {
        let mut pts = vec![];
        let mut t = 0.0;
        while t < duration {
            let on = at.iter().any(|&a| t >= a && t < a + len);
            pts.push((t, if on { hi } else { 0.0 }));
            t += 0.1;
        }
        series(&pts)
    }

    #[test]
    fn hysteresis_and_min_duration() {
        let preset = PresetRegistry::builtin_only().get("fortnite").unwrap();
        let mut m = BTreeMap::new();
        // 0.05s blip (too short) at 5s, real callouts at 10s and 30s.
        m.insert(
            "elim_callout".to_string(),
            pulses(40.0, &[5.0, 10.0, 30.0], 0.6, 0.2),
        );
        let mut s = m["elim_callout"].clone();
        // Make the 5s pulse a single sample only.
        for (t, v) in s.times.iter().zip(s.values.iter_mut()) {
            if *t > 5.05 && *t < 5.7 {
                *v = 0.0;
            }
        }
        m.insert("elim_callout".into(), s);
        let ev = detect_events(&preset, &m);
        let elims: Vec<f64> = ev
            .iter()
            .filter(|e| e.kind == "elimination")
            .map(|e| e.t)
            .collect();
        assert_eq!(elims.len(), 2, "{elims:?}");
        assert!((elims[0] - 10.0).abs() < 0.11);
    }

    #[test]
    fn triple_elim_scores_combo() {
        let preset = PresetRegistry::builtin_only().get("fortnite").unwrap();
        let mut m = BTreeMap::new();
        m.insert(
            "elim_callout".to_string(),
            pulses(120.0, &[20.0, 23.0, 27.0, 90.0], 1.0, 0.2),
        );
        m.insert(
            "headshot_numbers".to_string(),
            pulses(120.0, &[89.5], 0.5, 0.05),
        );
        let ev = detect_events(&preset, &m);
        let moments = find_moments(&preset, &ev);
        assert_eq!(moments.len(), 2);
        assert_eq!(moments[0].title, "Triple Elim");
        assert_eq!(moments[0].counts["elimination"], 3);
        assert!(moments[0].score > moments[1].score);
        assert!(moments[1].title.contains("Elimination") && moments[1].title.contains("Headshot"));
    }

    #[test]
    fn title_lists_each_kind_once() {
        let preset = PresetRegistry::builtin_only().get("fortnite").unwrap();
        let ev = |kind: &str, t: f64| Event {
            kind: kind.into(),
            t,
            strength: 1.0,
        };
        let events = vec![
            ev("elimination", 10.0),
            ev("headshot", 11.0),
            ev("elimination", 30.0),
        ];
        assert_eq!(
            title_for(&preset, &events, &[0, 1, 2], &[]),
            "Elimination + Headshot"
        );
    }
}
