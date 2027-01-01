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
FILES=(StepsPanelPolicy StepsPromptPolicy StepsPanelLayout StepMark CommandStep CommandStepWording StepActivityPolicy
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

# Steps stay in memory: the panel's files may store one on/off key and nothing else. The
# two statements that do are exempt word for word; a file that cannot be read fails.
memory_only() {  # <file>...
    python3 - "$@" <<'PY'
import re, sys
allowed = {"get { UserDefaults.standard.bool(forKey: key) }",
           "set { UserDefaults.standard.set(newValue, forKey: key) }"}
stores = re.compile(r"UserDefaults|FileManager|FileHandle|\.write\(|Codable|Encodable|NSLog|os_log|Logger\(|print\(|dump\(|fputs|@AppStorage")
found, seen = [], set()
try:
    for path in sys.argv[1:]:
        for number, text in enumerate(open(path, encoding="utf-8"), 1):
            code = text.strip()
            if code.startswith("//"): continue
            if code in allowed and code not in seen: seen.add(code); continue
            if stores.search(code): found.append(f"{path.split('/')[-1]}:{number} {code}")
except (OSError, UnicodeError) as error:
    found.append(f"not scanned: {error}")
if seen != allowed: found.append("the on/off setting is not where it is expected")
print("  FAIL MEMORY-ONLY: " + " | ".join(found) if found else "  ok   MEMORY-ONLY")
sys.exit(bool(found))
PY
}

if [[ "${1:-}" != --falsify ]]; then
    prepare "$WORK/a" && compile "$WORK/a" || exit 2
    "$WORK/a/run" Resources; status=$?
    [[ $status == 0 || $status == 1 ]] || { echo "error: harness exit $status" >&2; exit 2; }
    memory_only $SRC/StepsPanel*.swift $SRC/StepsPromptPolicy.swift $SRC/StepsSetupView.swift \
        $SRC/SpaceViewController+StepsPanel.swift || status=1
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
  'finished-while-running@StepsPanelPolicy@STATE@guard last.isRunning else@guard false else'
  'waiting-without-evidence@StepsPanelPolicy@STATE@waiting ? Self.waiting : nil@Self.waiting'
  'password-question-accepted@StepsPromptPolicy@EVIDENCE@!mode.canonical, @'
  'guard-dropped@StepsPromptPolicy@EVIDENCE@!shellClosed, guardAllows,@!shellClosed,'
  'running-step-dropped@StepsPromptPolicy@EVIDENCE@lineEditorIsReading && !stepRunning@lineEditorIsReading'
  'helper-not-named@StepsPromptPolicy@EVIDENCE@shellIsAlone ? Self.unsure : Self.alongside@Self.unsure'
  'code-127-has-a-verdict@StepsPanelPolicy@SHAPE@        case .ended: self = .ended@        case .ended(127): self = .interrupted\n        case .ended: self = .ended'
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
# The scan itself: a missing file, and a store beside an allowed statement, must both fail.
cp "$SRC/SpaceViewController+StepsPanel.swift" "$WORK/scan.swift"
memory_only "$WORK/scan.swift" >/dev/null || { echo "  ENV    the scan fails on shipped source" >&2; exit 2; }
if memory_only "$WORK/scan.swift" "$WORK/absent.swift" >/dev/null 2>&1; then echo "  MISSED scan-error"; missed=1
else echo "  caught scan-error -> MEMORY-ONLY"; fi
sed 's/set { UserDefaults.standard.set(newValue, forKey: key) }/&; UserDefaults.standard.set(1, forKey: "x")/' \
    "$WORK/scan.swift" >"$WORK/scan2.swift"
if memory_only "$WORK/scan2.swift" >/dev/null 2>&1; then echo "  MISSED second-store"; missed=1
else echo "  caught second-store -> MEMORY-ONLY"; fi
echo "falsify: $((${#MUTANTS[@]} + 2)) run"
exit $missed
