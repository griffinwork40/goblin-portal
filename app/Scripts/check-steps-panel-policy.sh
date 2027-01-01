#!/bin/bash
#
# What does the Steps panel say, when may a step go back to the prompt, where does the
# panel go, and can its text be read? Compiles the SHIPPED StepsPanelPolicy.swift and
# StepsPanelLayout.swift with the step and theme files they use. Headless; in CI.
# check-steps-panel.sh drives the panel itself and needs a window server.
#
# --falsify mutates COPIES of the shipped files. A mutant counts only when its declared
# case fails; one that no longer applies or does not compile exits 2.
#
# EXIT: 0 pass, 1 failure or missed mutant, 2 environment.
#
set -uo pipefail
cd "$(dirname "$0")/.."
command -v swiftc >/dev/null 2>&1 || { echo "error: swiftc not found" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "error: python3 not found" >&2; exit 2; }

SRC=Sources/GoblinPortal
FILES=(StepsPanelPolicy StepsPanelLayout StepMark CommandStep CommandStepWording StepActivityPolicy
       ThemeContrast ThemeValues ThemeValues+CommunityPresets)
WORK="$(mktemp -d)" || exit 2
trap 'rm -rf "$WORK"' EXIT

prepare() {  # <dir>
    mkdir -p "$1" || return 2
    local f
    for f in "${FILES[@]}"; do cp "$SRC/$f.swift" "$1/" || return 2; done
    cp Scripts/check-steps-panel-policy-harness.swift "$1/main.swift" || return 2
}
compile() {  # <dir>
    swiftc -o "$1/run" "$1"/*.swift 2>"$1/compile.log" && return 0
    echo "error: compile failed" >&2; grep 'error:' "$1/compile.log" | head -5 >&2
    return 2
}

if [[ "${1:-}" != --falsify ]]; then
    prepare "$WORK/a" && compile "$WORK/a" || exit 2
    "$WORK/a/run" Resources; status=$?
    [[ $status == 0 || $status == 1 ]] || { echo "error: harness exit $status" >&2; exit 2; }
    # Steps stay in memory: the panel's files may store one on/off key and nothing else.
    stored="$(grep -vE '^[[:space:]]*//' $SRC/StepsPanel*.swift $SRC/SpaceViewController+StepsPanel.swift \
        | grep -E 'UserDefaults|FileManager|\.write\(to|Codable|NSLog|os_log|Logger\(|print\(' \
        | grep -vE 'UserDefaults\.standard\.(bool\(forKey: key\)|set\(newValue, forKey: key\))')"
    if [[ -n "$stored" ]]; then echo "  FAIL MEMORY-ONLY: $stored"; status=1; else echo "  ok   MEMORY-ONLY"; fi
    exit $status
fi

# name @ file @ case that must fail @ old @ new
MUTANTS=(
  'oldest-first@StepsPanelPolicy@ORDER@steps.reversed()@steps'
  'sends-return@StepsPanelPolicy@BYTES@"\u{1B}[201~" : text@"\u{1B}[201~" : text + "\r"'
  'truncated-allowed@StepsPanelPolicy@PROMPT@if step.isTruncated {\n            return .refused@if false {\n            return .refused'
  'newline-allowed@StepsPanelPolicy@PROMPT@CharacterSet.newlines.contains($0)@$0 == "\u{0}"'
  'unseen-allowed@StepsPanelPolicy@PROMPT@|| StepText.visible(text) != text@'
  'folder-not-mentioned@StepsPanelPolicy@FOLDER@!samePlace(ran, current)@false'
  'wrong-setup-line@StepsPanelPolicy@SETUP@source "$GOBLIN_PORTAL_INTEGRATION_BASH""#@source "$GOBLIN_PORTAL_INTEGRATION""#'
  'ready-while-running@StepsPanelPolicy@STATE@guard last.isRunning else@guard false else'
  'shared-shape@StepsPanelPolicy@SHAPE@case .ended: self = .ended@case .ended: self = .finished'
  'terminal-crushed@StepsPanelLayout@PLACEMENT@width - side >= minimumTerminalWidth@width >= minimumTerminalWidth'
  'theme-grey-kept@StepsPanelLayout@CONTRAST@mainRatio = 7.0@mainRatio = 4.0'
)
missed=0
for row in "${MUTANTS[@]}"; do
    IFS='@' read -r name file want old new <<<"$row"
    dir="$WORK/$name"; prepare "$dir" || exit 2
    python3 - "$dir/$file.swift" "$old" "$new" <<'PY' || { echo "  STALE  $name" >&2; exit 2; }
import sys
path, old, new = sys.argv[1:]
old, new = old.replace("\\n", "\n"), new.replace("\\n", "\n")
text = open(path).read()
if text.count(old) != 1: sys.exit(3)
open(path, "w").write(text.replace(old, new))
PY
    compile "$dir" || { echo "  ENV    $name did not compile" >&2; exit 2; }
    out="$("$dir/run" Resources 2>&1)"; status=$?
    if [[ $status == 1 && "$out" == *"FAIL $want:"* ]]; then echo "  caught $name -> $want"
    elif [[ $status == 0 || $status == 1 ]]; then echo "  MISSED $name"; missed=1
    else echo "  ENV    $name exit $status" >&2; exit 2; fi
    rm -rf "$dir"
done
echo "falsify: ${#MUTANTS[@]} run"
exit $missed
