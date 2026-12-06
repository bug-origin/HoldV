#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${1:-}"
SHA256="${2:-}"
TAP_REPO="${TAP_REPO:-bug-origin/homebrew-tap}"

if [[ -z "$VERSION" ]]; then
    VERSION="$(sed -n 's/^VERSION="\${VERSION:-\([^"]*\)}"/\1/p' "$ROOT_DIR/scripts/build_app.sh")"
fi

if [[ -z "$SHA256" ]]; then
    SUMS_FILE="$ROOT_DIR/build/release/SHA256SUMS.txt"
    if [[ ! -f "$SUMS_FILE" ]]; then
        echo "Error: pass <version> <dmg-sha256>, or build release first so $SUMS_FILE exists." >&2
        exit 1
    fi
    SHA256="$(awk -v target="HoldV-${VERSION}-arm64.dmg" '$2 == target { print $1 }' "$SUMS_FILE")"
fi

if [[ -z "$VERSION" || ! "$SHA256" =~ ^[0-9a-fA-F]{64}$ ]]; then
    echo "Error: invalid version ('$VERSION') or SHA-256 ('$SHA256')." >&2
    exit 1
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "==> Cloning ${TAP_REPO}..."
gh repo clone "$TAP_REPO" "$TMP_DIR/tap" -- --depth 1

cat > "$TMP_DIR/tap/Casks/holdv.rb" << EOF
cask "holdv" do
  version "${VERSION}"
  sha256 "${SHA256}"

  url "https://github.com/bug-origin/HoldV/releases/download/v#{version}/HoldV-#{version}-arm64.dmg"
  name "HoldV"
  desc "Minimalist frosted-glass clipboard manager triggered by holding Cmd+V"
  homepage "https://github.com/bug-origin/HoldV"

  livecheck do
    url :url
    strategy :github_latest
  end

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "HoldV.app"

  uninstall quit: "com.holdv.app"

  zap trash: [
    "~/Library/Application Support/HoldV",
    "~/Library/Preferences/com.holdv.app.plist",
  ]
end
EOF

cd "$TMP_DIR/tap"
if git diff --quiet Casks/holdv.rb; then
    echo "==> Casks/holdv.rb is already up to date for v${VERSION}."
    exit 0
fi

git add Casks/holdv.rb
git commit -m "chore: update HoldV cask to v${VERSION}"
git push origin main
echo "==> Updated ${TAP_REPO} Casks/holdv.rb to v${VERSION} (${SHA256})."
