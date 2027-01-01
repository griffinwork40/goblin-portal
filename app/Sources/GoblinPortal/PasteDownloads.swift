//
//  PasteDownloads.swift
//  Reading a download command: which sites it contacts and which files it writes.
//  Foundation-only; compiled as shipped by `check-paste-hold.sh`.
//
//  A WRONG SITE IS WORSE THAN NONE. The notice may name `apple.com` only if that is where the
//  request goes, so this lists every option it understands and whether the option takes a
//  value (`curl --help all` 8.7.1, the wget 1.x manual). Anything else (an option it does not
//  know, a shortened one, a proxy, a config file) makes the whole command uncertain, and then
//  no site is named at all. The value of an option is never read as a site.
//

import Foundation

extension PasteCommandShapes {
    struct Download {
        /// nil = the address could not be worked out.
        var addresses: [PasteAddress?] = []
        var files: [String] = []
    }

    private struct Options {
        /// Short options that take a value, and short ones that don't.
        var shortValue: String, shortPlain: String
        var value: Set<String>, plain: Set<String>
    }

    private static func names(_ list: String) -> Set<String> { Set(list.split(whereSeparator: \.isWhitespace).map(String.init)) }

    // Left out on purpose, so they count as uncertain: config, proxy, preproxy, proxy1.0, socks*,
    // resolve, connect-to, unix-socket, doh-url, dns-servers, alt-svc, ipfs-gateway, variable.
    private static let curl = Options(
        shortValue: "oHdAeubcmTFErwXyYzCPQtUD", shortPlain: "afgGiIjJklLnNOpqRsSvZ012346:#B",
        value: names("""
            url output output-dir header data data-ascii data-binary data-raw data-urlencode json form form-string
            user-agent referer user cookie cookie-jar max-time connect-timeout retry retry-delay retry-max-time
            request request-target cacert capath cert cert-type key key-type pass proto proto-redir proto-default
            tls-max tls13-ciphers ciphers curves crlfile max-redirs write-out range limit-rate interface
            noproxy oauth2-bearer mail-from mail-rcpt mail-auth speed-limit speed-time max-filesize keepalive-time
            parallel-max pinnedpubkey dump-header etag-save etag-compare expect100-timeout happy-eyeballs-timeout-ms
            time-cond continue-at upload-file quote netrc-file aws-sigv4 rate create-file-mode url-query
            proxy-header proxy-user proxy-cacert proxy-capath proxy-cert proxy-key stderr trace trace-ascii
            trace-config local-port hsts login-options service-name delegation engine hostpubmd5 hostpubsha256
            pubkey random-file egd-file tlsuser tlspassword tlsauthtype telnet-option libcurl
            """),
        plain: names("""
            fail fail-early fail-with-body silent show-error location location-trusted insecure compressed verbose
            progress-bar remote-name remote-name-all remote-header-name remote-time remove-on-error create-dirs
            include head get globoff http0.9 http1.0 http1.1 http2 http2-prior-knowledge http3 http3-only ipv4 ipv6
            tlsv1 tlsv1.0 tlsv1.1 tlsv1.2 tlsv1.3 ssl ssl-reqd parallel parallel-immediate next disable netrc
            netrc-optional retry-connrefused retry-all-errors path-as-is anyauth basic digest ntlm negotiate
            tcp-fastopen tcp-nodelay raw append junk-session-cookies cert-status ca-native proxytunnel post301
            post302 post303 trace-time trace-ids styled-output xattr use-ascii crlf list-only tr-encoding
            """))
    // Left out on purpose: config, execute, input-file, base, dns-servers.
    private static let wget = Options(
        shortValue: "OoatTwQPUlARDIX", shortPlain: "bcdFhkmNKpqrSvVxEHL46",
        value: names("""
            output-document output-file append-output tries timeout dns-timeout connect-timeout read-timeout wait
            waitretry quota limit-rate bind-address prefer-family restrict-file-names progress start-pos user
            password http-user http-password ftp-user ftp-password proxy-user proxy-password directory-prefix
            cut-dirs default-page header compression max-redirect referer user-agent load-cookies save-cookies
            post-data post-file method body-data body-file secure-protocol certificate certificate-type private-key
            private-key-type ca-certificate ca-directory crl-file pinnedpubkey random-file ciphers egd-file
            hsts-file level accept reject accept-regex reject-regex regex-type domains exclude-domains follow-tags
            ignore-tags include-directories exclude-directories local-encoding remote-encoding rejected-log
            report-speed retry-on-http-error
            """),
        plain: names("""
            quiet verbose debug background continue timestamping server-response spider recursive mirror
            page-requisites convert-links adjust-extension span-hosts relative force-directories
            protocol-directories content-disposition content-on-error trust-server-names show-progress https-only
            inet4-only inet6-only retry-connrefused random-wait auth-no-challenge backup-converted
            """))
    private static let other = Options(shortValue: "oT", shortPlain: "qv", value: ["output"], plain: [])

