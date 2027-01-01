//
//  PasteAddress.swift
//  Which computer does a download address really point at?
//
//  Foundation-only. Parsed by hand rather than with `URL`, because the question is what curl
//  and wget will contact: they accept addresses with no scheme, one slash, percent-encoded
//  names and bare-number IPs, and a parser that quietly normalises those could name the
//  wrong site. Anything unclear is nil, which the dialog reports as "can't tell".
//  No network lookups. A server can also redirect elsewhere; nothing here can see that.
//

import Foundation

struct PasteAddress: Hashable {
    /// Lowercased host, punycode for non-English letters, dotted form for numeric IPv4.
    let host: String
    let isNumeric: Bool
    let isInternational: Bool
    /// `https://apple.com@evil.example/` puts a familiar name before the `@`.
    let hasNameBeforeAt: Bool

    var description: String {
        if isNumeric { return "\(host) (a number, not a site name)" }
        if isInternational { return "\(host) (non-English letters, which can imitate another name)" }
        return host
    }

    private static let schemes: Set<String> = ["http", "https", "ftp", "ftps", "sftp", "scp"]

    init?(_ argument: String) {
        var rest = Substring(argument)
        if let colon = rest.firstIndex(of: ":") {
            let after = rest[rest.index(after: colon)...]
            if Self.schemes.contains(rest[..<colon].lowercased()), after.hasPrefix("/") {
                rest = after.drop { $0 == "/" }
            } else if after.hasPrefix("//") {
                return nil  // `evil.example://apple.com/` names neither site clearly
            }
        }
        var authority = rest.prefix { !"/?#".contains($0) }
        // Curl and browsers disagree about a backslash here, so neither answer is certain.
        guard !authority.contains("\\") else { return nil }
        hasNameBeforeAt = authority.contains("@")
        // The LAST @ ends the sign-in part; everything before it is not the site.
        if let at = authority.lastIndex(of: "@") { authority = authority[authority.index(after: at)...] }

        if authority.hasPrefix("[") {
            guard let close = authority.firstIndex(of: "]") else { return nil }
            let inner = authority[authority.index(after: authority.startIndex)..<close]
            guard inner.contains(":"), inner.allSatisfy({ $0.isHexDigit || ":.".contains($0) }) else { return nil }
            host = "[\(inner.lowercased())]"
            isNumeric = true; isInternational = false
            return
        }
        if let colon = authority.lastIndex(of: ":") {
            guard authority[authority.index(after: colon)...].allSatisfy({ $0.isASCII && $0.isNumber })
            else { return nil }
            authority = authority[..<colon]
        }
        guard var name = String(authority).removingPercentEncoding?.lowercased() else { return nil }
        if !name.allSatisfy(\.isASCII) {
            var parts = URLComponents()
            parts.host = name
            guard let encoded = parts.encodedHost, encoded.allSatisfy(\.isASCII), !encoded.contains("%")
            else { return nil }
            name = encoded.lowercased()
        }
        while name.hasSuffix(".") { name.removeLast() }
        guard !name.isEmpty, name.utf8.count <= 253,
              name.allSatisfy({ $0.isLetter || $0.isNumber || "-._".contains($0) }) else { return nil }
        // inet_aton accepts what curl accepts: 2130706433, 0x7f.1, 127.1.
        var numeric = in_addr()
        if inet_aton(name, &numeric) != 0 {
            let value = UInt32(bigEndian: numeric.s_addr)
            host = [24, 16, 8, 0].map { String((value >> UInt32($0)) & 0xFF) }.joined(separator: ".")
            isNumeric = true; isInternational = false
        } else {
            host = name
            isNumeric = false
            isInternational = name.split(separator: ".").contains { $0.hasPrefix("xn--") }
        }
    }
}
