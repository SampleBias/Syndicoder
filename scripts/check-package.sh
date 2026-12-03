#!/usr/bin/env bash
# Exercise the installed layout without a server, network, or real model download.
set -euo pipefail
archive="${1:?usage: bash scripts/check-package.sh PATH/TO/PACKAGE.tar.gz}"
archive="$(cd "$(dirname "$archive")" && pwd)/$(basename "$archive")"
name="$(basename "$archive" .tar.gz)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
(cd "$(dirname "$archive")" && sha256sum -c "$name.tar.gz.sha256")
tar -xzf "$archive" -C "$tmp"
cd "$tmp"
root="$tmp/$name"
bin="$root/bin/syn-coder"
launcher="$root/libexec/syn-coder/start-syn-coder.sh"
docs="$root/share/syn-coder"
[[ -x "$bin" && -x "$launcher" && -f "$docs/docs/assets/session.png" ]]
[[ ! -e "$docs/docs/validation" ]]
mkdir -p "$tmp/home" "$tmp/work"
cd "$tmp/work"
clean=(env -i "PATH=$PATH" "HOME=$tmp/home" "XDG_DATA_HOME=$tmp/data" "XDG_STATE_HOME=$tmp/state")
"${clean[@]}" "$bin" --help | grep -F 'syn-coder run'
"${clean[@]}" SYN_CODER_ATTACH=1 "$launcher" --version | grep -E '^syn-coder [0-9]'
[[ -d "$tmp/data/syn-coder" ]]
# Only checksum verification is exercised; the fixture is never used for inference.
legacy="$tmp/data/nemocode/models"
mkdir -p "$legacy"
printf 'offline checksum fixture\n' > "$legacy/fixture.gguf"
hash="$(sha256sum "$legacy/fixture.gguf" | cut -d' ' -f1)"
"${clean[@]}" NEMO_MODEL_FILE=fixture.gguf NEMO_MODEL_SHA256="$hash" "$bin" model verify
[[ -s "$legacy/fixture.gguf" && ! -e "$tmp/data/syn-coder/models/fixture.gguf" ]]
printf 'Verified relocated launcher, binary, and in-place legacy model reuse.\n'