    /// Names that can send a later download somewhere else when they are set.
    /// `set` is whether an `=` follows: fish and csh write `set -x http_proxy …`, but plain
    /// words such as `home` are common.
    static func reroutes(_ variable: String, set: Bool) -> Bool {
        let name = variable.lowercased()
        return (name.hasSuffix("_proxy") && name != "no_proxy")
            || (set && ["curl_home", "wgetrc", "xdg_config_home", "home"].contains(name))
    }

    static func download(_ name: String, _ args: ArraySlice<PasteWord>, rerouted: Bool) -> Download {
        let isWget = name == "wget", options = isWget ? wget : name == "curl" ? curl : other
        var result = Download(), places: [String] = [], keepsName = false, toOutput = false, uncertain = rerouted
        func save(_ file: String) { if file == "-" { toOutput = true } else { result.files.append(file) } }
        var rest = args, optionsEnded = false
        while let word = rest.popFirst() {
            let text = word.text
            // After `#`, bash ignores the rest and zsh may pass it on, options and all.
            if word.startsComment { uncertain = true; break }
            if optionsEnded || !text.hasPrefix("-") {
                // `$X` could hold options as well as an address.
                if text.hasPrefix("$") { uncertain = true }
                places.append(text)
            } else if text == "--" {
                optionsEnded = true
            } else if text.hasPrefix("--") {
                let parts = text.dropFirst(2).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let option = parts.first.map(String.init) ?? ""
                if options.value.contains(option) {
                    let value = parts.count > 1 ? String(parts[1]) : rest.popFirst()?.text
                    guard let value else { continue }
                    if option == "url" { places.append(value) }
                    if option == "output" || option == "output-document" { save(value) }
                } else if !options.plain.contains(option), !option.hasPrefix("no-") {
                    uncertain = true
                }
                if option == "remote-name" || option == "remote-name-all" { keepsName = true }
            } else {
                var flags = text.dropFirst()
                if flags.isEmpty { uncertain = true }
                while let flag = flags.popFirst() {
                    if options.shortValue.contains(flag) {
                        let value = flags.isEmpty ? rest.popFirst()?.text : String(flags)
                        if flag == (isWget ? "O" : "o"), let value { save(value) }
                        break
                    }
                    if name == "curl", flag == "O" { keepsName = true }
                    if isWget, flag == "n" { _ = flags.popFirst(); continue }  // -nv, -nc, -nH
                    if !options.shortPlain.contains(flag) { uncertain = true }
                }
            }
        }
        result.addresses = uncertain || places.isEmpty ? [nil] : places.map { PasteAddress($0) }
        if keepsName || (isWget && !toOutput && result.files.isEmpty) {
            for place in places {
                let path = place.prefix { $0 != "?" && $0 != "#" }
                if let last = path.split(separator: "/").last { result.files.append(String(last)) }
            }
        }
        return result
    }
}
