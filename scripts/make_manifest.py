#!/usr/bin/env python3
"""Build (and sign) the update manifest for a release.

The manifest tells installed apps what is newer than what they have:

- presets: data files, installed instantly in the background
- engine:  the native engine library per platform; desktop apps swap it in on
           next launch when its ABI matches (no reinstall)
- app:     the full app; only offered when the UI itself changed or the
           engine ABI changed (min_supported_build)

Usage (see .github/workflows/release.yml):

  make_manifest.py --version 0.2.0 --build 42 --min-build 40 --abi 1 \
      --base-url https://github.com/OWNER/REPO/releases/download/v0.2.0 \
      --engine windows-x64=dist/montage_ffi-windows-x64.dll \
      --app windows-x64=dist/MontageMaker-windows-x64.zip \
      --app android-arm64=dist/MontageMaker-android-arm64.apk \
      --presets presets --out dist

If UPDATE_SIGNING_KEY (base64 Ed25519 seed) is set, writes manifest.json.sig.
"""
import argparse
import base64
import datetime as dt
import hashlib
import json
import os
import shutil
from pathlib import Path


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def pairs(values):
    out = {}
    for v in values or []:
        platform, _, path = v.partition("=")
        out[platform] = Path(path)
    return out


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--version", required=True)
    ap.add_argument("--build", type=int, required=True)
    ap.add_argument("--min-build", type=int, required=True, help="oldest app build that can take this engine")
    ap.add_argument("--abi", type=int, required=True)
    ap.add_argument("--base-url", required=True)
    ap.add_argument("--engine", action="append")
    ap.add_argument("--app", action="append")
    ap.add_argument("--presets", default="presets")
    ap.add_argument("--notes", default="")
    ap.add_argument("--out", default="dist")
    a = ap.parse_args()

    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    base = a.base_url.rstrip("/")

    def entry(path: Path) -> dict:
        name = path.name
        if path.resolve().parent != out.resolve():
            shutil.copy2(path, out / name)
        return {"url": f"{base}/{name}", "sha256": sha256(path), "size": path.stat().st_size}

    presets = []
    for p in sorted(Path(a.presets).glob("*.json")):
        if p.name == "index.json":
            continue
        doc = json.loads(p.read_text(encoding="utf-8"))
        target = out / f"preset-{doc['id']}.json"
        shutil.copy2(p, target)
        presets.append({
            "id": doc["id"],
            "name": doc.get("name", doc["id"]),
            "version": doc["version"],
            "schema_version": doc.get("schema_version", 1),
            **entry(target),
        })

    manifest = {
        "schema": 1,
        "generated_at": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
        "app": {
            "version": a.version,
            "build": a.build,
            "min_supported_build": a.min_build,
            "notes": a.notes,
            "downloads": {k: entry(v) for k, v in pairs(a.app).items()},
        },
        "engine": {
            "version": a.version,
            "abi": a.abi,
            "files": {k: entry(v) for k, v in pairs(a.engine).items()},
        },
        "presets": presets,
    }
    data = json.dumps(manifest, indent=2).encode("utf-8")
    (out / "manifest.json").write_bytes(data)

    key = os.environ.get("UPDATE_SIGNING_KEY", "").strip()
    if key:
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

        sk = Ed25519PrivateKey.from_private_bytes(base64.b64decode(key))
        (out / "manifest.json.sig").write_text(base64.b64encode(sk.sign(data)).decode())
        print("manifest signed")
    else:
        print("UPDATE_SIGNING_KEY not set: manifest is unsigned (engine updates will be refused by the app)")


if __name__ == "__main__":
    main()
