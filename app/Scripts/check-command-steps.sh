#!/bin/bash
#
# Are command steps a record you can trust? Compiles the SHIPPED StepMark.swift,
# CommandStep.swift, CommandStepWording.swift and StepActivityPolicy.swift, then:
#   model  parsing, token, order, restart, limits, wording, printable text (harness.swift)
#   live   the SHIPPED shell-integration scripts in real zsh, /bin/bash 3.2 and fish on a
#          pty, their output parsed into a real CommandStepLog (shells, live, rules.swift):
#          command text, history rules, forged and replayed marks, a nested shell, token
#          kept from children and from `set -x`, hidden typing versus line editors,
#          vim and less.
#   static nothing in the step files writes to disk or UserDefaults or is Codable, and the
#          pane is wired to them.
#
# --falsify mutates COPIES of the shipped files. A mutant counts only when its declared
# case fails; one that no longer applies or does not compile exits 2.
#
# NOT COVERED: TerminalPane+Steps.swift is only compiled and grepped, not driven.
#
# EXIT: 0 pass, 1 failure or missed mutant, 2 environment. Without fish it exits 2 unless
# GATE_ALLOW_NO_FISH=1. GATE_ONLY=<case> runs one case.
#
set -uo pipefail
cd "$(dirname "$0")/.."

for tool in swiftc python3; do
    command -v "$tool" >/dev/null 2>&1 || { echo "error: $tool not found" >&2; exit 2; }
done
FISH="${GATE_FISH:-$(command -v fish || true)}"
if [[ -z "$FISH" && "${GATE_ALLOW_NO_FISH:-}" != 1 ]]; then
    echo "error: fish not found; install it or set GATE_ALLOW_NO_FISH=1" >&2; exit 2
fi

SRC=Sources/GoblinPortal
FILES=(StepMark CommandStep CommandStepWording StepActivityPolicy)
# /private/tmp, already resolved: the cases compare the shell's $PWD with this path.
WORK="$(mktemp -d /private/tmp/gpsteps.XXXXXX)" || exit 2
trap 'rm -rf "$WORK"' EXIT

prepare() {  # <dir>: copies of everything under test
    mkdir -p "$1/home" "$1/res" || return 2
    local f
    for f in "${FILES[@]}"; do cp "$SRC/$f.swift" "$1/" || return 2; done
    cp Resources/shell-integration.* "$1/res/" || return 2
    cp Scripts/check-command-steps-harness.swift "$1/main.swift" || return 2
    cp Scripts/check-command-steps-shells.swift Scripts/check-command-steps-live.swift \
        Scripts/check-command-steps-rules.swift "$1/" || return 2
}
compile() {  # <dir>
    swiftc -o "$1/run" "$1"/*.swift 2>"$1/compile.log" && return 0
    echo "error: compile failed" >&2; grep 'error:' "$1/compile.log" | head -5 >&2
    return 2
}

static_checks() {
    local bad=0 f code
    for f in "${FILES[@]}" TerminalPane+Steps; do
        code="$(grep -vE '^[[:space:]]*//' "$SRC/$f.swift")" || return 2
        if grep -nE 'UserDefaults|FileManager|\.write\(to|Codable|Encodable|NSLog|os_log|Logger\(|print\(' <<<"$code"; then
            echo "  FAIL MEMORY-ONLY $f.swift can store or log"; bad=1
        fi
    done
    if grep -nE 'stepsDiag\(.*([cC]ommand|[dD]irectory|token)' "$SRC/TerminalPane+Steps.swift"; then
        echo "  FAIL MEMORY-ONLY the diag line names step text"; bad=1
    fi
    while IFS='@' read -r f code; do
        grep -vE '^[[:space:]]*//' "$SRC/$f" | grep -qF "$code" || { echo "  FAIL WIRING $f: no '$code'"; bad=1; }
    done <<'WIRING'
TerminalPane+Launch.swift@beginSteps(environment: &env)
TerminalPane+Launch.swift@registerShellIntegration(onStepMark: onStepMark)
TerminalPane+ShellExit.swift@endSteps()
TerminalPane+Document.swift@endSteps()
ShellIntegration.swift@state.onPayload?(data)
WIRING
    # Once the process runs, SwiftTerm's io thread reads the handler without a lock.
    awk '/^ *registerShellIntegration\(/ {r=NR} /^ *view.startProcess\(/ {s=NR} END {exit !(r && s && r < s)}' \
        "$SRC/TerminalPane+Launch.swift" || { echo "  FAIL WIRING the handler is set after the launch"; bad=1; }
    [[ $bad == 0 ]] && echo "  ok   MEMORY-ONLY, WIRING"
    return $bad
}

