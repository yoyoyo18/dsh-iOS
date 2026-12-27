#!/usr/bin/env bash
# Assembles the DSHIOS-Plus source tree:
#
#   upstream everettjf/dsh-ios (cloned at build time)  +  our overlay
#
# The overlay adds new files only (app/ capability classes, a guest plugin,
# an agentic profile); the few upstream files that need edits are patched by
# scripts/patch-tree.py — idempotently, so re-running is safe.
#
# Usage: scripts/assemble.sh <destination-directory>
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"                  # DSHIOS-Plus repo root (overlay lives here)
DEST="${1:?usage: assemble.sh <destination-directory>}"
UPSTREAM_URL="${UPSTREAM_URL:-https://github.com/everettjf/dsh-ios.git}"
UPSTREAM_REF="${UPSTREAM_REF:-}"          # empty = upstream default branch

if [ -e "$DEST/.git" ] && [ -n "${DSH_KEEP_ASSEMBLED:-}" ]; then
    echo "==> Upstream tree already assembled at $DEST — reusing (DSH_KEEP_ASSEMBLED=1)"
else
    echo "==> Cloning upstream $UPSTREAM_URL"
    rm -rf "$DEST"
    git clone --depth 1 "$UPSTREAM_URL" "$DEST"
fi

if [ -n "$UPSTREAM_REF" ]; then
    echo "==> Checking out upstream ref $UPSTREAM_REF"
    git -C "$DEST" fetch --depth 1 origin "$UPSTREAM_REF"
    git -C "$DEST" checkout --force FETCH_HEAD
fi

echo "==> Copying overlay app sources (new capability classes)"
cp "$REPO"/overlay/app/*.h "$DEST/app/"
cp "$REPO"/overlay/app/*.m "$DEST/app/"

echo "==> Copying guest overlay (plugin + agentic profile)"
cp -R "$REPO"/overlay/guest/. "$DEST/rootfs/overlay/"

echo "==> Patching upstream files"
python3 "$HERE/patch-tree.py" "$DEST"

echo "==> Assembled DSHIOS-Plus tree:"
echo "      app/DSH{TTS,Haptic,Time,Download,URLFetch,Mail,Clipboard,OpenURL}Capability.{h,m}"
echo "      rootfs/overlay/usr/local/lib/dsh-plugins/dsh-host-bridge-plus/"
echo "      rootfs/overlay/usr/local/share/dsh/{agentic,grokbot,dots-gpt}.patch.yml"
echo "    Upstream tree is ready at $DEST — next: make emulator rootfs project app"
