#!/usr/bin/env bash
# check-cell-snap.sh — on-screen but invisible GUI gate: does a terminal's cell grid stay
# PIXEL-ALIGNED to the display it is actually drawn on?
#
# Subject: GoblinPortalTerminalView+CellSnap.swift. SwiftTerm snaps the cell width to the
# pixel grid once, at font-set time, for whatever scale it can see then (the MAIN screen,
# when the pane is still detached), and never again. On a 1x monitor a width snapped for
# 2x can be fractional (18pt system mono: 11.5px), and text (placed at cellWidth*col) and
# box/block glyphs (stepped by round(cellWidthPx)) then drift apart by 0.5px per column —
# tmux's pane border lands ~4 columns right of the pane it borders. See that file's header.
#
# Needs TWO displays with DIFFERENT backing scales (e.g. a Retina laptop + a 1x monitor):
# the defect cannot exist on one scale, so a single-scale machine exits 2, never 0.
#
# Cases:
#   1 INFORMATIONAL: a stock LocalProcessTerminalView (no hook), font set on the high-scale
#     screen, window moved to the low-scale one. Originally required to be misaligned as the
#     gate's falsification control, but upstream SwiftTerm absorbed the re-snap behaviour at
#     the 2026-10-27 re-vendor (c3436be), so stock now aligns and the control no longer
#     discriminates. A passing case 1 prints a note; falsification is via --falsify.
#   2 GoblinPortalTerminalView, font set on the high-scale screen, window moved to the
#     low-scale one: cellWidth*scale is a whole pixel (THE case — the only one that went
#     red when the fix was stubbed out).
#   3 moved back to the high-scale screen: re-snapped, still a whole pixel.
#   4 detached-then-attached on the low-scale screen: aligned.
#
# --falsify: APFS-clones app/, stubs out resnapCellGridIfNeeded in the clone, rebuilds,
#   and runs case 2 against the mutated objects. Case 2 must FAIL — the view no longer
#   re-snaps, so its cell grid is fractional after a hi->lo move. If it passes, the gate
#   is blind to the fix and exits 1.
#
# What does NOT discriminate, stated rather than hidden (found by stubbing the re-snap out:
# only case 2 went red). Case 3 is the benign direction — 11.5pt is 23px at 2x with or
# without the fix — so it only guards that the fix does not BREAK the return trip. Case 4
# depends on NSScreen.main, which is the screen with keyboard focus, not something a gate
# can set: it discriminates only when focus is on the high-scale screen. Nothing here can
# see a pixel; that text and box glyphs then coincide follows from the renderer arithmetic
# in the +CellSnap header, not from a measurement.
#
# Exit: 0 all pass · 1 a real failure (or blind) · 2 environmental (no second-scale display,
# no window server, build or compile failure, harness died).

set -uo pipefail
QUIET="${QUIET:-0}"
say() { [[ "$QUIET" == "1" ]] || echo "$@"; }
FALSIFY=0; [[ "${1:-}" == "--falsify" ]] && FALSIFY=1

cd "$(dirname "$0")/.."
ROOT="$(pwd)"
PRODUCTS="$ROOT/.build/out/Products/Debug"
command -v swiftc >/dev/null 2>&1 || { echo "error: swiftc not found." >&2; exit 2; }

# The objects linked below live under .build/out, which only the Swift Build backend
# writes; a plain `swift build` on a newer toolchain refreshes .build/<triple>/ instead and
# would leave this gate linking STALE objects (same backend choice as vendored-module.sh).
BFLAGS=(); swift build --help 2>&1 | grep -q -- '--build-system' && BFLAGS=(--build-system swiftbuild)
say "==> building (the harness links Goblin Portal's own objects, so they must be current)"
if ! swift build "${BFLAGS[@]}" >/dev/null 2>&1; then
  echo "error: swift build failed." >&2; swift build "${BFLAGS[@]}" 2>&1 | grep -E 'error' | head -10 >&2; exit 2
