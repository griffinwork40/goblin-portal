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
# case fails. Each runs only the group of cases it belongs to. FALSIFY_ONLY=<case> runs one.
# A run that ends with 2 (the environment) is tried once more; its reason is always printed.
# EXIT: 0 pass · 1 a case failed, or a mutant was missed · 2 environment, no build, stale mutant.
#
set -uo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
HARNESS=("$ROOT/Scripts/check-terminal-accessibility-harness.swift" "$ROOT/Scripts/check-terminal-accessibility-cases.swift")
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
  (IFS=$'\n'; swiftc -parse-as-library -o "$2" "${HARNESS[@]}" -I "$objects" -I "$products" -I "$products/include" \
    $list "$products/SwiftTerm.o" -framework AppKit 2>"$TMP/link.log") || {
    echo "error: harness would not compile" >&2; grep error: "$TMP/link.log" | head -5 >&2; exit 2; }
}
run() { # <binary> [group]; sets out/status. A hang is an environment failure, not a verdict.
  local try
  for try in 1 2; do
    status=0; out="$(perl -e 'alarm 180; exec @ARGV' "$@" 2>&1)" || status=$?
    [[ $status -eq 2 && $try -eq 1 ]] || return 0
    echo "  note: run ended with 2, trying once more: $(grep '^error:' <<<"$out")"
  done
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
mutant() { # <file> <sed expression> <group> <case that must fail> [trap: it may die inside that case]
  [[ -z "${FALSIFY_ONLY:-}" || "$FALSIFY_ONLY" == "$4" ]] || return 0
  local shipped="$ROOT/Sources/GoblinPortal/$1" copy="$TMP/clone/app/Sources/GoblinPortal/$1"
  sed "$2" "$shipped" >"$copy"
  cmp -s "$shipped" "$copy" && { echo "error: mutant for $4 no longer applies" >&2; exit 2; }
  build_and_link "$TMP/clone/app" "$TMP/mutant"
  run "$TMP/mutant" "$3"; cat "$shipped" >"$copy"; ran=$((ran + 1))
  if [[ "${5:-}" == trap && $status -gt 128 && $status -ne 142 ]] &&
    [[ "$(grep -E '^(BEGIN|  ok|  FAIL)' <<<"$out" | tail -1)" == "BEGIN $4" ]]; then
    echo "  ok   mutant caught by $4 (trapped)"; return 0
  fi
  [[ $status -le 1 ]] || { echo "error: mutant for $4 ended with $status:" >&2; tail -5 <<<"$out" >&2; exit 2; }
  if [[ $status -eq 1 ]] && grep -q "FAIL $4 " <<<"$out"; then echo "  ok   mutant caught by $4"
  else echo "  MISS mutant for $4 (exit $status): $(grep FAIL <<<"$out" | head -3)"; missed=1; fi
}
V=GoblinPortalTerminalView+Accessibility.swift; S=GoblinPortalTerminalView+AccessibilitySnapshot.swift
E=TerminalAccessibilityElement.swift; P=TerminalPane+Accessibility.swift; R=SpaceViewController+RegionFocus.swift
mutant $E 's/CGFloat(cells.rows.upperBound) \* size.height/CGFloat(cells.rows.lowerBound) * size.height/' text FRAMES
mutant $S 's/old.generation == line.generation, //' text UPDATE
mutant $S 's/ || cell.attribute.style.contains(.invisible)//' text CONCEALED
mutant $S 's/child.label == "selection"/child.label == "renamed"/' text SELECTION
mutant $S 's/return terminal.terminalLock.withLock {/return try! { (body: () throws -> (TerminalAXDocument, NSRange?, String?)) in try body() } {/' text LOCKED
mutant $S 's/var accessibilitySelectionService: SelectionService? {/& guard selectionActive else { return nil };/' text SELECTION-TOGETHER
mutant $V 's/isAccessibilityElement() -> Bool { false }/isAccessibilityElement() -> Bool { true }/' client FLOOD-SOURCE
mutant $E 's/switch coalescer.changed(at: now)/switch TerminalAXCoalescer.Action.now/' client FLOOD-RATE
mutant $E 's/screenReaderRunning: ScreenReader.shared.isRunning/screenReaderRunning: true/' client SPEAK-NO-READER
mutant $E 's/isFocusedPane: isAccessibilityFocused()/isFocusedPane: true/' client SPEAK-UNFOCUSED
mutant $E 's/NSAccessibility.unignoredAncestor(of: view)/view/' focus HIT
mutant $V 's/subview.setAccessibilityParent(textElement)//' focus HIT
mutant $R 's/list.expandItem(nil, expandChildren: true)//' focus KEY-CHANGES
mutant $R 's/|| (isHidden .*{/{/' focus KEY-COLLAPSED
mutant $V 's/guard inside else { return nil }//' focus HIT
mutant $E 's/private weak var view/private unowned var view/' focus DETACHED trap
mutant $E 's/if unanswered >= Self.unansweredLimit/if unanswered < 0/' say IDLE-STOP
mutant $P 's/if ScreenReader.shared.isRunning { view.*//' say LATE-READER
mutant $E 's/me.text(view).value/view.isTypingHidden ? "" : me.text(view).value/' say PROTECTED-READABLE
mutant $P 's/if isRunning { pane.screenReaderDidChange() }/pane.screenReaderDidChange()/; s/ScreenReader.shared.isRunning ? observeShellMarks() : nil/observeShellMarks()/' say IDLE
mutant $V 's/ \&\& mode.c_lflag \& tcflag_t(ICANON) != 0//' say "PROMPT /bin/zsh"
mutant TerminalPane+ShellExit.swift 's/announce(.shellEnded)//' say SAY-SHELL
mutant TerminalPane.swift 's/if status == .attention { announce(.needsAttention) }//' say SAY-ATTENTION
mutant $R 's/^        window.makeFirstResponder(list)//' focus KEY-SIDEBAR
mutant $R 's/of: fileTree.view)/of: fileTree.outlineView)/' focus KEY-FILTER
mutant AppMenu+Navigate.swift 's/regionItem.keyEquivalentModifierMask = .*/regionItem.keyEquivalentModifierMask = [.command]/' focus KEY-UNIQUE
[[ $ran -gt 0 ]] || { echo "error: no mutant ran" >&2; exit 2; }
[[ $missed -eq 0 ]] || exit 1
echo "all $ran mutants caught"
