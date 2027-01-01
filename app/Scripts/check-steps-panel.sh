#!/bin/bash
#
# Does the Steps panel show the right pane's steps, and only when asked to? Drives the
# shipped app code: a real Space window far off screen, real TerminalPanes, and a real zsh
# whose HOME is a temporary folder (never the user's rc files or history). This is also
# what drives TerminalPane+Steps.swift end to end. Wording, placement and contrast are in
# check-steps-panel-policy.sh. LOCAL ONLY: needs a window server.
#
# --falsify applies each mutant to an APFS clone of app/ and rebuilds it there. A mutant
# counts only when its declared case fails; stale, unbuildable or crashed is exit 2.
# STEPS_PICTURES=<dir> also saves PNGs there.
#
# NOT COVERED: VoiceOver itself, a key window, how it looks (see the PNGs), bash and fish
# panes (their marks are in check-command-steps.sh).
#
# EXIT: 0 pass, 1 failure or missed mutant, 2 environment.
#
set -uo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
command -v swiftc >/dev/null 2>&1 || { echo "error: swiftc not found" >&2; exit 2; }
BFLAGS=(); swift build --help 2>&1 | grep -q -- '--build-system' && BFLAGS=(--build-system swiftbuild)
TMP="$(mktemp -d)" || exit 2
# The harness's own defaults domain is its process name, never the app's.
trap 'rm -rf "$TMP"; defaults delete check-steps-panel >/dev/null 2>&1' EXIT

build_and_run() {  # <app dir> <label>: output in $TMP/<label>.out; returns the harness's exit code
    local app="$1" label="$2" products="$1/.build/out/Products/Debug" objects dir="$TMP/$2.home"
    (cd "$app" && swift build "${BFLAGS[@]}" >"$TMP/$label.log" 2>&1) || {
        echo "error: swift build failed for $label" >&2; grep error: "$TMP/$label.log" | head -5 >&2; return 2; }
    objects="$(find "$app/.build/out/Intermediates.noindex" -type d \
        -path '*/Debug/GoblinPortal-p.build/Objects-normal/*' -print -quit 2>/dev/null)"
    [[ -n "$objects" && -e "$products/SwiftTerm.o" ]] || { echo "error: no objects for $label" >&2; return 2; }
    mkdir -p "$dir/with" "$dir/without"
    cp "$ROOT/Scripts/check-steps-panel-harness.swift" "$dir/main.swift"
    # shellcheck disable=SC2046
    swiftc -o "$dir/check-steps-panel" "$dir/main.swift" -I "$objects" -I "$products" -I "$products/include" \
        -L "$products" $(ls "$objects"/*.o | grep -v '/main\.o$') "$products/SwiftTerm.o" \
        -framework AppKit 2>"$TMP/$label.log" || {
        echo "error: harness did not compile for $label" >&2; grep error: "$TMP/$label.log" | head -5 >&2; return 2; }
    printf '%s\n' "PROMPT='ready%% '" 'setopt hist_ignore_space' | tee "$dir/without/.zshrc" >"$dir/with/.zshrc"
    printf 'source "%s"\n' "$app/Resources/shell-integration.zsh" >>"$dir/with/.zshrc"
    HOME="$dir/with" CFFIXED_USER_HOME="$dir/with" "$dir/check-steps-panel" \
        "$dir/with" "$dir/without" ${STEPS_PICTURES:+"$STEPS_PICTURES"} >"$TMP/$label.out" 2>"$TMP/$label.err"
}

if [[ "${1:-}" != --falsify ]]; then
    build_and_run "$ROOT" shipped; status=$?
    cat "$TMP/shipped.out" 2>/dev/null
    [[ $status == 0 || $status == 1 ]] || { tail -5 "$TMP/shipped.err" >&2; echo "error: exit $status" >&2; exit 2; }
    exit $status
fi

# name @ file @ case that must fail @ old @ new
MUTANTS=(
  'insert-also-sends-return@StepsPanelPolicy@NOT-RUN@"\u{1B}[201~" : text@"\u{1B}[201~\r" : text + "\r"'
  'listener-left-behind@StepsPanelController@ONE-LISTENER@            pane.steps.log.onChange = nil\n@'
  'wrong-pane@SpaceViewController+StepsPanel@FOLLOWS-SPLIT@if let focused = visible.first(where: { isDescendant(responder, of: $0.documentView) }) { return focused }@'
  'on-by-default@SpaceViewController+StepsPanel@OFF-BY-DEFAULT@UserDefaults.standard.bool(forKey: key)@UserDefaults.standard.object(forKey: key) as? Bool ?? true'
  'types-into-password@StepsPanelController@BUSY-REFUSED@pane.steps.log.runningStep == nil, @'
  'clock-never-stops@StepsPanelController@CLOCK-STOPS@            clock?.invalidate()\n            clock = nil\n@'
  'keyboard-trap@StepsPanelController@KEYBOARD-OUT@guard stops.indices.contains(index) else { leave(); break }@guard stops.indices.contains(index) else { break }'
  'not-closed-with-window@SpaceViewController+Closing@WINDOW-CLOSE@        closeStepsPanel()@        _ = stepsPanel'
)
mkdir -p "$TMP/clone"
cp -cR "$ROOT" "$TMP/clone/app" 2>/dev/null || cp -R "$ROOT" "$TMP/clone/app"
ln -s "$(cd "$ROOT/../vendor" && pwd)" "$TMP/clone/vendor"
missed=0
for row in "${MUTANTS[@]}"; do
    IFS='@' read -r name file want old new <<<"$row"
    target="$TMP/clone/app/Sources/GoblinPortal/$file.swift"
    python3 - "$target" "$old" "$new" <<'PY' || { echo "  STALE  $name" >&2; exit 2; }
import sys
path, old, new = sys.argv[1:]
old, new = old.replace("\\n", "\n"), new.replace("\\n", "\n")
text = open(path).read()
if text.count(old) != 1: sys.exit(3)
open(path, "w").write(text.replace(old, new))
PY
    build_and_run "$TMP/clone/app" "$name"; status=$?
    cp "$ROOT/Sources/GoblinPortal/$file.swift" "$target"
    if [[ $status == 1 ]] && grep -q "FAIL $want:" "$TMP/$name.out"; then echo "  caught $name -> $want"
    elif [[ $status == 0 || $status == 1 ]]; then
        echo "  MISSED $name: $(grep FAIL "$TMP/$name.out")"; missed=1
    else echo "  ENV    $name exit $status" >&2; tail -3 "$TMP/$name.out" "$TMP/$name.err" >&2; exit 2; fi
done
echo "falsify: ${#MUTANTS[@]} run"
exit $missed
