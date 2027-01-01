# shell-integration.bash — Goblin Portal terminal shell integration for bash.
#
# The bash twin of shell-integration.zsh: same sequences, same meaning.
#   OSC 7  — the shell's directory on every prompt (the sidebar's fallback when the
#            kernel cwd cannot be read, and the "remote: host" note over ssh).
#   OSC 133 A/C/D — prompt start, command start, command end with its exit status,
#            which drive the tab's status dot and long-command notifications.
#
# How to install — add as the LAST line of ~/.bashrc (and ~/.bash_profile, if your
# login shell reads only that; macOS Terminal-style login shells do):
#
#     [[ -n "$GOBLIN_PORTAL_INTEGRATION_BASH" ]] && source "$GOBLIN_PORTAL_INTEGRATION_BASH"
#
# Last, because it prepends to PROMPT_COMMAND to capture the command's exit status
# before anything else can overwrite $?, and appends a marker that must run after
# everything else in PROMPT_COMMAND (see _gp_prompt_ready).
#
# Works on macOS's /bin/bash (3.2.57) and on bash 4/5 — nothing here needs a newer
# bash, and check-shell-scripts.sh drives /bin/bash for real.
#
# Command start (OSC 133 C) needs a DEBUG trap, which bash has only one of:
#   - bash-preexec loaded (starship, atuin, ...): we register through its
#     precmd_functions / preexec_functions arrays and leave the trap to it.
#   - no DEBUG trap set: we install our own.
#   - someone else's DEBUG trap: we do NOT replace it. You still get OSC 7 and the
#     prompt marker; command status (C/D) is skipped rather than breaking their trap.
#
# Known gap (shared with bash-preexec): bash fires no DEBUG trap for a line that is
# ONLY a subshell, e.g. `(make)`, so that line reports no C/D. `make` or `{ make; }` do.

# Zellij note (issue #207): this script stays SILENT inside zellij
# (TERM_PROGRAM=zellij) intentionally — no DCS Ptmux passthrough is needed:
#   • OSC 133 A/C/D: supported natively by zellij ≥ 0.45.0 (PR #5460); zellij
#     parses and uses the markers itself, so the outer terminal (Goblin Portal)
#     receives them through zellij's own rendering.
#   • OSC 7: zellij main (PR #4867, post-0.45.1) forwards the focused pane's
#     working directory to the parent terminal automatically on every render.
# Unlike tmux (which uses DCS Ptmux passthrough), zellij intercepts and
# re-emits these sequences natively — the shell script has nothing to wrap.
# Detection: $ZELLIJ env var is set by zellij since v0.5.1 (2021-04-23).
[[ "$TERM_PROGRAM" == "GoblinPortal" ]] || return 0
[[ $- == *i* ]] || return 0
# Sourcing twice would prepend twice and emit every sequence twice.
[[ -n "${_gp_installed:-}" ]] && return 0

# Turn `set -x` and `set -a` off around our own code, so it can neither print the step
# token nor export our variables and functions to children. Calls never nest.
_gp_quiet() {
    local flags=$-
    { set +ax; } 2>/dev/null
    _gp_opts="$flags"
}
_gp_unquiet() {
    case $_gp_opts in *a*) set -a ;; esac
    case $_gp_opts in *x*) set -x ;; esac
}
_gp_quiet  # until the end of this file, where it is undone
export -nf _gp_quiet _gp_unquiet  # defined before `set -a` was off
_gp_installed=1

# ── multiplexer passthrough ───────────────────────────────────────────────────

# GNU screen: wrap OSC sequences in a DCS passthrough envelope so they reach
# the outer terminal rather than being consumed by screen's VT100 emulator.
#
# Detection: $STY is set by screen (it holds the session socket name).
# We also check $TERM in case $STY was cleared by a login shell.
#
# Format: ESC P <inner-sequence> ESC \
#   where <inner-sequence> is the OSC verbatim (ESC ] ... BEL).
# Unlike tmux, screen uses raw DCS with no "tmux;" prefix; the inner ESC does
# NOT need to be doubled.
#
# Limitation: screen's DCS passthrough is best-effort. Some older screen builds
# (pre-4.x) silently drop unrecognised DCS sequences. No special .screenrc
# setting is required for basic DCS forwarding in screen 4.6+.
#
# Cache result at source time — $STY and $TERM don't change mid-session.
_gp_in_screen=0
if [[ -n "${STY:-}" || "${TERM:-}" == screen* ]]; then
    _gp_in_screen=1
fi

# ── helpers ──────────────────────────────────────────────────────────────────



