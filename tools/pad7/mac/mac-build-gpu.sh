#!/bin/bash
set -euo pipefail
R=~/uke-macos-build; cd $R
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_UPGRADE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1 HOMEBREW_NO_ENV_HINTS=1
B=/opt/homebrew; for f in bison flex glslang; do $B/bin/brew list --versions $f >/dev/null || $B/bin/brew install $f; done
export RUSTUP_HOME=$R/rust/rustup CARGO_HOME=$R/rust/cargo
[ -x $CARGO_HOME/bin/cargo ] || curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --no-modify-path --profile minimal --component rust-src
[ -d venv ] || bin/python3 -m venv venv
venv/bin/pip install --quiet meson mako pyyaml packaging setuptools
export PATH=$R/venv/bin:$CARGO_HOME/bin:$B/opt/llvm/bin:$B/opt/bison/bin:$B/opt/flex/bin:$B/bin:$PATH
rustc --version; meson --version; echo "== $(date +%T) STEP gpu"
python3 UniXNU-uke/scripts/build-nativemetal-v2.py --source NativeMetal --mesa mesa --mesa-build build-mesa --output out-nmv2
echo "== $(date +%T) STEP gpu-done"; cat out-nmv2/NativeAdrenoMetalV2.sha256; ls -la out-nmv2/NativeAdrenoMetalV2.bundle/Contents/MacOS
