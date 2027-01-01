//
//  PasteScripts.swift
//  When an invisible character is an ordinary part of someone's writing.
//  Foundation-only; compiled as shipped by `check-paste-hold.sh`.
//
//  Persian, Hindi, Hebrew, Khmer, Japanese and emoji all need characters that draw nothing.
//  Flagging or removing them would misspell ordinary text, so each is kept beside the script
//  that uses it. That hides no command: what is kept is kept for the command reader and for
//  the shell alike. Direction marks add nothing that a right-to-left letter on the same line
//  could not already do. The stronger controls (embeddings, overrides, isolates) can disguise
//  a line, so they are always named.
//

import Foundation

extension PasteText {
    static func isJoining(_ s: [Unicode.Scalar], _ i: Int) -> Bool {
        let before = i > 0 ? s[i - 1] : " ", after = i + 1 < s.count ? s[i + 1] : " "
        guard before.value != 0x200C, before.value != 0x200D, after.value != 0x200C, after.value != 0x200D
        else { return false }
        func emoji(_ c: Unicode.Scalar) -> Bool { c.value > 0x2000 && c.properties.isEmoji }
        // One side is enough: a Persian or Hindi word can end in a joiner.
        func joinedScript(_ c: Unicode.Scalar) -> Bool {
            switch c.value {
            case 0x061C: return false
            case 0x0600...0x0DFF, 0x1000...0x109F, 0x1780...0x17B3, 0x17B6...0x17FF, 0x1820...0x18AA: return true
            default: return false
            }
        }
        return joinedScript(before) || joinedScript(after)
            || ((emoji(before) || (before.value == 0xFE0F && isVariation(s, i - 1))) && emoji(after))
    }

    /// A left-to-right, right-to-left or Arabic letter mark near a right-to-left letter on its
    /// line. They place punctuation beside words, so the letter is rarely far away, and the
    /// short reach keeps a text made of marks cheap to read.
    static func isDirectionMark(_ s: [Unicode.Scalar], _ i: Int) -> Bool {
        func rightToLeft(_ v: UInt32) -> Bool {
            switch v {
            case 0x061C: return false
            case 0x05D0...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFC, 0x10800...0x10FFF, 0x1E800...0x1EFFF: return true
            default: return false
            }
        }
        for step in [-1, 1] {
            var at = i + step
            while s.indices.contains(at), abs(at - i) <= 40, s[at] != "\n", s[at] != "\r" {
                if rightToLeft(s[at].value) { return true }
                at += step
            }
        }
        return false
    }

    /// Thai, Lao, Burmese and Khmer have no spaces between words; a zero-width space marks
    /// where a line may break.
    static func isWordBreak(_ s: [Unicode.Scalar], _ i: Int) -> Bool {
        func unspaced(_ at: Int) -> Bool {
            guard s.indices.contains(at) else { return false }
            switch s[at].value {
            case 0x0E01...0x0EFF, 0x1000...0x109F, 0x1780...0x17B3, 0x17B6...0x17FF: return true
            default: return false
            }
        }
        return unspaced(i - 1) || unspaced(i + 1)
    }

    static func isVariation(_ s: [Unicode.Scalar], _ i: Int) -> Bool {
        guard i > 0 else { return false }
        let base = s[i - 1], v = s[i].value
        if v < 0xFE00 { return (0x1820...0x18AA).contains(base.value) }  // Mongolian
        // Which form of a character a Chinese or Japanese name uses.
        if v < 0xFE0E || v >= 0xE0100 {
            return (0x3400...0x9FFF).contains(base.value) || (0xF900...0xFAFF).contains(base.value)
                || (0x20000...0x3FFFF).contains(base.value)
        }
        // Digits, # and * are "emoji" only as the start of a keycap.
        if base.value < 0x80 { return base.properties.isEmoji && i + 1 < s.count && s[i + 1].value == 0x20E3 }
        return base.properties.isEmoji || (0x2190...0x2BFF).contains(base.value)  // arrows, ticks
    }

    /// England, Scotland and Wales: a black flag, five tag letters and an end tag.
    static func isFlagTag(_ s: [Unicode.Scalar], _ i: Int) -> Bool {
        guard let flag = (max(0, i - 6)..<i).last(where: { s[$0].value == 0x1F3F4 }), flag + 6 < s.count
        else { return false }
        let letters = s[(flag + 1)...(flag + 6)].map { $0.value &- 0xE0000 }
        return ["gbeng\u{7F}", "gbsct\u{7F}", "gbwls\u{7F}"].contains { $0.unicodeScalars.map(\.value) == letters }
    }
}
