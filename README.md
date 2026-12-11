# AI Game Montage Maker

A native, cross-platform app (Windows and Android first) that scans your gameplay
recordings, finds the moments worth sharing (eliminations, headshots, double and
triple elims, squad wipes) and cuts them into a montage. Detection is driven by
**editable game presets** that can be updated when a game patch moves the HUD.
Fortnite is the first preset.

- **Hardware accelerated everywhere.** NVIDIA NVDEC/NVENC (H.264, HEVC, AV1) on
  Windows with Intel Quick Sync and AMD AMF as fallbacks, MediaCodec on Android,
  and analysis spread across every CPU core (all 32 threads on an i9-14900K).
  The app test-encodes on startup and only uses encoders that really work.
- **Region blur.** Blur, pixelate or black-box any area (names, kill feed, chat),
  static or moving, previewed live and burned into the export.
- **AI editing (optional).** Connect Claude or any OpenAI-compatible provider and
  type things like "make it 45 seconds and slow down the triple elim".
- **Projects open on any device.** `.gmmproj` files store media paths relative to
  the project plus a content fingerprint, so a project made on your PC finds its
  recordings on your phone (or a different drive) automatically.
- **Built to be extended.** New games are JSON presets, new detectors plug into a
  registry, and plugins can store data in projects without breaking older builds.

## Layout

```
core/                 Rust engine (no UI)
  crates/montage-core   presets, detection, montage builder, project format,
                        blur, hardware probing, export planning, AI edit commands
  crates/montage-ffi    C ABI used by the app (JSON in, JSON out)
  crates/montage-cli    `gmm` command line tool (batch jobs, testing presets)
app/                  Flutter app (Windows, Android, plus Linux/macOS)
presets/              Shipped game presets + index.json for over-the-air updates
docs/                 Architecture, preset format, roadmap
scripts/              Build helpers
```

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for how the pieces fit and why.

## Building

Prerequisites: [Rust](https://rustup.rs) (stable), [Flutter](https://docs.flutter.dev/get-started/install) 3.38.x (pinned in CI),
and FFmpeg.

### Windows

```powershell
.\scripts\build_core.ps1 -Native     # Rust engine, tuned for your CPU
.\scripts\fetch_ffmpeg.ps1           # FFmpeg with NVENC / QSV / AMF, bundled with the app
cd app
flutter run -d windows               # or: flutter build windows --release
```

Visual Studio 2022 with "Desktop development with C++" is required by Flutter on Windows.
For NVENC you need a current NVIDIA driver; nothing else (no CUDA toolkit).

### Android

```bash
cargo install cargo-ndk
rustup target add aarch64-linux-android x86_64-linux-android
scripts/build_core.sh android
cd app && flutter run -d <device>
```

Android export needs an FFmpeg build with MediaCodec bundled in the APK; see
[docs/ROADMAP.md](docs/ROADMAP.md). Projects, presets, detection results, the
editor and AI editing already work there.

### Command line

```bash
cd core && cargo build --release
./target/release/gmm hw                                  # what acceleration is available
./target/release/gmm analyze match.mp4                   # detect + build timeline -> match.gmmproj
./target/release/gmm edit match.gmmproj '[{"op":"add_suggested_blur","suggestion":"killfeed"}]'
./target/release/gmm export match.gmmproj -o montage.mp4
```

## Tests

```bash
cd core && cargo test          # engine: presets, detection, combos, project format, export plans, AI edits
cd app && flutter analyze && flutter test
```

CI runs both on every push and produces a Windows build and Android APKs as
downloadable artifacts.

## Status

This is the foundation. The detection pipeline, presets, project format, blur,
export and AI edit layer are implemented and tested end to end on synthetic
footage. **The Fortnite screen regions and thresholds are first estimates and
need tuning on real recordings**; the preset editor and `gmm analyze` exist for
exactly that. See the [roadmap](docs/ROADMAP.md).

## Releases and updates

Releases are built by GitHub Actions. `scripts/release.sh 0.2.0` bumps versions, tags `v0.2.0` and pushes; `release.yml` then builds the Windows zip, the Android APKs and the engine library, and publishes them with a signed `manifest.json`.

The app updates in three tiers, smallest first:

| Tier | What | How it applies |
|---|---|---|
| Presets | `presets/*.json` | Pushing to `main` republishes them (`presets.yml`); apps install them instantly, keeping user edits. |
| Engine | `montage_ffi` library (desktop) | Downloaded and verified in the background, swapped in on next launch. Only when the engine ABI matches. |
| App | Full installer / APK | Offered when newer; required only when the build is below `release.json`'s `min_supported_build` or the engine ABI changed. |

Every manifest is signed with Ed25519. One-time setup: run `python3 scripts/update_key.py`, add the printed private key as the `UPDATE_SIGNING_KEY` repository secret, and keep it out of the repo. Builds embed the public key automatically.
