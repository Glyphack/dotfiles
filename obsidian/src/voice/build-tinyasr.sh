#!/bin/bash
# Builds tinyasr.wasm.gz from https://github.com/dkaraush/tinyasr
# Needs Rust with: rustup target add wasm32-unknown-unknown
set -euo pipefail
cd "$(dirname "$0")"
voice="$PWD"
work="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$work"' EXIT

git clone --quiet --filter=blob:none --no-checkout https://github.com/dkaraush/tinyasr.git "$work/tinyasr"
cd "$work/tinyasr"
git sparse-checkout set src include web
git checkout --quiet c2e03f2
# Keeps the last second of silence, without it a sentence can come out empty.
git apply "$voice/tinyasr.patch"

# The folder names of this computer stay out of the file.
export RUSTFLAGS="-C target-feature=+simd128 --remap-path-prefix $HOME= --remap-path-prefix $work="
cargo build --release --target wasm32-unknown-unknown --target-dir target --manifest-path web/wasm/Cargo.toml
gzip -9 -n -c target/wasm32-unknown-unknown/release/tinyasr_web.wasm > "$voice/tinyasr.wasm.gz"
