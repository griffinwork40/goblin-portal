#!/bin/bash
#
# check-terminal-accessibility.sh
# GUI, invisible window, no focus theft: does the terminal answer an assistive client?
#
# Builds the app, links check-terminal-accessibility-harness.swift against its objects, feeds
# SYNTHETIC text to a real TerminalPane and calls the NSAccessibility methods. The AX API is
# pointed at the harness process only. It never starts VoiceOver, prompts for permission, or
# reads another app. What it cannot show is how VoiceOver sounds or behaves:
# .afk/verification/terminal-voiceover-checklist.md. Local only (needs a window server).
#
# --falsify: one APFS clone, sed mutants one at a time, each counted only when its DECLARED
# case fails. FALSIFY_ONLY=<case> runs one.
# EXIT: 0 pass · 1 a case failed, or a mutant was missed · 2 environment, no build, stale mutant.
#
set -uo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
HARNESS="$ROOT/Scripts/check-terminal-accessibility-harness.swift"
command -v swiftc >/dev/null 2>&1 || { echo "error: swiftc not found." >&2; exit 2; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
BFLAGS=(); swift build --help 2>&1 | grep -q -- '--build-system' && BFLAGS=(--build-system swiftbuild)

build_and_link() { # <app-dir> <out>
  (cd "$1" && swift build "${BFLAGS[@]}" >"$TMP/build.log" 2>&1) || {
    echo "error: swift build failed in $1" >&2; grep error: "$TMP/build.log" | head -5 >&2; exit 2; }
  local products="$1/.build/out/Products/Debug" objects list
  objects="$(find "$1/.build/out/Intermediates.noindex" -type d \
    -path '*/Debug/GoblinPortal-p.build/Objects-normal/*' -print -quit 2>/dev/null)"
  [[ -f "$objects/TerminalPane.o" && -e "$products/SwiftTerm.o" ]] || {
    echo "error: app objects not found under $1/.build" >&2; exit 2; }
  list="$(ls "$objects"/*.o | grep -v '/main\.o$')"
  # shellcheck disable=SC2086
  (IFS=$'\n'; swiftc -parse-as-library -o "$2" "$HARNESS" -I "$objects" -I "$products" -I "$products/include" \
    $list "$products/SwiftTerm.o" -framework AppKit 2>"$TMP/link.log") || {
    echo "error: harness would not compile" >&2; grep error: "$TMP/link.log" | head -5 >&2; exit 2; }
}
run() { # <binary>; sets out/status. A hang is an environment failure, not a verdict.
  status=0; out="$(perl -e 'alarm 120; exec @ARGV' "$1" 2>&1)" || status=$?
}

build_and_link "$ROOT" "$TMP/gate"
run "$TMP/gate"; echo "$out"
[[ $status -eq 0 || $status -eq 1 ]] || { echo "error: harness ended with $status" >&2; exit 2; }
[[ $status -eq 0 ]] || exit 1
[[ "${1:-}" == "--falsify" ]] || exit 0

mkdir "$TMP/clone"
cp -cR "$ROOT" "$TMP/clone/app" || { echo "error: clone failed" >&2; exit 2; }
ln -s "$(cd "$ROOT/.." && pwd -P)/vendor" "$TMP/clone/vendor"
missed=0; ran=0
mutant() { # <file> <sed expression> <case that must fail>
  [[ -z "${FALSIFY_ONLY:-}" || "$FALSIFY_ONLY" == "$3" ]] || return 0
  local shipped="$ROOT/Sources/GoblinPortal/$1" copy="$TMP/clone/app/Sources/GoblinPortal/$1"
  sed "$2" "$shipped" >"$copy"
  cmp -s "$shipped" "$copy" && { echo "error: mutant for $3 no longer applies" >&2; exit 2; }
  build_and_link "$TMP/clone/app" "$TMP/mutant"
  run "$TMP/mutant"; cat "$shipped" >"$copy"; ran=$((ran + 1))
  [[ $status -le 1 ]] || { echo "error: mutant for $3 ended with $status:" >&2; tail -3 <<<"$out" >&2; exit 2; }
  if [[ $status -eq 1 ]] && grep -q "FAIL $3 " <<<"$out"; then echo "  ok   mutant caught by $3"
  else echo "  MISS mutant for $3 (exit $status): $(grep FAIL <<<"$out" | head -3)"; missed=1; fi
}
V=GoblinPortalTerminalView+Accessibility.swift; S=GoblinPortalTerminalView+AccessibilitySnapshot.swift
E=TerminalAccessibilityElement.swift
mutant $V 's/isAccessibilityElement() -> Bool { false }/isAccessibilityElement() -> Bool { true }/' FLOOD-SOURCE
mutant $E 's/switch coalescer.changed(at: now)/switch TerminalAXCoalescer.Action.now/' FLOOD-RATE
mutant $E 's/if unanswered >= Self.unansweredLimit/if unanswered < 0/' IDLE-STOP
mutant $E 's/CGFloat(cells.rows.upperBound) \* size.height/CGFloat(cells.rows.lowerBound) * size.height/' FRAMES
mutant $S 's/old.generation == line.generation, //' UPDATE
mutant $S 's/ || cell.attribute.style.contains(.invisible)//' CONCEALED
mutant $S 's/child.label == "selection"/child.label == "renamed"/' SELECTION
mutant TerminalPane+ShellExit.swift 's/announce(.shellEnded)//' SAY-SHELL
mutant TerminalPane.swift 's/if status == .attention { announce(.needsAttention) }//' SAY-ATTENTION
mutant SpaceViewController+RegionFocus.swift 's/^        window.makeFirstResponder(list)//' KEY-SIDEBAR
[[ $ran -gt 0 ]] || { echo "error: no mutant ran" >&2; exit 2; }
[[ $missed -eq 0 ]] || exit 1
echo "all $ran mutants caught"
