# Terminal with VoiceOver: ten-minute check

**Status: not done yet.** The automated checks call the same accessibility methods VoiceOver
calls, but nobody has listened to the result. Until a person completes this list, do not
describe the terminal as tested with VoiceOver.

Use a build of this branch and a throwaway folder. Turn VoiceOver on and off with ⌘F5. "VO" is
Control-Option. Write down what you heard next to any step that fails.

## Reading (4 minutes)

- [ ] Click the terminal. VoiceOver says "Terminal", the folder's name, and a text area.
- [ ] Type `echo hello there`. Each key is spoken once, not twice.
- [ ] Press Return. "hello there" is read once, and the rest of the screen is not re-read. If you
      hear it twice, write that down: the app's own reading can be switched off in one line
      (`TerminalOutputSpeech.speaksNewOutput`).
- [ ] VO-Up and VO-Down (or your usual line keys) move line by line through earlier output.
- [ ] Run `printf '漢字 🙂 café\n'`, then read that line character by character. Each
      character is spoken once, and the VoiceOver cursor box sits on the right character.
- [ ] Run `seq 1 5000`. You hear a short summary with the last line, not thousands of numbers,
      and VoiceOver still responds straight away.
- [ ] Open `less` on a long file, read a line, press `q`. The earlier text is back.

- [ ] Turn VoiceOver off, open a new tab, turn VoiceOver on, then run `echo late`. "late" is read
      without touching the terminal first.

## Announcements (2 minutes)

These need the shell integration script (see `app/README.md`).

- [ ] `true` says nothing extra. `false` says "Command failed, exit code 1" once.
- [ ] `sleep 11` says "Command finished" once.
- [ ] Run `sleep 3; printf '\a'`, switch to another tab. You hear the folder and "Needs attention".
- [ ] `exit 1` says "Shell ended" and how to restart. Return restarts it.

## Passwords (1 minute)

- [ ] Run `read -s x` and type a made-up word. The word never appears when you read the
      terminal. Note whether VoiceOver speaks the keys as you type. The terminal reports itself
      as protected content here, but whether VoiceOver acts on that is an open question.
- [ ] Back at the normal prompt, typed keys are spoken as usual.

## Keyboard only (3 minutes, no mouse)

- [ ] ⌥⌘B moves from the terminal to the file list, with a visible selected row. Arrow keys work.
- [ ] ⌥⌘B again returns to the terminal, and in a split to the same half.
- [ ] ⌃⇧G, then ⌥⌘B, reaches the Source Control list (or the commit message when it is empty).
- [ ] ⌘F opens the find bar; Escape returns to the terminal.
- [ ] ⌘1 to ⌘9 and ⌥⌘← / ⌥⌘→ change tabs, and the new tab's name is spoken.
- [ ] With Full Keyboard Access on (System Settings, Accessibility, Keyboard), the same steps work.

Tester, date, macOS version, build:
