#!/usr/bin/env bash
# Fetches AIOStreams' renderer, which shows the page (App/Web/RendererPage.swift): Renderer.xcframework from the renderer's
# release (renderer-apple.zip), checked against that release's SHA256SUMS, into build/Renderer.xcframework,
# which project.yml embeds. The renderer's own build takes a Mac with Xcode and Rust nightly
# (github.com/AIOStreams/renderer, scripts/apple.sh), so the app takes the released one: from mickey2266/renderer,
# a fork with fixes for the Apple TV not yet in AIOStreams' release (its Apple TV workflow publishes tv-* releases).
#
#   bash scripts/fetch-renderer.sh            # the release named below
#   RENDERER_REPO=AIOStreams/renderer RENDERER_VERSION=v0.7.0 bash scripts/fetch-renderer.sh
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
repo="${RENDERER_REPO:-mickey2266/renderer}"
version="${RENDERER_VERSION:-tv-0.6.0-10}"
base="https://github.com/$repo/releases/download/$version"
out="$here/build"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

curl -fsSL --retry 3 -o "$work/renderer-apple.zip" "$base/renderer-apple.zip"
curl -fsSL --retry 3 -o "$work/SHA256SUMS" "$base/SHA256SUMS"
expected="$(grep -E '[ *]renderer-apple\.zip$' "$work/SHA256SUMS" | awk '{print $1}')"
[ -n "$expected" ] || { echo "SHA256SUMS of $version names no renderer-apple.zip" >&2; exit 1; }
actual="$(shasum -a 256 "$work/renderer-apple.zip" | awk '{print $1}')"
[ "$expected" = "$actual" ] || { echo "renderer-apple.zip of $version is $actual, SHA256SUMS says $expected" >&2; exit 1; }

unzip -q "$work/renderer-apple.zip" -d "$work/zip"
found="$(find "$work/zip" -maxdepth 3 -type d -name Renderer.xcframework | head -1)"
[ -n "$found" ] || { echo "No Renderer.xcframework in renderer-apple.zip of $version" >&2; exit 1; }
mkdir -p "$out"
rm -rf "$out/Renderer.xcframework"
cp -R "$found" "$out/Renderer.xcframework"
# Its licences, in the apps' list shape, which the app adds to its own (AppAnswers.licenses).
licences="$(find "$work/zip" -maxdepth 3 -name licenses.json | head -1)"
[ -z "$licences" ] || cp "$licences" "$out/renderer-licenses.json"
echo "Renderer $version: $out/Renderer.xcframework"