# ── tmux DCS passthrough detection ───────────────────────────────────────────
#
# When $TMUX is set and the session has `allow-passthrough on`, OSC sequences
# must be wrapped in a DCS Ptmux envelope so the outer terminal (Goblin Portal)
# receives them. Without wrapping, tmux consumes OSC sequences silently.
#
# Detection runs ONCE at shell startup (result cached in _gp_tmux_passthrough).
# `tmux show -gqv allow-passthrough` returns "on" or "all" (tmux 3.3a+) when
# passthrough is enabled, and empty string or "off" otherwise. On tmux < 3.2
# the flag does not exist and the command returns empty — same code path as
# "off", so we safely fall through to the existing silent behaviour.
#
# ATTRIBUTION CAVEAT: tmux delivers passthrough sequences from ANY pane to the
# outer terminal without pane attribution. Two panes cd-ing simultaneously can
# cross-contaminate each other's OSC 7 reports. The 750 ms poll in
# TmuxDirectory.swift remains the attribution-correct backstop; passthrough is
# an instant supplement, not a replacement.

_gp_tmux_passthrough=0
if [[ -n "${TMUX:-}" ]]; then
    _gp_pt=$(tmux show -gqv allow-passthrough 2>/dev/null)
    if [[ "$_gp_pt" == "on" || "$_gp_pt" == "all" ]]; then
        _gp_tmux_passthrough=1
    fi
    unset _gp_pt
fi

# ── helpers ──────────────────────────────────────────────────────────────────

# Emit an OSC sequence. When tmux passthrough is enabled, wraps the sequence in
# a DCS Ptmux envelope so the outer terminal receives it:
#   ESC P tmux ; ESC <payload-with-doubled-ESCs> ESC \
# The inner OSC uses ST (ESC \) not BEL as its terminator — BEL inside a DCS
# string is not valid. Every ESC byte in the payload is doubled so tmux can
# identify the terminating ESC \ unambiguously. Without passthrough, emits a
# plain OSC with BEL terminator.
#
# bash 3.2 note: ${var//pattern/repl} with a literal ESC works when the ESC is
# embedded via $'...' — no external tools needed, and `printf -v` keeps this
# free of subshells.

_gp_osc() {
    if [[ "$_gp_in_screen" == "1" ]]; then
        # ESC P  OSC-payload  ESC \
        printf '\033P\033]%s\a\033\\' "$1"
    elif [[ "$_gp_tmux_passthrough" == "1" ]]; then
        local payload="${1//$'\033'/$'\033\033'}"
        printf '\033Ptmux;\033\033]%s\033\\\033\\' "$payload"
    else
        printf '\033]%s\a' "$1"
    fi
}

# RFC 3986 percent-encode a path over UTF-8 BYTES — the same walk as the zsh script.
# `local LC_ALL=C` makes ${string:$i:1} one octet, so café → caf%C3%A9; without it
# bash 3.2 under a UTF-8 locale hands printf a code point and writes %E9 (the gate's
# multibyte case falsifies exactly that).
#
# The `& 255` is load-bearing on bash 3.2: its printf reads "'<byte>" as a SIGNED
# char, so 0xC3 comes back as -61 and '%02X' prints %FFFFFFFFFFFFFFC3 (observed on
# /bin/bash 3.2.57). `printf -v` (bash 3.1+) keeps the walk free of subshells.
#
# The result comes back in $REPLY, not on stdout: that saves the fork `$(...)` cost at
# every prompt, which pays for the one _gp_history_line needs. Safe runs are copied
# whole, so the cost follows the number of encoded bytes.
_gp_urlencode() {
    local LC_ALL=C
    local rest="$1" run code hex
    REPLY=""
    while [[ -n "$rest" ]]; do
        run="${rest%%[!a-zA-Z0-9_.~/-]*}"
        REPLY+="$run"
        rest="${rest:${#run}}"
        [[ -n "$rest" ]] || break
        printf -v code '%d' "'$rest"
        printf -v hex '%%%02X' $(( code & 255 ))
        REPLY+="$hex"
        rest="${rest:1}"
    done
}

# ── command steps ─────────────────────────────────────────────────────────────
#
# Any program's output can contain OSC 133, so a C or D on its own proves nothing. The
# app hands each shell launch a random token; C and D carry it with a per-command
# number, and only marks with both become entries in the pane's step list.
# Threat model, and what a program running as you could still see: StepMark.swift.
#
# The env variable is removed so children do not inherit it, and a second `source`
# (when it is already gone) keeps the token and the count from the first.
if [[ -n "${GOBLIN_PORTAL_STEP_TOKEN:-}" ]]; then
    unset _gp_step_token  # one inherited from the environment would stay exported
    _gp_step_token="$GOBLIN_PORTAL_STEP_TOKEN"
