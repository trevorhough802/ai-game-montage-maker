# Roadmap

## Done (foundation)

- Rust engine: presets with merge-patch user edits and versioned updates,
  signal/event/combo detection, montage builder, `.gmmproj` format with
  fingerprint relinking, blur model, hardware probing, export planning and
  rendering with CPU fallback, AI edit commands. 36 engine unit tests and an end to
  end run on synthetic footage.
- `gmm` CLI.
- Flutter app: glass UI, home screen, editor (moments, preview with live blur
  overlay and blur drawing, drag-to-reorder timeline, clip/blur/export/AI
  inspectors), preset editor (sliders, regions, raw JSON), settings,
  keyboard shortcuts, undo/redo, phone layout.
- CI: Rust on Windows and Linux, Flutter analyze/test, Windows build and
  Android APK artifacts.

## Next

1. **Tune the Fortnite preset on real footage.** Record a few matches (1080p
   and 1440p, default HUD), run `gmm analyze`, compare against what actually
   happened, adjust regions/thresholds. Keep a small labelled set of clips for
   regression tests.
2. **Preset update download in the app** (index check on startup; the engine
   side `presets_updates` / `preset_install` already exists).
3. **Android storage**: accept `content://` picks (copy to app storage or hand
   FFmpeg a file descriptor) and bundle an FFmpeg build with MediaCodec in the
   APK for on-device export.
4. **Smarter detection plugin**: ONNX Runtime signal (kill-feed text / icon
   classifier) with CUDA/TensorRT/DirectML on Windows and NNAPI on Android.
5. **GPU filter path**: keep frames on the GPU during export (`scale_cuda`,
   `overlay_cuda`) when no CPU-only filters are needed.
6. **Effects**: transitions, slow-motion ramps on the kill, zoom punch-ins,
   music sync to beats, captions.
7. **Region calibrator**: drag preset regions directly on a paused frame.
8. More game presets (Valorant, Apex, CoD, CS2...).
