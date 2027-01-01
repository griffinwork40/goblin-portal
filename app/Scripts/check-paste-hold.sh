#!/bin/bash
#
# Does Portal notice the few risky one-line shapes, stay quiet for everyday text, and only
# ever offer text that cannot run by itself?
#
# Compiles the SHIPPED Foundation-only paste files with check-paste-hold-harness.swift. No
# window, no clipboard, no pty. The dialog, the clipboard tracking and the bytes that reach a
# real pty are check-paste-hold-e2e.sh (local only).
#
# WHAT A PASS DOES NOT MEAN. These are a few known shapes. A command that matches none of
# them can still do harm; no list of cases here changes that.
#
# --falsify breaks COPIES of the shipped files. A mutant counts only if its declared case
# fails; one that no longer applies or compiles exits 2.
#
# FALSIFY_ONLY="label …" runs only those.
# EXIT: 0 pass · 1 a case failed or a mutant survived · 2 environment.

set -uo pipefail
cd "$(dirname "$0")/.."
SRC="Sources/GoblinPortal"
FILES=(PasteText PasteScripts PasteAddress PasteCommandParser PasteCommandShapes PasteDownloads PasteRiskPolicy PasteDecision
       PasteGuardPolicy ForegroundProcess)
HARNESS="Scripts/check-paste-hold-harness.swift"

command -v swiftc >/dev/null 2>&1 || { echo "error: swiftc not found" >&2; exit 2; }
TMP="$(mktemp -d)" || exit 2
trap 'rm -rf "$TMP"' EXIT

build() { # dir
  cp "$HARNESS" "$1/main.swift" || return 1
  local list=() f
  for f in "${FILES[@]}"; do list+=("$1/$f.swift"); done
  swiftc -O -o "$1/run" "${list[@]}" "$1/main.swift" 2>"$1/log"
}
copy() { # dir
  mkdir -p "$1"
  local f
  for f in "${FILES[@]}"; do cp "$SRC/$f.swift" "$1/" || { echo "error: $f.swift missing" >&2; exit 2; }; done
}

copy "$TMP/real"
if ! build "$TMP/real"; then
  echo "error: would not compile. If this names AppKit, a policy file is no longer Foundation-only." >&2
  grep error "$TMP/real/log" | head >&2; exit 2
fi
status=0; out="$("$TMP/real/run" 2>&1)" || status=$?
grep -v '^  ok' <<<"$out"
[[ $status -eq 0 ]] || { [[ $status -eq 1 ]] && exit 1; echo "error: harness died ($status)" >&2; exit 2; }
[[ "${1:-}" == "--falsify" ]] || exit 0

survived=0 ran=0
mutant() { # label file case old new
  [[ -z "${FALSIFY_ONLY:-}" || " $FALSIFY_ONLY " == *" $1 "* ]] || return 0
  ran=1
  local dir="$TMP/$1" status=0 out
  copy "$dir"
  OLD="$4" NEW="$5" python3 - "$dir/$2.swift" <<'PY' || { echo "  $1: no longer applies" >&2; exit 2; }
import os, sys
path = sys.argv[1]; text = open(path).read(); old = os.environ["OLD"]
if text.count(old) != 1: sys.exit(1)
open(path, "w").write(text.replace(old, os.environ["NEW"]))
PY
  build "$dir" || { echo "  $1: does not compile" >&2; grep error "$dir/log" | head -3 >&2; exit 2; }
  out="$("$dir/run" 2>&1)" || status=$?
  if [[ $status -eq 1 ]] && grep -q "FAIL $3" <<<"$out"; then echo "  caught  $1 ($3)"
  else echo "  MISSED  $1: exit $status, $3 did not fail"; survived=1; fi
}
echo "==> falsification"
mutant newline-strip-removed PasteText P1 'while let last = s.last, last == "\n"' 'while false, let last = s.last, last == "\n"'
mutant escape-passes PasteText P2 '} else if kind(source, i) != .plain {' '} else if kind(source, i) != .plain, v != 0x1B {'
mutant inner-newline-passes PasteText P4 'guard !s.contains("'"'"'"), let joined = joinContinuations(s) else { return (result, lines) }' 'let joined = joinContinuations(s) ?? s'
mutant curl-pipe-removed PasteRiskPolicy R1 'if call.runsInput || codeFromXargs || (usesXargs && !call.code.isEmpty) { ran.add(input) }' ''
mutant outside-rule-inverted PasteDecision D1 'guard source == .outside, target.isShell else {' 'guard source != .outside, target.isShell else {'
mutant first-at-sign PasteAddress H1 'authority.lastIndex(of: "@")' 'authority.firstIndex(of: "@")'
mutant return-pastes PasteDecision W2 'let returnInserts = facts.isEmpty && (!hasBreaks || delivery == .oneBlock)' 'let returnInserts = true'
mutant emoji-joiner-flagged PasteText B1 'case 0x200C, 0x200D: return isJoining(s, index) ? .plain : .hidden' 'case 0x200C, 0x200D: return .hidden'
mutant comment-read-as-script PasteCommandShapes R6 'if word.startsComment { return result }' ''
mutant proxy-variable-ignored PasteRiskPolicy H4 'rerouted = true }' 'rerouted = false }'
mutant unknown-option-trusted PasteDownloads H4 '} else if !options.plain.contains(option), !option.hasPrefix("no-") {' '} else if false {'
mutant option-value-as-site PasteDownloads H5 'noproxy oauth2-bearer' 'oauth2-bearer'
mutant heredoc-not-lifted PasteCommandParser R8 'if let skip = hereSkip, skip.at == i { i = lines.end(skip.line) } else { i += 1 }' 'i += 1'
mutant tmux-mode-trusted PasteDecision W8 'self = !target.ownsMode ? .unknown : bracketed' 'self = bracketed'
mutant tab-kept PasteText P8 '} else if v == 0x09, !keepingTabs {' '} else if false {'
mutant odd-break-deleted PasteText P8 '} else if isOddBreak(v) {' '} else if false {'
mutant direction-mark-flagged PasteText B1 'return isDirectionMark(s, index) ? .plain : .reordering' 'return .reordering'
mutant direction-mark-always-kept PasteText R5 'return isDirectionMark(s, index) ? .plain : .reordering' 'return .plain'
mutant word-break-flagged PasteText B1 'return isWordBreak(s, index) ? .plain : .hidden' 'return .hidden'
mutant xargs-code-missed PasteRiskPolicy R1 'call.runsInput || codeFromXargs ||' 'call.runsInput ||'
mutant selector-kept PasteText P8 'return isVariation(s, index) ? .plain : .hidden' 'return .plain'
mutant long-text-undisclosed PasteDecision W9 '? [onlyFirstPart] : []' '? [] : []'
mutant words-followed-twice PasteRiskPolicy T3 'texts.append(value)' 'texts.append(value); _ = contents(word)'
[[ $ran -eq 1 ]] || { echo "error: no mutant ran" >&2; exit 2; }
exit $survived