if [[ "${1:-}" != --falsify ]]; then
    echo "static:"; static_checks; static=$?
    prepare "$WORK/a" && compile "$WORK/a" || exit 2
    "$WORK/a/run" "$WORK/a/res" "$FISH" "$WORK/a/home"; status=$?
    [[ $status == 0 || $status == 1 ]] || { echo "error: harness exit $status (hung or crashed)" >&2; exit 2; }
    exit $(( status | static ))
fi

# name @ file @ case that must fail @ old @ new
MUTANTS=(
  'token-check-removed@CommandStep.swift@TOKEN@guard mark.token == token else { return false }@'
  'stale-token-after-restart@CommandStep.swift@RESTART@guard mark.token == token else@if let token { seen.insert(token) }; guard seen.contains(mark.token) else@    private var token: String?@    private var token: String? { didSet { if let token { seen.insert(token) } } }; private var seen: Set<String> = []'
  'end-without-matching-start@CommandStep.swift@ORDER@guard mark.sequence == runningSequence else { return false }@'
  'replayed-start@CommandStep.swift@ORDER@guard mark.sequence > lastSequence else { return false }@'
  'exit-not-interrupted@CommandStep.swift@RESTART@close(.interrupted, at: date)@'
  'no-limit@CommandStep.swift@BOUNDS@guard dropped > 0 else@guard dropped > 99 else'
  'bidi-not-shown@CommandStepWording.swift@VISIBLE@if isDeceptive(scalar) {@if false {'
  'canonical-ignored@StepActivityPolicy.swift@zsh-HIDDEN-TYPING@!mode.echo, mode.canonical@!mode.echo'
  'zsh-token-exported@res/shell-integration.zsh@zsh-TOKEN-HIDDEN@    unset GOBLIN_PORTAL_STEP_TOKEN\n@'
  'bash-trace-shows-token@res/shell-integration.bash@bash-TOKEN-HIDDEN@{ set +ax; } 2>/dev/null@{ set +a; } 2>/dev/null'
  'bash-exports-helpers@res/shell-integration.bash@bash-TOKEN-HIDDEN@{ set +ax; } 2>/dev/null@{ set +x; } 2>/dev/null'
  'bash-loses-user-flags@res/shell-integration.bash@bash-USER-STATE@case $_gp_opts in *a*) set -a ;; esac@:'
  'zsh-rc-trace-shows-token@res/shell-integration.zsh@zsh-TOKEN-HIDDEN@_gp_take_token() {\n    setopt localoptions noxtrace noallexport@_gp_take_token() {\n    setopt localoptions noallexport'
  'zsh-exports-helpers@res/shell-integration.zsh@zsh-TOKEN-HIDDEN@typeset -g +x _gp_in_screen _gp_tmux_passthrough _gp_step_max@'
  'zsh-token-listed@res/shell-integration.zsh@zsh-TOKEN-HIDDEN@typeset -gH@typeset -g'
  'fish-trace-shows-token@res/shell-integration.fish@fish-TOKEN-HIDDEN@        set -l fish_trace\n        set -gu _gp_step_token@        set -gu _gp_step_token'
  'fish-trace-all-shows-token@res/shell-integration.fish@fish-TOKEN-HIDDEN@            set -l fish_trace\n            if set -q _gp_step_running@            if set -q _gp_step_running'
  'zsh-token-stays-exported@res/shell-integration.zsh@zsh-TOKEN-HIDDEN@typeset -gH +x@typeset -gH'
  'bash-token-stays-exported@res/shell-integration.bash@bash-TOKEN-HIDDEN@    unset _gp_step_token @    : '
  'zsh-pattern-read-with-our-options@res/shell-integration.zsh@zsh-HISTORY-IGNORE@        local allowed=""@        emulate -L zsh; setopt extendedglob; local allowed=""'
  'zsh-err-return-ends-hook@res/shell-integration.zsh@zsh-HISTORY-IGNORE@[[ -n "$allowed" ]] || return 0@[[ -n "$allowed" ]] || return'
  'fish-token-stays-exported@res/shell-integration.fish@fish-TOKEN-HIDDEN@set -gu _gp_step_token@set -g _gp_step_token'
  'zsh-clobbers-match@res/shell-integration.zsh@zsh-USER-STATE@local LC_ALL=C MATCH MBEGIN MEND\n    REPLY@local LC_ALL=C\n    REPLY'
  'zsh-text-clobbers-match@res/shell-integration.zsh@zsh-USER-STATE@cut="" MATCH MBEGIN MEND@cut=""'
  'zsh-nounset-abort@res/shell-integration.zsh@zsh-USER-STATE@"${TMUX:-}"@"$TMUX"'
  'zsh-no-HISTORY_IGNORE@res/shell-integration.zsh@zsh-HISTORY-IGNORE@if [[ -n "${HISTORY_IGNORE-}" ]]@if false'
  'zsh-bad-pattern-escapes@res/shell-integration.zsh@zsh-BAD-PATTERN@TRY_BLOCK_ERROR=0@:'
  'zsh-hook-ignored@res/shell-integration.zsh@zsh-ADDHISTORY-HOOK@(( ${+functions[zshaddhistory]} || ${#zshaddhistory_functions} )) && return@'
  'bash-no-HISTIGNORE@res/shell-integration.bash@bash-HISTIGNORE@[[ -n "${HISTIGNORE:-}" ]]@false'
  'bash-history-off@res/shell-integration.bash@bash-HISTORY-OFF@[[ -o history ]] || { REPLY=";gph=1"; return; }@'
  'bash-preexec-trusted@res/shell-integration.bash@bash-PREEXEC-HISTORY@|| ! -o history ]] || _gp_history_filtered; then@]]; then'
  'fish-no-should-add@res/shell-integration.fish@fish-SHOULD-ADD@functions -q fish_should_add_to_history@false'
  'fish-stop-reads-finished@res/shell-integration.fish@fish-STOPPED@test "$stopped" = "$_gp_step_stopped" -a@test 1 = 1 -a'
  'fish-fg-reads-finished@res/shell-integration.fish@fish-STOPPED@; and set -gu _gp_step_unsure 1@'
  'bash-functrace-phantom@res/shell-integration.bash@bash-USER-STATE@} == 1 && BASH@} >= 1 && BASH'
  'bash-functrace-subshell@res/shell-integration.bash@bash-USER-STATE@ && BASH_SUBSHELL == 0@'
  'bash-slow-encoder@res/shell-integration.bash@bash-COST@    for (( i = 0@    _gp_urlencode "$text"; return\n    for (( i = 0'
  'zwnj-not-shown@CommandStepWording.swift@VISIBLE@case 0x200C...0x200D where@case 0x200C, 0x200D where'
  'zsh-ignores-history-rule@res/shell-integration.zsh@zsh-WITHHELD@[[ -o histignorespace ]] && ignore_space=1@'
  'bash-ignores-history-rule@res/shell-integration.bash@bash-WITHHELD@if _gp_history_filtered && [[ "$line"@if false && [[ "$line"'
)
missed=0
for row in "${MUTANTS[@]}"; do
    IFS='@' read -r name file want old new old2 new2 <<<"$row"
    dir="$WORK/$name"; prepare "$dir" || exit 2
    python3 - "$dir/$file" "$old" "$new" "${old2:-}" "${new2:-}" <<'PY' || { echo "  STALE  $name" >&2; exit 2; }
import sys
path, *pairs = sys.argv[1:]
text = open(path).read()
for old, new in zip(pairs[::2], pairs[1::2]):
    if not old: continue
    old, new = old.replace("\\n", "\n"), new.replace("\\n", "\n")
    if text.count(old) != 1: sys.exit(3)
    text = text.replace(old, new)
open(path, "w").write(text)
PY
    compile "$dir" || { echo "  ENV    $name did not compile" >&2; exit 2; }
    out="$(GATE_ONLY="$want" "$dir/run" "$dir/res" "$FISH" "$dir/home" 2>&1)"; status=$?
    if [[ $status == 1 && "$out" == *"FAIL $want"* ]]; then echo "  caught $name -> $want"
    elif [[ $status == 0 ]]; then echo "  MISSED $name"; missed=1
    else echo "  ENV    $name exit $status"; echo "$out" | tail -5; exit 2; fi
    rm -rf "$dir"
done
echo "falsify: ${#MUTANTS[@]} run"
exit $missed