fi
# Locate the GoblinPortal object directory produced by the build we JUST ran.
# The Swift Build backend writes GoblinPortal-p.build/Objects-normal/<arch>/.
# The old GoblinPortal-*-testable.build glob matched only Xcode-generated artefacts
# that swift build --build-system swiftbuild never writes, so it silently linked
# objects from a previous Xcode session — weeks stale, different Swift version
# (N2, rendering-audit-2026-10-05).  The -p.build glob is unambiguous: that path
# is only written by the backend we pin, so there is no wrong-session overlap.
TOBJ="$(find "$ROOT/.build/out/Intermediates.noindex" -type d \
  -path '*/Debug/GoblinPortal-p.build/Objects-normal/*' 2>/dev/null -print -quit)"
[[ -n "$TOBJ" && -f "$TOBJ/GoblinPortalTerminalView+CellSnap.o" ]] || {
  echo "error: GoblinPortal objects not found under .build/out (expected GoblinPortal-p.build)." >&2; exit 2; }
[[ -e "$PRODUCTS/SwiftTerm.o" ]] || { echo "error: $PRODUCTS/SwiftTerm.o missing." >&2; exit 2; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/main.swift" <<'SWIFT'
import AppKit
import SwiftTerm
@testable import GoblinPortal

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
func pump(_ s: Double = 0.3) { RunLoop.main.run(until: Date(timeIntervalSinceNow: s)) }

MainActor.assumeIsolated {
    // The defect only exists one way round: a width snapped at a HIGH scale drawn at a LOW
    // one (11.5pt is 23px at 2x but 11.5px at 1x). Snapped low and drawn high it is always a
    // whole pixel. So pick the two screens by scale, not by NSScreen.main — which is merely
    // the screen with keyboard focus, and was the 1x one the first time this gate ran BLIND.
    let byScale = NSScreen.screens.sorted { $0.backingScaleFactor > $1.backingScaleFactor }
    guard let hi = byScale.first, let lo = byScale.last, hi.backingScaleFactor != lo.backingScaleFactor
    else { print("env: need two displays with different backing scales"); exit(2) }
    let hs = hi.backingScaleFactor, ls = lo.backingScaleFactor
    print("high scale \(hs), low scale \(ls)")

    func snap(_ w: CGFloat, _ s: CGFloat) -> CGFloat { ceil(w * s) / s }
    let size = ([18.0] + Array(stride(from: 11.0, through: 28.0, by: 1.0))).first { sz in
        let f = NSFont.monospacedSystemFont(ofSize: sz, weight: .regular)
        let w = f.advancement(forGlyph: f.glyph(withName: "W")).width
        let px = snap(w, hs) * ls; return px != px.rounded()
    } ?? 18.0
    let font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    print("font size \(size)")

    func frame(on s: NSScreen) -> NSRect { NSRect(x: s.frame.minX + 40, y: s.frame.minY + 40, width: 900, height: 500) }
    func window(on s: NSScreen) -> NSWindow {
        let w = NSWindow(contentRect: frame(on: s), styleMask: .borderless, backing: .buffered, defer: false, screen: s)
        w.alphaValue = 0; w.ignoresMouseEvents = true; w.isReleasedWhenClosed = false
        w.orderFrontRegardless(); return w
    }
    func move(_ w: NSWindow, to s: NSScreen) { w.setFrame(frame(on: s), display: true); pump(0.6) }
    func aligned(_ v: TerminalView, _ w: NSWindow) -> (Bool, String) {
        let px = v.caretFrame.width * w.backingScaleFactor
        return (abs(px - px.rounded()) < 0.001, "cell \(px)px at window scale \(w.backingScaleFactor)")
    }
    var bad = 0
    func report(_ ok: Bool, _ name: String, _ detail: String) {
        print("\(ok ? "ok  " : "FAIL") \(name): \(detail)"); if !ok { bad += 1 }
    }

    // 1 — INFORMATIONAL: stock SwiftTerm, font set on the high-scale screen, window moved to
    // the low-scale one. Upstream absorbed the re-snap, so stock now aligns and this case no
    // longer discriminates. Falsification is via --falsify (APFS-clone mutant on case 2).
    let plain = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 500))
    let w1 = window(on: hi); w1.contentView?.addSubview(plain); pump()
    plain.font = font
    move(w1, to: lo)
    let (pOK, pD) = aligned(plain, w1)
    if pOK {
        print("note  1 stock view aligned (upstream absorbed re-snap) — falsification via --falsify: \(pD)")
    } else {
        report(w1.backingScaleFactor == ls, "1 stock view misaligned after hi->lo move", pD)
    }

    // 2 — the fix, same sequence.
    let fixed = GoblinPortalTerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 500))
    let w2 = window(on: hi); w2.contentView?.addSubview(fixed); pump()
    fixed.font = font; fixed.noteCellGridSnapped()
    move(w2, to: lo)
    let (fOK, fD) = aligned(fixed, w2)
    report(fOK && w2.backingScaleFactor == ls, "2 fixed view re-snapped after hi->lo move", fD)

    // 3 — and back: the recorded scale must have moved with it, not stuck on the first re-snap.
    move(w2, to: hi)
    let (bOK, bD) = aligned(fixed, w2)
    report(bOK && w2.backingScaleFactor == hs, "3 fixed view re-snapped after lo->hi move", bD)

    // 4 — detached path: font applied before the view has a window (how every pane is built),
    // snapped for whatever screen has focus, then attached on the low-scale screen.
    let late = GoblinPortalTerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 500))
    late.font = font; late.noteCellGridSnapped()
    let w4 = window(on: lo); w4.contentView?.addSubview(late); pump()
    let (lOK, lD) = aligned(late, w4)
    report(lOK, "4 detached-then-attached view aligned on the low-scale screen", lD)
    exit(bad == 0 ? 0 : 1)
}
SWIFT

