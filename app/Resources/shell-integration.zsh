# shell-integration.zsh — Goblin Portal terminal shell integration for zsh.
#
# What this enables:
#   OSC 7  — tells Goblin Portal where the shell is on every prompt. The sidebar follows
#            the shell's kernel cwd (live, so `cd X && cmd` is right mid-command); a
#            local OSC 7 is the fallback when that cannot be read, and a REMOTE one
#            names the host in the "remote: host" note.
#   OSC 133 A/C/D — command lifecycle boundaries, so Goblin Portal can mark a tab
#            when a command fails or a long-running build finishes while you
#            were looking elsewhere.
#
# How to install:
#   Add to ~/.zshrc (after oh-my-zsh / prezto / zi init if you use one):
#
#     [[ -n "$GOBLIN_PORTAL_INTEGRATION" ]] && source "$GOBLIN_PORTAL_INTEGRATION"
#
#   Goblin Portal sets GOBLIN_PORTAL_INTEGRATION to the path of this script in the shell
#   environment. If you prefer to source explicitly:
#
#     source "/path/to/Goblin Portal.app/Contents/Resources/shell-integration.zsh"
#
# Guard: only activates when TERM_PROGRAM is GoblinPortal. Sourcing in another
# terminal is a no-op, so this block is safe to leave in your .zshrc
# unconditionally.
#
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

[[ "$TERM_PROGRAM" == "GoblinPortal" || "$TERM_PROGRAM" == "Umber" ]] || return 0  # backward-compat alias -- remove after one release

# ── multiplexer passthrough ───────────────────────────────────────────────────

# GNU screen: wrap OSC sequences in a DCS passthrough envelope so they reach
# the outer terminal rather than being consumed by screen's VT100 emulator.
#
# Detection: $STY is set by screen (it holds the session socket name).  We
# also check $TERM in case $STY was cleared by a login shell.
#
# Format: ESC P <inner-sequence> ESC \
#   where <inner-sequence> is the OSC verbatim (ESC ] ... BEL).
# Unlike tmux, screen uses raw DCS with no "tmux;" prefix; the inner ESC does
# NOT need to be doubled.
#
# Limitation: screen's DCS passthrough is a best-effort channel.  Some older
# screen builds (pre-4.x) silently drop unrecognised DCS sequences.  If OSC 7
# or 133 are not received by the outer terminal, add "mapscrn /dev/null" or
# upgrade to screen 4.6+.  screen does not require any special .screenrc
# setting for basic DCS forwarding.
#
# Cache the result at source time — $STY and $TERM don't change mid-session.
_gp_in_screen=0
if [[ -n "${STY:-}" || "${TERM:-}" == screen* ]]; then
    _gp_in_screen=1
fi

# ── helpers ──────────────────────────────────────────────────────────────────

# Emit an OSC sequence.  Outside a multiplexer: BEL (\a) terminator, shorter
# than ST (ESC \) and universally understood by SwiftTerm.  Inside screen:
# wrap in DCS passthrough so the sequence reaches the outer terminal.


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
if [[ -n "${TMUX:-}" ]]; then  # `:-`: an unset name aborts this file under NO_UNSET
    _gp_pt=$(tmux show -gqv allow-passthrough 2>/dev/null)
    [[ "$_gp_pt" == "on" || "$_gp_pt" == "all" ]] && _gp_tmux_passthrough=1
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

_gp_osc() {
    if (( _gp_in_screen )); then
        # ESC P  OSC-payload  ESC \
        printf '\033P\033]%s\a\033\\' "$1"
    elif [[ "$_gp_tmux_passthrough" == "1" ]]; then
        local payload="${1//$'\033'/$'\033\033'}"
        printf '\033Ptmux;\033\033]%s\033\\\033\\' "$payload"
    else
        printf '\033]%s\a' "$1"
    fi
}

