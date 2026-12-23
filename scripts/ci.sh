#!/usr/bin/env bash
# EchoWise checks: the one command that must pass before a pull request merges. CI runs exactly this.
#   bash scripts/ci.sh
#   ECHOWISE_NO_SANDBOX=1 bash scripts/ci.sh   -> inside a sandbox (e.g. started by an agent)
# Build products stay outside the project folder (it may live in OneDrive / iCloud).
set -euo pipefail
cd "$(dirname "$0")/.."
SANDBOX=(); [[ "${ECHOWISE_NO_SANDBOX:-}" == 1 ]] && SANDBOX=(--disable-sandbox)

echo "== Bilingual check"
bash scripts/check_l10n.sh

echo "== Unit tests"
swift test ${SANDBOX[@]+"${SANDBOX[@]}"} --scratch-path "${CI_BUILD_DIR:-/tmp/echowise-ci}"

echo "✓ all checks passed"