OBJS=$(ls "$TOBJ"/*.o | grep -v '/main\.o$' | tr '\n' ' ')
if ! swiftc -o "$TMP/cellsnap" "$TMP/main.swift" \
    -I "$TOBJ" -I "$PRODUCTS" -I "$PRODUCTS/include" -L "$PRODUCTS" \
    $OBJS "$PRODUCTS/SwiftTerm.o" -framework AppKit 2>"$TMP/compile.log"; then
  echo "error: the harness would not compile — the gate cannot run." >&2
  grep -E 'error' "$TMP/compile.log" | head -10 | sed 's/^/    /' >&2; exit 2
fi

out="$("$TMP/cellsnap" 2>&1)"; status=$?
say "$out"
if [[ $status -eq 2 ]] || ! grep -q 'ok  \|FAIL ' <<<"$out"; then
  echo "error: harness could not judge (exit $status) — treating as environmental." >&2; exit 2
fi
if [[ $status -ne 0 ]]; then exit 1; fi
if [[ "$FALSIFY" -eq 0 ]]; then exit 0; fi

# --- falsification (--falsify) ---------------------------------------------------
# APFS-clone app/, stub out resnapCellGridIfNeeded so the view never re-snaps, rebuild,
# and run case 2 against the mutated objects.  Case 2 must FAIL — the neutered view's
# cell grid stays fractional after a hi->lo move.  If the mutant passes, the gate cannot
# see the fix and its green above means nothing.
#
# WHY A CLONE MUTANT INSTEAD OF THE OLD STOCK-SWIFTTERM CONTROL (case 1):
# Upstream SwiftTerm absorbed the re-snap at the 2026-10-27 re-vendor (c3436be), so
# stock aligns cells and the control no longer discriminates.  The clone mutant removes
# the APP-SIDE fix, which is the only code this gate is supposed to guard.
say ""
say "==> falsification: cloning app/ and stubbing resnapCellGridIfNeeded …"
CLONE="$TMP/clone"
mkdir -p "$CLONE"
cp -cR "$ROOT" "$CLONE/app" 2>/dev/null || cp -R "$ROOT" "$CLONE/app"
# vendor/ lives at the repo root (one level above app/); the clone needs it for swift build.
ln -sfn "$(cd "$ROOT/.." && pwd)/vendor" "$CLONE/vendor"

CELLSNAP_MUT="$CLONE/app/Sources/GoblinPortal/GoblinPortalTerminalView+CellSnap.swift"
CELLSNAP_SHIP="$ROOT/Sources/GoblinPortal/GoblinPortalTerminalView+CellSnap.swift"
# Insert an early return so resnapCellGridIfNeeded becomes a no-op.
python3 -c "
import sys
src = open(sys.argv[1]).read()
old = 'func resnapCellGridIfNeeded() {\n        guard let scale'
new = 'func resnapCellGridIfNeeded() { return  // mutant: neutered\n        guard let scale'
if old not in src:
    print('error: mutant pattern not found in clone', file=sys.stderr); sys.exit(2)
open(sys.argv[1], 'w').write(src.replace(old, new, 1))
" "$CELLSNAP_MUT"
grep -q 'mutant: neutered' "$CELLSNAP_MUT" || { echo "error: mutation did not apply." >&2; exit 2; }
grep -q 'mutant: neutered' "$CELLSNAP_SHIP" && { echo "error: SHIPPED source was modified." >&2; exit 2; }
say "  mutant: resnapCellGridIfNeeded neutered in clone"

say "  building clone (this takes a moment) …"
pushd "$CLONE/app" >/dev/null
if ! swift build "${BFLAGS[@]}" >/dev/null 2>&1; then
  echo "error: clone would not build." >&2; swift build "${BFLAGS[@]}" 2>&1 | grep -E 'error' | head -5 >&2; exit 2
fi
CLONE_TOBJ="$(find "$CLONE/app/.build/out/Intermediates.noindex" -type d \
  -path '*/Debug/GoblinPortal-p.build/Objects-normal/*' 2>/dev/null -print -quit)"
CLONE_PRODUCTS="$CLONE/app/.build/out/Products/Debug"
[[ -n "$CLONE_TOBJ" && -f "$CLONE_TOBJ/GoblinPortalTerminalView+CellSnap.o" ]] || {
  echo "error: clone objects not found." >&2; exit 2; }
popd >/dev/null

# Recompile the same harness against the clone's objects.
CLONE_OBJS=$(ls "$CLONE_TOBJ"/*.o | grep -v '/main\.o$' | tr '\n' ' ')
if ! swiftc -o "$TMP/cellsnap_mutant" "$TMP/main.swift" \
    -I "$CLONE_TOBJ" -I "$CLONE_PRODUCTS" -I "$CLONE_PRODUCTS/include" -L "$CLONE_PRODUCTS" \
    $CLONE_OBJS "$CLONE_PRODUCTS/SwiftTerm.o" -framework AppKit 2>"$TMP/mutant_compile.log"; then
  echo "error: mutant harness would not compile." >&2
  grep -E 'error' "$TMP/mutant_compile.log" | head -10 | sed 's/^/    /' >&2; exit 2
fi

mout="$("$TMP/cellsnap_mutant" 2>&1)"; mstatus=$?
say "  mutant run:"
say "$mout" | sed 's/^/    /'
if [[ $mstatus -eq 2 ]]; then
  echo "error: mutant run was environmental (exit 2) — control inconclusive." >&2; exit 2
elif [[ $mstatus -eq 0 ]]; then
  say "  FAIL: mutant PASSED — the gate cannot detect the absence of the re-snap fix"; exit 1
elif ! grep -q 'FAIL 2 ' <<<"$mout"; then
  say "  FAIL: WRONG-CASE — mutant failed but not on case 2"; exit 1
fi
say "  ok   mutant failed case 2 as required — falsification confirmed"
exit 0
