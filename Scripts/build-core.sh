#!/bin/bash
set -eu
cd "$(dirname "$0")/../Core"
export PATH="$(dirname "$(rustup which --toolchain stable rustc)"):$PATH"
for target in aarch64-apple-darwin aarch64-apple-ios-sim aarch64-apple-ios; do
 rustup run stable cargo build --locked --release --target "$target"
done
