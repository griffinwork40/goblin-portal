#!/bin/bash
#
# Does the REAL `paste(_:)` send only what the notice promised?
#
# Offscreen GUI, local only (needs a window server). Links check-paste-hold-e2e-harness.swift
# against the app's objects and drives the shipped paste and copy with a uniquely named
# pasteboard, a recorder on a real pty, a real zsh in a throwaway HOME, and the real sheet
# with synthetic key events. It never touches the user's clipboard, settings or focus.
#
# The sheet is never the key window here, so NSAlert's own default-button key is not exercised;
# Portal's handling of Return and Escape is. NOT COVERED: how the sheet looks, VoiceOver, tmux, and Full Keyboard Access.
#
# --falsify edits APFS clones of app/. A mutant counts only if its declared case fails.
# FALSIFY_ONLY="label …" runs only those.
# EXIT: 0 pass · 1 a case failed or a mutant survived · 2 environment.

set -uo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
VENDOR="$(cd "$ROOT/../vendor" && pwd)" || { echo "error: vendor/ missing" >&2; exit 2; }
command -v swiftc >/dev/null 2>&1 || { echo "error: swiftc not found" >&2; exit 2; }
TMP="$(mktemp -d)" || exit 2
trap 'rm -rf "$TMP"' EXIT
BFLAGS=(); swift build --help 2>&1 | grep -q -- '--build-system' && BFLAGS=(--build-system swiftbuild)

build() { # app-dir output
  local products="$1/.build/out/Products/Debug" objects
  (cd "$1" && swift build "${BFLAGS[@]}") >"$TMP/log" 2>&1 || { grep error: "$TMP/log" | head -5 >&2; return 1; }
  objects="$(find "$1/.build/out/Intermediates.noindex" -type d \
    -path '*/Debug/GoblinPortal-p.build/Objects-normal/*' -print -quit 2>/dev/null)"
  [[ -f "$objects/PasteGuard.o" && -f "$products/SwiftTerm.o" ]] || { echo "error: objects missing" >&2; return 1; }
  # shellcheck disable=SC2046
  swiftc -o "$2" "$ROOT/Scripts/check-paste-hold-e2e-harness.swift" -I "$objects" -I "$products" \
    -I "$products/include" -L "$products" $(ls "$objects"/*.o | grep -v '/main\.o$') "$products/SwiftTerm.o" \
    -framework AppKit 2>"$TMP/log" || { grep error: "$TMP/log" | head -5 >&2; return 1; }
}
run() { # binary
  local home; home="$(mktemp -d "$TMP/home.XXXX")"
  : >"$home/.zshrc"
  HOME="$home" CFFIXED_USER_HOME="$home" ZDOTDIR="$home" GATE_WORK="$home" "$1" 2>&1
}

build "$ROOT" "$TMP/real" || exit 2
status=0; out="$(run "$TMP/real")" || status=$?
echo "$out"
grep -q 'e2e case' <<<"$out" || { echo "error: harness did not finish ($status)" >&2; exit 2; }
[[ $status -eq 0 ]] || exit 1
[[ "${1:-}" == "--falsify" ]] || exit 0

survived=0 ran=0
mutant() { # label file case old new
  [[ -z "${FALSIFY_ONLY:-}" || " $FALSIFY_ONLY " == *" $1 "* ]] || return 0
  ran=1
  local dir="$TMP/$1" status=0 out
  mkdir -p "$dir"
  cp -cR "$ROOT" "$dir/app" && ln -s "$VENDOR" "$dir/vendor" || exit 2
  OLD="$4" NEW="$5" python3 - "$dir/app/Sources/GoblinPortal/$2.swift" <<'PY' || { echo "  $1: no longer applies" >&2; exit 2; }
import os, sys
path = sys.argv[1]; text = open(path).read(); old = os.environ["OLD"]
if text.count(old) != 1: sys.exit(1)
open(path, "w").write(text.replace(old, os.environ["NEW"]))
PY
  build "$dir/app" "$dir/run" || { echo "  $1: does not compile" >&2; exit 2; }
  out="$(run "$dir/run")" || status=$?
  if [[ $status -eq 1 ]] && grep -q "FAIL $3" <<<"$out"; then echo "  caught  $1 ($3)"
  else echo "  MISSED  $1: exit $status, $3 did not fail"; survived=1; fi
  rm -rf "$dir"
}
echo "==> falsification"
mutant paste-unguarded GoblinPortalTerminalView E3 'PasteGuard.paste(into: self)' 'super.paste(sender as Any)'
mutant newline-strip-removed PasteText E3 'while let last = s.last, last == "\n"' 'while false, let last = s.last, last == "\n"'
mutant no-second-look PasteGuard E11 'if Front(view) == front { return' 'if true { return'
mutant brief-change-refused PasteGuard E17 'retries: 3' 'retries: 0'
mutant window-not-checked PasteGuard E15 'a.shell == b.shell && a.window === b.window' 'a.shell == b.shell'
mutant answer-reused PasteGuard E13 'pending = nil' ''
mutant tab-sent PasteText S6 '} else if v == 0x09, !keepingTabs {' '} else if false {'
mutant late-write-trusted PasteGuard C3 'wasOwn && isOwnCopy(board) ?' 'wasOwn ?'
mutant exited-shell-asked PasteGuard S7 'guard let process = view.process, process.running, process.shellPid > 0,' 'guard let process = view.process, true ||'
mutant paste-behind-sheet PasteGuard K10 'guard view.window?.attachedSheet == nil, let session' 'guard let session'
mutant return-pastes PasteDialog K2 'notice.returnInserts ? alert.buttons.first : cancel' 'alert.buttons.last'
mutant command-return-unhandled PasteDialog K11 'if flags == .command, isReturn, let insertButton {' 'if false, isReturn, let insertButton {'
mutant default-button-left-to-appkit PasteDialog K14 'window?.defaultButtonCell = cell' '_ = cell'
mutant text-not-at-start PasteDialog K13 'timeIntervalSince(openedAt) < 1' 'timeIntervalSince(openedAt) < 0'
mutant copy-not-recorded PasteGuard C1 '(board.name, count) : nil' 'nil : nil'
[[ $ran -eq 1 ]] || { echo "error: no mutant ran" >&2; exit 2; }
exit $survived
