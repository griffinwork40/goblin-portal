#!/bin/bash
# monitor-vendor-drift.sh — informational: how far has upstream SwiftTerm drifted
# from the vendored pin?
#
# Reads the pin SHA from patches/swiftterm/SwiftTerm.pin, queries the GitHub API
# for the commit count on upstream main since that SHA, and prints the delta.
# Uses ::warning annotations in CI so the number shows in the Actions summary
# without failing the build.
#
# Exit codes:
#   0  always (this is a report, not a gate)
#
# Requirements:
#   - gh CLI authenticated (GitHub Actions runners have this; local needs `gh auth`)
#   - Network access to api.github.com
#
# When the API is unreachable or the pin SHA is not found upstream, prints a note
# and exits 0 — a network blip must never break CI.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PIN_FILE="$REPO_ROOT/patches/swiftterm/SwiftTerm.pin"
UPSTREAM_REPO="migueldeicaza/SwiftTerm"

# Thresholds for CI annotations
WARN_AT=50
ALERT_AT=100

# --- read the pin -----------------------------------------------------------

if [[ ! -f "$PIN_FILE" ]]; then
  echo "check-vendor-drift: pin file not found, skipping"
  exit 0
fi

pin_value() {
  sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" "$PIN_FILE" | head -1 | tr -d '[:space:]'
}

PIN_SHA="$(pin_value upstream_commit)"
if [[ -z "$PIN_SHA" ]]; then
  echo "check-vendor-drift: no upstream_commit in pin file, skipping"
  exit 0
fi

PIN_SHORT="${PIN_SHA:0:10}"

# --- query upstream ----------------------------------------------------------

if ! command -v gh >/dev/null 2>&1; then
  echo "check-vendor-drift: gh CLI not found, skipping"
  exit 0
fi

# gh api exits non-zero on network errors or 404 (pin SHA force-pushed away).
# --jq on gh api filters the response without a second call.
AHEAD_BY="$(gh api "repos/$UPSTREAM_REPO/compare/$PIN_SHA...main" --jq '.ahead_by' 2>/dev/null)" || {
  echo "check-vendor-drift: API unreachable or pin SHA not found upstream, skipping"
  exit 0
}
# Second call for file count — the compare endpoint is cached by GitHub's CDN so
# the marginal cost is negligible, and it avoids a jq dependency.
FILES_CHANGED="$(gh api "repos/$UPSTREAM_REPO/compare/$PIN_SHA...main" --jq '.files | length' 2>/dev/null)" || FILES_CHANGED=""

if [[ -z "$AHEAD_BY" ]]; then
  echo "check-vendor-drift: could not parse API response, skipping"
  exit 0
fi

# --- pin date (best-effort) --------------------------------------------------

PIN_DATE="$(gh api "repos/$UPSTREAM_REPO/commits/$PIN_SHA" --jq '.commit.committer.date[0:10]' 2>/dev/null)" || PIN_DATE="unknown"

# --- report ------------------------------------------------------------------

DAYS_OLD=""
if [[ "$PIN_DATE" != "unknown" ]]; then
  PIN_EPOCH="$(date -j -f "%Y-%m-%d" "$PIN_DATE" "+%s" 2>/dev/null || date -d "$PIN_DATE" "+%s" 2>/dev/null)" || PIN_EPOCH=""
  if [[ -n "$PIN_EPOCH" ]]; then
    NOW_EPOCH="$(date "+%s")"
    DAYS_OLD=$(( (NOW_EPOCH - PIN_EPOCH) / 86400 ))
  fi
fi

AGE_STR=""
if [[ -n "$DAYS_OLD" ]]; then
  AGE_STR=" (${DAYS_OLD}d old)"
fi

echo "vendor-drift: pin $PIN_SHORT${AGE_STR} is $AHEAD_BY commits / ${FILES_CHANGED:-?} files behind upstream main"

# CI annotations (GitHub Actions only)
if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
  if [[ "$AHEAD_BY" -ge "$ALERT_AT" ]]; then
    echo "::warning title=SwiftTerm vendor drift ($AHEAD_BY commits)::Pin $PIN_SHORT${AGE_STR} is $AHEAD_BY commits behind upstream. Schedule a vendor bump — drift at this level makes future bumps significantly harder."
  elif [[ "$AHEAD_BY" -ge "$WARN_AT" ]]; then
    echo "::warning title=SwiftTerm vendor drift ($AHEAD_BY commits)::Pin $PIN_SHORT${AGE_STR} is $AHEAD_BY commits behind upstream. Consider scheduling a vendor bump soon."
  else
    echo "::notice title=SwiftTerm vendor drift ($AHEAD_BY commits)::Pin $PIN_SHORT${AGE_STR} is $AHEAD_BY commits behind upstream."
  fi
fi

# Machine-readable output for scheduled tasks
if [[ "${VENDOR_DRIFT_JSON:-}" == "1" ]]; then
  cat <<EOF
{"pin_sha":"$PIN_SHA","pin_date":"$PIN_DATE","days_old":${DAYS_OLD:-null},"ahead_by":$AHEAD_BY,"files_changed":${FILES_CHANGED:-null},"warn_at":$WARN_AT,"alert_at":$ALERT_AT}
EOF
fi

exit 0