# RFC 3986 percent-encode a path. Only the characters that are safe inside a
# file:// URL are left as-is; '/' is left unencoded (it is a path separator,
# not data). Encoding operates over UTF-8 BYTES, not Unicode code points —
# `printf '%02X'` of a multibyte character (e.g. 'é') yields the code-point
# value (0xE9), not the two UTF-8 bytes (0xC3 0xA9), producing a malformed URL
# that fails percent-decoding. The LC_ALL=C trick forces a byte-at-a-time walk
# so non-ASCII characters encode correctly: café → %C3%A9, 日 → %E6%97%A5.
#
# The result comes back in $REPLY, not on stdout: a `$(...)` here was one fork per
# prompt, and one more per encoded byte.
_gp_urlencode() {
    emulate -L zsh
    setopt extendedglob
    # LC_ALL=C makes the shell treat the string as raw bytes (one character = one
    # octet), so each match is exactly one UTF-8 byte.
    # MATCH, MBEGIN and MEND are what (#m) sets; without `local` the user's are overwritten.
    local LC_ALL=C MATCH MBEGIN MEND
    REPLY="${1//(#m)[^a-zA-Z0-9_.~\/-]/%${(l:2::0:)$(([##16]#MATCH))}}"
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
#
# In a function so NO_XTRACE can be local: an rc file that already ran `set -x` would
# otherwise print the token here. NO_ALL_EXPORT: an assignment would export it.
_gp_take_token() {
    setopt localoptions noxtrace noallexport
    if [[ -n "${GOBLIN_PORTAL_STEP_TOKEN:-}" ]]; then
        # -H: `set` lists no value. +x: one inherited from the environment stays exported.
        typeset -gH +x _gp_step_token="$GOBLIN_PORTAL_STEP_TOKEN"
    fi
    unset GOBLIN_PORTAL_STEP_TOKEN
}
_gp_take_token
unfunction _gp_take_token

# Longest command text sent, in bytes before encoding.
_gp_step_max=2048

# An rc file running under ALL_EXPORT exported everything assigned above.
typeset -g +x _gp_in_screen _gp_tmux_passthrough _gp_step_max

# Put the directory's encoding in _gp_pwd_encoded, redoing it only when $PWD changed.
_gp_encode_pwd() {
    [[ "$PWD" == "${_gp_pwd_raw-}" ]] && return
    local REPLY
    _gp_urlencode "$PWD"
    typeset -g _gp_pwd_raw="$PWD" _gp_pwd_encoded="$REPLY"
}

# $1 = the typed line, $2 = 1 when HIST_IGNORE_SPACE is on. Sets $REPLY to the text
# fields, or to gph=1 when zsh was told to keep the line out of history: a leading
# space, an alias that expands to one, or HISTORY_IGNORE. A zshaddhistory hook can refuse
# a line too, and its answer cannot be seen from here (preexec gets the text either way),
# so with any such hook installed no text is sent at all.
_gp_step_text() {
    REPLY=";gph=1"
    # Before `emulate`: zsh reads the pattern with the user's own glob options, and under
    # ours `*~*` or a ksh-style `@(a|b)` means something else. A malformed pattern is an
    # error that would end the whole hook, so no C and no D. `always` clears it, and a
    # pattern that cannot be read withholds the text. `return 0`: under ERR_RETURN a 1 would end it too.
    if [[ -n "${HISTORY_IGNORE-}" ]]; then
        local allowed=""
        { { [[ "$1" == ${~HISTORY_IGNORE} ]] || allowed=1 } always { TRY_BLOCK_ERROR=0 } } 2>/dev/null
        [[ -n "$allowed" ]] || return 0
    fi
    emulate -L zsh
    setopt extendedglob
    (( ${+functions[zshaddhistory]} || ${#zshaddhistory_functions} )) && return
    if [[ "$2" == 1 ]]; then
        [[ "$1" == ' '* ]] && return
        local word
        for word in ${(z)1}; do
            [[ "${aliases[$word]-}${galiases[$word]-}" == ' '* ]] && return
        done
    fi
    # Printable ASCII goes as it is except '%' and the separator ';': escaping every space
    # and quote, as a URL needs, is most of the work on a long line.
    local LC_ALL=C cut="" MATCH MBEGIN MEND
    (( ${#1} > _gp_step_max )) && cut=";gpx=1"
    REPLY=";gpc=${${1[1,$_gp_step_max]}//(#m)[^ -\$\&-:<-\~]/%${(l:2::0:)$(([##16]#MATCH))}}${cut}"
}

# ── OSC 133 hooks ─────────────────────────────────────────────────────────────

# precmd fires AFTER a command, BEFORE the prompt is drawn.
# Order within precmd: D first (command ended), then A (prompt starting).
# Both are emitted in a single precmd function registered with add-zsh-hook so
# the ordering is guaranteed — two separate hooks could interleave.
_gp_precmd() {
    local exit_status=$?  # capture before anything else changes $?
    setopt localoptions noxtrace noallexport  # nothing may print or export the step token

    # OSC 133 D — command finished. Only emit if a command actually ran (i.e.
    # preexec ran before this precmd). The _gp_cmd_running guard prevents a
    # spurious D on the very first prompt after sourcing, before any command.
    if [[ -n "${_gp_cmd_running:-}" ]]; then
        _gp_osc "133;D;${exit_status}${_gp_step_token:+;gpt=${_gp_step_token};gpn=${_gp_step_seq}}"
        unset _gp_cmd_running
    fi

    # OSC 133 A — prompt start. Tells Goblin Portal the shell is about to draw a prompt.
    _gp_osc "133;A"

    # OSC 7 — current working directory, emitted at precmd (so it predates any `cd` in the
    # next command line — why the app prefers the kernel cwd locally). SwiftTerm accepts the
    # file://hostname/path format; the hostname is included per the spec so the
    # terminal can ignore OSC 7 from a remote shell in a local tab.
    _gp_encode_pwd
    _gp_osc "7;file://${HOST}${_gp_pwd_encoded}"
}

# preexec fires after the user presses Return and before the command runs.
_gp_preexec() {
    # OSC 133 C — command start. Marks the moment the shell hands control to the
    # user's command, so Goblin Portal can measure how long it ran.
    # The directory travels in the mark because the app cannot read it in time: for
    # `cd X` the shell may have moved before the app sees C.
    local fields="" REPLY="" ignore_space=0
    [[ -o histignorespace ]] && ignore_space=1
    setopt localoptions noxtrace noallexport
    if [[ -n "${_gp_step_token:-}" ]]; then
        typeset -gi _gp_step_seq=$(( ${_gp_step_seq:-0} + 1 ))
        _gp_encode_pwd
        _gp_step_text "$1" "$ignore_space"
        fields=";gpt=${_gp_step_token};gpn=${_gp_step_seq};gpd=${_gp_pwd_encoded}${REPLY}"
    fi
    _gp_osc "133;C${fields}"
    typeset -g _gp_cmd_running=1
}

autoload -Uz add-zsh-hook
add-zsh-hook precmd  _gp_precmd
add-zsh-hook preexec _gp_preexec
