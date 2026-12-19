#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
node "$ROOT_DIR/tests/dpi_preset_ui.cjs"
node "$ROOT_DIR/tests/dpi_autotune_ui.cjs"
