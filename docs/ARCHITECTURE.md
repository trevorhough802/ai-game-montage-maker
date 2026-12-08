# Architecture

## Stack and why

| Layer | Choice | Why |
|---|---|---|
| Engine | **Rust** (`core/`) | Native speed, no GC pauses, safe multithreading (rayon) to use every core, and one codebase that compiles for Windows x64 and Android arm64. |
| UI | **Flutter** (`app/`) | One native UI for Windows and Android (and Linux/macOS for free), GPU-rendered with Impeller/Skia so blur/transparency effects are cheap, not a web view. |
| Bridge | C ABI, JSON messages (`montage-ffi`) | One function (`gmm_call`) keeps the boundary tiny and stable; no code generator to keep in sync. |
| Video I/O | **FFmpeg** as a separate process | Every hardware path in one place: NVDEC/NVENC, QSV, AMF, D3D11VA, MediaCodec, VideoToolbox. Running it as a process keeps licensing simple and isolates crashes. |
| Playback | `media_kit` (libmpv) | Hardware-decoded preview on every platform. |

## Data flow

```
recordings ──► FFmpeg decode (NVDEC / QSV / MediaCodec)
                  │ frames at 10 fps, scaled to 960 px      │ mono audio
                  ▼                                         ▼
            signal extractors (parallel per region)    loudness vs baseline
                  └───────────────┬─────────────────────────┘
                                  ▼
                 events (hysteresis triggers from the preset)
                                  ▼
          moments (clustered events + combo bonuses: double/triple/squad wipe)
                                  ▼
             timeline (pre/post roll, merge, length budget, ordering)
                                  ▼
     user edits / AI edit commands / blur regions  (project.gmmproj)
                                  ▼
     export plan: per-clip input seeking ─► blur ─► scale/pad ─► concat ─► NVENC/QSV/x264
```

## Presets (`presets/*.json`, `montage-core/src/preset.rs`)

A preset says where to look, what to measure, and how measurements turn into
highlights:

- **signals**: a measurement per sampled frame inside a normalized screen
  region. Built-in kinds: `bright_text` (white HUD text appearing),
  `color_presence` (e.g. yellow headshot numbers), `roi_change` (a counter
  ticking), `audio_peak`, and `plugin` (anything registered in code).
- **events**: a signal crossing a threshold (with hysteresis, minimum duration
  and cooldown) becomes an event with a score. Non-highlight events (gunfire,
  counter ticks) only add evidence to nearby highlights.
- **combos**: N events of a kind within a window, e.g. 3 eliminations in 12 s
  is a Triple Elim, with a bonus score.
- **clip / montage**: how much to keep before and after a play, when to merge,
  target length, ordering.

Collections are maps keyed by id so **user edits are stored as a JSON Merge
Patch** on top of the shipped preset. When a new preset version ships (say a
season moves the elimination callout), it is installed and the user's patch is
re-applied. `presets/index.json` lists the latest version of each preset; the
app compares versions and downloads newer ones.

## Project format (`.gmmproj`, `montage-core/src/project.rs`)

Plain JSON with a `format` marker and `schema_version`.

- Media paths are relative to the project with `/` separators, plus the
  original absolute path, plus a fingerprint (size + BLAKE3 of the first and
  last MiB). Opening a project on another device and pointing at a folder
  relinks every recording by fingerprint, regardless of name or drive letter.
- Unknown fields are preserved on load and written back on save, and plugins
  store data under `extensions.<plugin-id>`, so newer files survive older apps.
- Newer schema versions are rejected with a clear message rather than
  half-loaded; `migrate()` is where upgrades between versions go.

## Hardware acceleration (`hw.rs`, `export.rs`)

On startup the engine lists FFmpeg's encoders and hwaccels, then **test-encodes
and test-decodes** a few frames with each candidate. Order of preference:

- Windows: NVENC → Quick Sync → AMF → libx264/x265/SVT-AV1; decode CUDA → QSV → D3D11VA
- Android: MediaCodec
- macOS: VideoToolbox

If a hardware path fails during a real export, the job retries on the CPU
automatically. Analysis uses all CPU threads (rayon) for region measurements
and FFmpeg's own threading for decode. On a 14900K + RTX setup the expected
path is NVDEC decode, CPU (P+E cores) analysis and filtering, NVENC encode.

Each clip is a separate FFmpeg input with input-side seeking (`-ss` before
`-i`), so a three-hour recording is never decoded from the start.

## AI editing (`ai.rs`, `app/lib/core/ai_service.dart`)

The model never touches files. It receives the project summary and a list of
allowed operations, and replies with JSON edit commands (`set_target_duration`,
`add_suggested_blur`, `set_clip_speed`, ...). The engine validates and applies
them through the same path as manual edits, so every AI change is undoable.
Providers: Claude (default model `claude-opus-5-5`) and any OpenAI-compatible
endpoint (OpenAI, OpenRouter, local Ollama/LM Studio). Keys live in the OS
keychain / Android Keystore.

## Extending

- **New game**: add `presets/<game>.json` and an index entry. No code needed
  unless the game needs a new kind of signal.
- **New detector**: implement `FrameSignal` and register a factory in
  `plugin::Registry`; presets reference it with `"kind": "plugin"`. An ONNX
  model (CUDA/TensorRT/DirectML on Windows, NNAPI on Android) fits here.
- **New edit operation**: add a variant to `ai::EditCommand`; the AI prompt,
  CLI `gmm edit` and the app all pick it up.
- **New engine call for the UI**: add a method to `montage-ffi::dispatch`.
