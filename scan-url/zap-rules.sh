#!/usr/bin/env bash
# Build .zap-rules.tsv in the workspace from shipped defaults plus optional
# tests/.zap/rules.tsv so caller entries append after (and override) defaults.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT=".zap-rules.tsv"

cat "${SCRIPT_DIR}/rules.tsv" > "$OUT"
if [[ -f tests/.zap/rules.tsv ]]; then
  printf '\n' >> "$OUT"
  cat tests/.zap/rules.tsv >> "$OUT"
fi

printf '%s\n' "$OUT"
