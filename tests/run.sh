#!/usr/bin/env bash
set -euo pipefail

ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
TMPDIR="$(mktemp -d)"
trap 'rm -rf "$TMPDIR"' EXIT

run_suite() {
  local name="$1"
  local entry="$2"
  local test_file="$3"
  local bundle="$TMPDIR/${name}.luau"
  cat "$ROOT/tests/mock_host.luau" "$ROOT/pangolin/$entry" "$ROOT/tests/$test_file" > "$bundle"
  luau "$bundle"
}

run_suite service service.luau test_service.luau
run_suite widget widget.luau test_widget.luau
run_suite panel panel.luau test_panel.luau
run_suite launcher launcher.luau test_launcher.luau
