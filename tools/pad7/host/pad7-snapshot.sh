#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause-Patent
# pad7-snapshot.sh: Manage known-good vendor_boot baselines and check clean branch merges (host-only, never touches device).
# Usage:
#   pad7-snapshot.sh [--dir DIR] save <label> <image-file> [note]
#   pad7-snapshot.sh [--dir DIR] list
#   pad7-snapshot.sh [--dir DIR] verify <label>
#   pad7-snapshot.sh check-merge <target-branch> <source-branch> [repo-dir]
set -eu

SNAP_DIR="${PAD7_SNAP_DIR:-/work/uke-macos/snapshots}"
while [ $# -gt 0 ]; do
  case "$1" in
    --dir) SNAP_DIR="$2"; shift 2 ;;
    *) break ;;
  esac
done

cmd="${1:-list}"
if [ $# -gt 0 ]; then shift; fi

case "$cmd" in
  save)
    label="${1:-}"; img="${2:-}"; note="${3:-}"
    [ -n "$label" ] && [ -f "$img" ] || { echo "Usage: pad7-snapshot.sh save <label> <image-file> [note]" >&2; exit 2; }
    case "$label" in *[!A-Za-z0-9._-]*) echo "Invalid label: $label" >&2; exit 2 ;; esac
    dst="$SNAP_DIR/$label"
    [ ! -e "$dst" ] || { echo "Snapshot '$label' already exists at $dst" >&2; exit 1; }
    mkdir -p "$dst"
    base=$(basename "$img")
    cp "$img" "$dst/$base"
    (cd "$dst" && sha256sum "$base" > SHA256SUMS)
    commit=$(git rev-parse --short HEAD 2>/dev/null || echo "unknown")
    branch=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "unknown")
    cat > "$dst/META.txt" <<EOF
label=$label
created=$(date '+%Y-%m-%d %H:%M:%S %z')
image=$base
bytes=$(stat -c %s "$dst/$base" 2>/dev/null || stat -f %z "$dst/$base")
branch=$branch
commit=$commit
note=$note
EOF
    echo "Saved known-good snapshot '$label' in $dst ($(cat "$dst/SHA256SUMS"))"
    ;;
  list)
    if [ ! -d "$SNAP_DIR" ]; then echo "No snapshots in $SNAP_DIR"; exit 0; fi
    for d in "$SNAP_DIR"/*; do
      [ -f "$d/META.txt" ] || continue
      lbl=$(basename "$d")
      dt=$(grep '^created=' "$d/META.txt" | cut -d= -f2-)
      cm=$(grep '^commit=' "$d/META.txt" | cut -d= -f2-)
      nt=$(grep '^note=' "$d/META.txt" | cut -d= -f2-)
      printf '%-20s %-26s commit=%-8s %s\n' "$lbl" "$dt" "$cm" "$nt"
    done
    ;;
  verify)
    label="${1:-}"
    [ -n "$label" ] || { echo "Usage: pad7-snapshot.sh verify <label>" >&2; exit 2; }
    dst="$SNAP_DIR/$label"
    [ -f "$dst/SHA256SUMS" ] || { echo "Snapshot '$label' not found in $SNAP_DIR" >&2; exit 1; }
    (cd "$dst" && sha256sum -c SHA256SUMS)
    ;;
  check-merge)
    target="${1:-ruri/pad7-dual}"; source="${2:-ruri/pad7-opt}"; repo="${3:-.}"
    # Use git merge-tree --write-tree (non-destructive, zero working tree mutation)
    if git -C "$repo" merge-tree --write-tree "$target" "$source" >/dev/null 2>&1; then
      echo "CLEAN MERGE: '$source' merges into '$target' with zero conflicts."
      exit 0
    else
      echo "CONFLICT: '$source' has merge conflicts with '$target':" >&2
      git -C "$repo" merge-tree --write-tree --name-only "$target" "$source" || true
      exit 1
    fi
    ;;
  *)
    echo "Usage: pad7-snapshot.sh [--dir DIR] <save|list|verify|check-merge> ..." >&2
    exit 2
    ;;
esac
