//! Measures the per-frame cost of the built-in Fortnite signals.
//!
//! ```text
//! cargo run --release -p montage-core --example bench_signals [frames.rgb] [width] [height]
//! ```
//!
//! `frames.rgb` is raw RGB24 at the analysis size, e.g.
//! `ffmpeg -i clip.mp4 -t 20 -vf fps=10,scale=960:540,format=rgb24 -f rawvideo frames.rgb`.
//! Without it, pseudo-random frames are used.

use std::time::Instant;

use montage_core::detect::{Analyzer, Frame};
use montage_core::plugin::Registry;
use montage_core::preset::builtin_presets;

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let width: u32 = args.get(2).and_then(|s| s.parse().ok()).unwrap_or(960);
    let height: u32 = args.get(3).and_then(|s| s.parse().ok()).unwrap_or(540);
    let len = (width * height * 3) as usize;
    let frames: Vec<Vec<u8>> = match args.get(1) {
        Some(p) => std::fs::read(p)
            .expect("read frames")
            .chunks_exact(len)
            .map(|c| c.to_vec())
            .collect(),
        None => {
            let mut x = 0x1234_5678u32;
            (0..50)
                .map(|_| {
                    (0..len)
                        .map(|_| {
                            x ^= x << 13;
                            x ^= x >> 17;
                            x ^= x << 5;
                            x as u8
                        })
                        .collect()
                })
                .collect()
        }
    };
    let preset = builtin_presets()
        .into_iter()
        .find(|p| p.id == "fortnite")
        .unwrap();
    let preset_all = preset.clone();
    let preset = &preset_all;
    // Each signal alone, single-threaded.
    let registry = Registry::new();
    let shared: Vec<Frame> = frames
        .iter()
        .enumerate()
        .map(|(i, rgb)| Frame::new(i as f64 / 10.0, width, height, rgb.clone()))
        .collect();
    for (id, def) in &preset.signals {
        if def.kind.is_audio() {
            continue;
        }
        let mut sig = registry.build_signal(&def.kind).unwrap();
        let reps = (1000 / shared.len().max(1)).max(1);
        let started = Instant::now();
        let mut acc = 0.0f64;
        for _ in 0..reps {
            for f in &shared {
                acc += sig.measure(f) as f64;
            }
        }
        let us = started.elapsed().as_secs_f64() * 1e6 / (reps * shared.len()) as f64;
        println!("  {id:<18} {us:>8.1} us/frame (sum {acc:.4})");
    }
    let rounds = (2000 / frames.len().max(1)).max(1);
    let mut analyzer = Analyzer::new(preset.clone(), &Registry::new()).unwrap();
    let mut n = 0u64;
    let started = Instant::now();
    for r in 0..rounds {
        for (i, rgb) in frames.iter().enumerate() {
            let t = (r * frames.len() + i) as f64 / 10.0;
            analyzer.push_frame(&Frame::new(t, width, height, rgb.clone()));
            n += 1;
        }
    }
    let el = started.elapsed().as_secs_f64();
    let a = analyzer.finish(None);
    let checksum: f64 = a
        .signals
        .values()
        .flat_map(|s| s.values.iter())
        .map(|v| *v as f64)
        .sum();
    println!(
        "{n} frames {width}x{height}: {:.1} us/frame, {:.0} frames/s (checksum {checksum:.6})",
        el * 1e6 / n as f64,
        n as f64 / el
    );
}
