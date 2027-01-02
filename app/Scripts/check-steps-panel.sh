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
# FALSIFY_ONLY="name name" runs some of them.
# STEPS_PICTURES=<dir> also saves PNGs there.
#
# NOT COVERED: VoiceOver itself, a key window, how it looks (see the PNGs), a fish pane
# (its marks are in check-command-steps.sh).
#
# EXIT: 0 pass, 1 failure or missed mutant, 2 environment.
#
set -uo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
command -v swiftc >/dev/null 2>&1 || { echo "error: swiftc not found" >&2; exit 2; }
BFLAGS=(); swift build --help 2>&1 | grep -q -- '--build-system' && BFLAGS=(--build-system swiftbuild)
TMP="$(mktemp -d)" || exit 2
# The harness's own defaults domain is its process name, never the app's. cfprefsd leaves an
# empty file behind in the real home after a delete, so that one file goes too.
trap 'rm -rf "$TMP"; defaults delete check-steps-panel >/dev/null 2>&1; rm -f "$HOME/Library/Preferences/check-steps-panel.plist"' EXIT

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
    swiftc -o "$dir/check-steps-panel" "$dir/main.swift" "$ROOT/Scripts/check-steps-panel-prompt.swift" -I "$objects" -I "$products" -I "$products/include" \
        -L "$products" $(ls "$objects"/*.o | grep -v '/main\.o$') "$products/SwiftTerm.o" \
        -framework AppKit 2>"$TMP/$label.log" || {
        echo "error: harness did not compile for $label" >&2; grep error: "$TMP/$label.log" | head -5 >&2; return 2; }
    printf '%s\n' "PROMPT='ready%% '" 'setopt hist_ignore_space' | tee "$dir/without/.zshrc" >"$dir/with/.zshrc"
    cat >>"$dir/with/.zshrc" <<RC
source "$app/Resources/shell-integration.zsh"
run-program() { sleep 3 }
zle -N run-program; bindkey '^X' run-program
capture-program() { local x=\$(sleep 3) }
zle -N capture-program; bindkey '^B' capture-program
if [[ -e ~/ask ]]; then read -s -k 'x?Startup: '; print "startup=[\$x]"; fi
RC
    printf '%s\n' "PS1='ready% '" "source \"$app/Resources/shell-integration.bash\"" \
        'if [[ -e ~/ask ]]; then read -s -p "Startup: " x; echo "startup=[$x]"; fi' >"$dir/with/.bash_profile"
    printf '%s\n' '#!/bin/bash' 'read -s -p "Password: " x' 'printf "got=[%s]\n" "$x"' >"$dir/with/ask.sh"
    chmod +x "$dir/with/ask.sh"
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
  'listener-left-behind@StepsPanelController@ONE-LISTENER@        listen(false)\n@'
  'wrong-pane@SpaceViewController+StepsPanel@FOLLOWS-SPLIT@if let focused = visible.first(where: { isDescendant(responder, of: $0.documentView) }) { return focused }@'
  'on-by-default@SpaceViewController+StepsPanel@OFF-BY-DEFAULT@UserDefaults.standard.bool(forKey: key)@UserDefaults.standard.object(forKey: key) as? Bool ?? true'
  'insert-without-asking@StepsPanelController+Actions@BUSY-REFUSED@, evidence.isWaiting else@ else'
  'whole-line-mode-ignored@StepsPromptPolicy@BASH-STARTUP@let mode, !mode.canonical, !mode.echo else@mode != nil else'
  'one-key-question@StepsPromptPolicy@STARTUP-FILE@return bracketedPaste || !["zsh", "fish"].contains(shell)@return true'
  'any-shell-in-front@StepsPromptPolicy@PASSWORD@guardAllows, shellInFront, shellIsAlone,\n              let mode, !mode.canonical, !mode.echo else@guardAllows, mode != nil else'
  'guard-not-asked@StepsPanelController+Actions@GUARD@TerminalActionGuard.production.validates(host: self)@true'
  'key-binding-ignored@StepsPanelController+Actions@KEY-BINDING-CAPTURED@?.count == 1@ != nil'
  'held-row-stale@StepsPanelAccessibility@ACCESSIBLE-HELD@var row: Int? { table?.rowOfStep?(step) }@lazy var row: Int? = table?.rowOfStep?(step)'
  'always-waiting@StepsPanelController@PASSWORD@waiting: evidence.isWaiting@waiting: !evidence.stepRunning'
  'exec-not-noticed@StepsPanelController@EXEC@{ evidence.stepRunning && evidence.lineEditorIsReading }@{ false }'
  'clock-never-stops@StepsPanelController@CLOCK-STOPS@            clock?.invalidate()\n@'
  'hidden-keeps-working@StepsPanelController@HIDDEN-SLEEPS@let live = placement != .none && view.window?.isVisible == true@let live = true'
  'selection-jumps@StepsPanelController@NEWEST-STAYS-CHOSEN@        pinned = selectedStep?.id\n        refreshActions()@        pinned = view.table.selectedRow > 0 ? selectedStep?.id : nil\n        refreshActions()'
  'escape-switches-tab@SpaceViewController+StepsPanel@BACK-TO-FILE@        if let last = panel.lastOutside, last.window@        if let pane = panel.pane { bringForward(pane); return }\n        if let last = panel.lastOutside, last.window'
  'list-squeezed@StepsPanelView@LIST-HEIGHT 1100x215@{ 64 * style.textScale }@{ 0 }'
  'system-rows@StepsPanelControls@ACCESSIBLE-ROWS@    override func accessibilityChildren() -> [Any]? { rowElements() }\n@'
  'icon-announced@StepsPanelControls@ACCESSIBLE-ONCE@    override func isAccessibilityElement() -> Bool { false }@    override func isAccessibilityElement() -> Bool { true }\n    override func accessibilityRole() -> NSAccessibility.Role? { .image }'
  'spoken-name-cut@StepsPanelPolicy@ACCESSIBLE-ROWS@title(step, whole: true)@title(step)'
  'keyboard-trap@StepsPanelController+Actions@KEYBOARD-OUT@guard stops.indices.contains(index) else { returnFocus?(); break }@guard stops.indices.contains(index) else { break }'
  'clock-never-repaints@StepsPanelController@RUNNING@self.syncPresentation(); self.showState() }@self.syncPresentation() }'
  'not-closed-with-window@SpaceViewController+Closing@CLOCK-STOPS@        closeStepsPanel()@        _ = stepsPanel'
)
mkdir -p "$TMP/clone"
cp -cR "$ROOT" "$TMP/clone/app" 2>/dev/null || cp -R "$ROOT" "$TMP/clone/app"
ln -s "$(cd "$ROOT/../vendor" && pwd)" "$TMP/clone/vendor"
missed=0; ran=0
for row in "${MUTANTS[@]}"; do
    IFS='@' read -r name file want old new <<<"$row"
    [[ -z "${FALSIFY_ONLY:-}" || " $FALSIFY_ONLY " == *" $name "* ]] || continue
    ran=$((ran + 1))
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
echo "falsify: $ran of ${#MUTANTS[@]} run"
[[ $ran -gt 0 ]] || exit 2
exit $missed