fi
unset GOBLIN_PORTAL_STEP_TOKEN

# Longest command text sent, in bytes before encoding. Less than zsh's 2048 because bash
# 3.2 is slower at encoding it, which the user waits for at Return (see _gp_step_cut).
_gp_step_max=1024

# Put the directory's encoding in _gp_pwd_encoded, redoing it only when $PWD changed.
_gp_encode_pwd() {
    [[ "$PWD" == "${_gp_pwd_raw:-}" ]] && return
    local REPLY
    _gp_urlencode "$PWD"
    _gp_pwd_raw="$PWD"
    _gp_pwd_encoded="$REPLY"
}

# The newest history entry, number included, in $REPLY. BASH_COMMAND holds only the
# first simple command of a line, so history is the one place bash 3.2 keeps the whole
# line. `history` only prints, hence the fork (about 0.75 ms on /bin/bash 3.2).
_gp_history_line() {
    REPLY="$(HISTTIMEFORMAT='' builtin history 1 2>/dev/null)"
}

# Can bash be keeping some lines out of history?
_gp_history_filtered() {
    case "${HISTCONTROL:-}" in *ignorespace*|*ignoreboth*) return 0 ;; esac
    [[ -n "${HISTIGNORE:-}" ]]
}

# Set $REPLY to the text fields, or to gph=1 when the line was kept out of history.
# From the DEBUG trap there is no argument: the line is the newest history entry, unless
# that entry has not changed since the prompt, which means bash did not record this line.
# (Under ignoreboth a plain repeat looks the same and loses its text too.)
# From bash-preexec, $1 is ITS reading of the newest history entry, so for a line kept out
# of history it is the PREVIOUS command. bash-preexec strips ignorespace from HISTCONTROL,
# and a leading space is always honoured there; with history off, HISTIGNORE set or
# ignorespace put back, admission cannot be shown and no text is sent.
_gp_step_text() {
    local line cut=""
    if (( $# )); then
        line="$1"
        if [[ "$line" == ' '* || ! -o history ]] || _gp_history_filtered; then
            REPLY=";gph=1"; return
        fi
    else
        [[ -o history ]] || { REPLY=";gph=1"; return; }
        _gp_history_line
        line="$REPLY"
        if _gp_history_filtered && [[ "$line" == "${_gp_history_before-$line}" ]]; then
            REPLY=";gph=1"; return
        fi
        # "  12  cmd": blanks, number, a '*' or blank, a blank, then the line verbatim.
        line="${line#"${line%%[0-9]*}"}"
        line="${line#"${line%%[!0-9]*}"}"
        line="${line:2}"
    fi
    [[ -n "$line" ]] || { REPLY=";gph=1"; return; }  # HISTSIZE=0 keeps nothing
    _gp_step_cut "$line"
    REPLY=";gpc=${REPLY}${cut}"
}

# Encode at most _gp_step_max BYTES of $1; sets the caller's `cut` when it shortened it.
#
# This runs at Return, and _gp_urlencode's walk took 50 to 90 ms for 2 KB on bash 3.2. So:
# printable ASCII goes as it is, except '%' and the separator ';', and a group of 8 bytes
# holding anything else is encoded by ONE printf. Its `%X` of a byte above 127 is sign-
# extended (see _gp_urlencode), which the substitution undoes, leaving 3 characters a byte.
# Groups are cut from a 128-byte block because slicing a long string costs its whole length.
_gp_step_cut() {
    local LC_ALL=C text="$1" block part hex out="" i j
    (( ${#text} > _gp_step_max )) && { cut=";gpx=1"; text="${text:0:$_gp_step_max}"; }
    for (( i = 0; i < ${#text}; i += 128 )); do
        block="${text:i:128}"
        case "$block" in
            *[!\ -\$\&-:\<-\~]*) ;;
            *) out+="$block"; continue ;;
        esac
        for (( j = 0; j < ${#block}; j += 8 )); do
            part="${block:j:8}"
            case "$part" in
                *[!\ -\$\&-:\<-\~]*) ;;
                *) out+="$part"; continue ;;
            esac
            printf -v hex '%%%02X' "'${part:0:1}" "'${part:1:1}" "'${part:2:1}" "'${part:3:1}" \
                "'${part:4:1}" "'${part:5:1}" "'${part:6:1}" "'${part:7:1}"
            hex="${hex//%FFFFFFFFFFFFFF/%}"
            out+="${hex:0:${#part}*3}"  # a short last group leaves `%00`s behind
        done
    done
    REPLY="$out"
}

# ── prompt side ──────────────────────────────────────────────────────────────

# First in PROMPT_COMMAND: D (command ended) then A (prompt starting) then OSC 7,
# the order zsh's precmd uses. Returns the captured status so PROMPT_COMMAND entries
# and a PS1 that display $? still see the command's status, not ours.
_gp_precmd() {
    local exit_status=$?
    _gp_quiet
    if [[ -n "${_gp_cmd_running:-}" ]]; then
        _gp_osc "133;D;${exit_status}${_gp_step_token:+;gpt=${_gp_step_token};gpn=${_gp_step_seq:-0}}"
        unset _gp_cmd_running
    fi
    _gp_osc "133;A"
    _gp_encode_pwd
    _gp_osc "7;file://${HOSTNAME}${_gp_pwd_encoded}"
    _gp_unquiet
    return "$exit_status"
}

# LAST in PROMPT_COMMAND: from here until the user's next command, the DEBUG trap
# may fire C. Arming this inside _gp_precmd instead would let every later
# PROMPT_COMMAND entry trip the trap and report a command nobody typed — the gate's
# "foreign PROMPT_COMMAND" case falsifies exactly that.
_gp_prompt_ready() {
    # Last, so a `history -n` in PROMPT_COMMAND cannot pass for a typed line. Costs a
    # fork, so only when bash has been told to leave some lines out.
    _gp_quiet
    if [[ -n "${_gp_step_token:-}" ]] && _gp_history_filtered; then
        local REPLY
        _gp_history_line
        _gp_history_before="$REPLY"
    else
        unset _gp_history_before
    fi
    _gp_at_prompt=1
    _gp_unquiet
}

# ── command side ─────────────────────────────────────────────────────────────

_gp_preexec() {
    local fields="" REPLY=""
    _gp_quiet
    if [[ -n "${_gp_step_token:-}" ]]; then
        _gp_step_seq=$(( ${_gp_step_seq:-0} + 1 ))
        _gp_encode_pwd
        _gp_step_text "$@"
        # The directory travels in the mark because the app cannot read it in time: for
        # `cd X` the shell may have moved before the app sees C.
        fields=";gpt=${_gp_step_token};gpn=${_gp_step_seq};gpd=${_gp_pwd_encoded}${REPLY}"
    fi
    _gp_osc "133;C${fields}"
    _gp_cmd_running=1
    _gp_unquiet
}

# The DEBUG trap fires before EVERY simple command, so it must recognise the one
# that matters: the first command of a line the user typed.
#   - not armed: a later command of the same line, or a PROMPT_COMMAND entry.
#   - inside a function or subshell: `set -T` and extdebug trace those too, our own
#     prompt functions included, and a number counted in a subshell is lost with it.
#   - COMP_LINE set: a completion function running at the prompt.
#   - BASH_COMMAND inside PROMPT_COMMAND: Return on an empty line runs no command,
#     so the trap's next firing is the prompt machinery itself (substring match,
#     the same approximation bash-preexec makes).
# Always returns 0: under `shopt -s extdebug` a non-zero DEBUG trap SKIPS the
# command it guards.
_gp_debug_trap() {
    [[ -n "${_gp_at_prompt:-}" ]] || return 0
    (( ${#FUNCNAME[@]} == 1 && BASH_SUBSHELL == 0 )) || return 0
    [[ -z "${COMP_LINE:-}" ]] || return 0
    [[ "${PROMPT_COMMAND[*]}" == *"$BASH_COMMAND"* ]] && return 0
    unset _gp_at_prompt
    _gp_preexec
    return 0
}

# ── install ──────────────────────────────────────────────────────────────────

if [[ -n "${bash_preexec_imported:-}${__bp_imported:-}" ]]; then
    # bash-preexec runs precmd functions with $? set to the command's status.
    precmd_functions+=(_gp_precmd)
    preexec_functions+=(_gp_preexec)
else
    # Newlines, not ';', as separators: a PROMPT_COMMAND that already ends in ';'
    # would otherwise become ';;', a syntax error that silences every prompt.
    if [[ "$(declare -p PROMPT_COMMAND 2>/dev/null)" == "declare -a"* ]]; then
        PROMPT_COMMAND=(_gp_precmd "${PROMPT_COMMAND[@]}" _gp_prompt_ready)  # bash 5.1+
    else
        PROMPT_COMMAND=$'_gp_precmd\n'"${PROMPT_COMMAND:-}"$'\n_gp_prompt_ready'
    fi
    if [[ -z "$(trap -p DEBUG)" ]]; then
        trap '_gp_debug_trap' DEBUG
    fi
    # An rc file running under `set -a` exported PROMPT_COMMAND. Our functions are not
    # exported, so a child bash would report them missing at every prompt.
    case $_gp_opts in *a*) export -n PROMPT_COMMAND ;; esac
fi
_gp_unquiet
