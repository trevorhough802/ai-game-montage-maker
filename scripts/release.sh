#!/usr/bin/env bash
# Cut a release: bump versions, commit, tag, push. CI builds and publishes it.
#   scripts/release.sh 0.2.0
set -euo pipefail
V="${1:?usage: scripts/release.sh <version>}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
sed -i.bak -E "s/^version: .*/version: ${V}+0/" app/pubspec.yaml && rm app/pubspec.yaml.bak
sed -i.bak -E "0,/^version = \".*\"/s//version = \"${V}\"/" core/Cargo.toml && rm core/Cargo.toml.bak
(cd core && cargo update -w >/dev/null 2>&1 || true)
git add app/pubspec.yaml core/Cargo.toml core/Cargo.lock
git commit -m "Release ${V}"
git tag "v${V}"
git push origin HEAD "v${V}"
echo "Tagged v${V}. Watch the Release workflow on GitHub."
