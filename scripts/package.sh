#!/usr/bin/env bash
# Build a relocatable native package without publishing or installing it.
set -euo pipefail
PACKAGE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PACKAGE_ROOT"
cargo build --release --locked --target-dir "$PACKAGE_ROOT/target"
PACKAGE_NAME="syn-coder-$(uname -s | tr '[:upper:]' '[:lower:]')-$(uname -m)"
PACKAGE_STAGE="$(mktemp -d "${TMPDIR:-/tmp}/syn-coder-package.XXXXXX")"
mkdir -p "$PACKAGE_STAGE/$PACKAGE_NAME/bin" "$PACKAGE_STAGE/$PACKAGE_NAME/libexec/syn-coder" "$PACKAGE_STAGE/$PACKAGE_NAME/share/syn-coder"
install -m 755 target/release/syn-coder "$PACKAGE_STAGE/$PACKAGE_NAME/bin/syn-coder"
install -m 755 start-syn-coder.sh "$PACKAGE_STAGE/$PACKAGE_NAME/libexec/syn-coder/start-syn-coder.sh"
cp -R templates "$PACKAGE_STAGE/$PACKAGE_NAME/libexec/syn-coder/"
cp README.md LICENSE .env.example "$PACKAGE_STAGE/$PACKAGE_NAME/share/syn-coder/"
DOC_ROOT="$PACKAGE_STAGE/$PACKAGE_NAME/share/syn-coder"
cp -R profiles "$DOC_ROOT/"
mkdir -p "$DOC_ROOT/docs" "$DOC_ROOT/templates"
cp -R docs/assets docs/implementation.md "$DOC_ROOT/docs/"
cp templates/LICENSE-APACHE-2.0 "$DOC_ROOT/templates/"
mkdir -p dist
tar -czf "dist/$PACKAGE_NAME.tar.gz" -C "$PACKAGE_STAGE" "$PACKAGE_NAME"
if command -v sha256sum >/dev/null 2>&1; then
  (cd dist && sha256sum "$PACKAGE_NAME.tar.gz" > "$PACKAGE_NAME.tar.gz.sha256")
else
  (cd dist && shasum -a 256 "$PACKAGE_NAME.tar.gz" > "$PACKAGE_NAME.tar.gz.sha256")
fi
echo "Built $PACKAGE_ROOT/dist/$PACKAGE_NAME.tar.gz"
echo "Staging files retained at $PACKAGE_STAGE"
