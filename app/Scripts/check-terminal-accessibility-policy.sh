#!/bin/bash
#
# check-terminal-accessibility-policy.sh
# Headless: the terminal-as-text arithmetic and the announcement rules.
#
# Compiles the SHIPPED TerminalAccessibilityText.swift, TerminalAnnouncementPolicy.swift and
# CommandOutcome.swift (all Foundation-only) with check-terminal-accessibility-policy-harness.swift.
# The view, the real AX API and the notifications are in check-terminal-accessibility.sh.
#
# --falsify: sed mutants on COPIES, each counted only when its DECLARED case fails.
# EXIT: 0 pass · 1 a case failed, or a mutant was missed · 2 no toolchain, no compile, stale mutant.
#
set -uo pipefail
cd "$(dirname "$0")/.."
SRC="Sources/GoblinPortal"
HARNESS="Scripts/check-terminal-accessibility-policy-harness.swift"
FILES=(TerminalAccessibilityText.swift TerminalAnnouncementPolicy.swift CommandOutcome.swift)
command -v swiftc >/dev/null 2>&1 || { echo "error: swiftc not found." >&2; exit 2; }
for f in "${FILES[@]}"; do [[ -f "$SRC/$f" ]] || { echo "error: $SRC/$f missing." >&2; exit 2; }; done
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

compile() { # <source-dir> <out>
  local paths=() f
  for f in "${FILES[@]}"; do paths+=("$1/$f"); done
  swiftc -parse-as-library -o "$2" "${paths[@]}" "$HARNESS" 2>"$TMP/compile.log" || {
    echo "error: would not compile:" >&2; grep error "$TMP/compile.log" | head -5 >&2; exit 2; }
}

compile "$SRC" "$TMP/gate"
status=0; out="$("$TMP/gate" 2>&1)" || status=$?
echo "$out"
[[ $status -eq 0 || $status -eq 1 ]] || { echo "error: harness died (exit $status)" >&2; exit 2; }
[[ $status -eq 0 ]] || exit 1
[[ "${1:-}" == "--falsify" ]] || exit 0

missed=0
mutant() { # <file> <sed expression> <case that must fail>
  local dir="$TMP/m" mstatus=0 mout
  rm -rf "$dir"; mkdir "$dir"
  for f in "${FILES[@]}"; do cp "$SRC/$f" "$dir/"; done
  sed -i '' "$2" "$dir/$1"
  cmp -s "$SRC/$1" "$dir/$1" && { echo "error: mutant for $3 no longer applies" >&2; exit 2; }
  compile "$dir" "$TMP/mutant"
  mout="$("$TMP/mutant" 2>&1)" || mstatus=$?
  if [[ $mstatus -eq 1 ]] && grep -q "FAIL $3 " <<<"$mout"; then echo "  ok   mutant caught by $3"
  else echo "  MISS mutant for $3 (exit $mstatus)"; missed=1; fi
}
T=TerminalAccessibilityText.swift; A=TerminalAnnouncementPolicy.swift
mutant $T 's/map.append(map\[column - 1\])/map.append(units)/' ROW-WIDE
mutant $T 's/(!keepTrailingSpaces \&\& cell.text == " ")/cell.text == " "/' ROW-BLANKS
mutant $T 's/location: range.location - lineStarts\[first\]/location: 0/' DOC-SUBSTRING
mutant $T 's/if lineStarts\[middle\] <= index/if lineStarts[middle] < index/' DOC-LINES
mutant $T 's/range.location <= length else/range.location <= Int.max else/' DOC-STALE
mutant $T 's/return previousStart\.\.<end/return max(oldest, liveTop - history)..<end/' WINDOW-STEADY
mutant $T 's/previousStart >= liveTop - history - slack/previousStart >= 0/' WINDOW-BOUND
mutant $T 's/func line(forIndex index: Int) -> Int {/& if index == 0 { return 0 };/' DOC-ERASED-1
mutant $A 's/speaksNewOutput = true/speaksNewOutput = false/' SPEAK-ALLOWED
mutant $A 's/        let text: String$/        let place = place(); _ = place; let text: String/; s/(place())/(place)/' SAY-LOOKUP
mutant $A 's/where seconds >= longCommand/where seconds >= 0/' SAY-QUICK
mutant $A 's/if code == 130 \&\& isCurrentPane { return nil }//' SAY-CTRL-C
mutant $A 's/longCommand: TimeInterval = 10/longCommand: TimeInterval = 9.95/' SAY-FLOOR
mutant $A 's/if scheduled { return .nothing }//; s/now - last < Self.interval/now - last < 0/' COALESCE-RATE
mutant $A 's/return .after(Self.interval - (now - last))/return .nothing/' COALESCE-LAST
mutant $A 's/count <= maximumLines, let/count <= 99999, let/; s/range.length <= maximumUnits/range.length <= 99999/' SPEAK-BURST
mutant $A 's/row > from.row else/row >= from.row else/' SPEAK-NEW
[[ $missed -eq 0 ]] || exit 1
echo "all mutants caught"
