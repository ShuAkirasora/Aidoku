//
//  EPUBXML.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — XML helpers shared by the EPUB builders.
//

import CryptoKit
import Foundation

enum EPUBXML {
    /// Escapes text for use in XML element content or a double-quoted attribute.
    ///
    /// Only the five XML entities are produced, and characters that are not allowed in XML 1.0
    /// (C0 controls other than tab/newline/carriage return, U+FFFE, U+FFFF) are dropped — Send to
    /// Kindle rejects a book (E999) when any of its XHTML files is not well-formed.
    static func escape(_ string: String) -> String {
        var result = ""
        result.reserveCapacity(string.utf8.count)
        for scalar in string.unicodeScalars {
            switch scalar {
                case "&": result += "&amp;"
                case "<": result += "&lt;"
                case ">": result += "&gt;"
                case "\"": result += "&quot;"
                case "'": result += "&#39;"
                default:
                    if isAllowed(scalar) {
                        result.unicodeScalars.append(scalar)
                    }
            }
        }
        return result
    }

    /// Removes characters that are not allowed in XML 1.0.
    static func sanitize(_ string: String) -> String {
        guard string.unicodeScalars.contains(where: { !isAllowed($0) }) else { return string }
        var result = String.UnicodeScalarView()
        result.append(contentsOf: string.unicodeScalars.filter(isAllowed))
        return String(result)
    }

    static func isAllowed(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
            case 0x9, 0xA, 0xD: true
            case 0x20...0xD7FF: true
            case 0xE000...0xFFFD: true
            case 0x10000...0x10FFFF: true
            default: false
        }
    }

    /// The standard XHTML document prologue.
    static let declaration = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"

    /// Normalizes a BCP 47 language tag for `dc:language` / `xml:lang`.
    ///
    /// Chinese needs a region (or script) so that Kindle picks a simplified or traditional font.
    static func languageTag(_ code: String?, fallback: String = "zh-CN") -> String {
        guard let code = code?.trimmingCharacters(in: .whitespaces), !code.isEmpty else { return fallback }
        let lower = code.lowercased().replacingOccurrences(of: "_", with: "-")
        switch lower {
            case "zh", "zh-cn", "zh-hans", "zh-hans-cn", "zh-sg": return "zh-CN"
            case "zh-tw", "zh-hant", "zh-hant-tw": return "zh-TW"
            case "zh-hk", "zh-hant-hk", "zh-mo": return "zh-HK"
            default:
                // keep the primary subtag lowercase and any region uppercase (e.g. pt-BR)
                let parts = lower.split(separator: "-")
                guard parts.count > 1 else { return lower }
                return ([String(parts[0])] + parts.dropFirst().map { $0.count == 2 ? $0.uppercased() : String($0) })
                    .joined(separator: "-")
        }
    }

    /// A name-based (version 5) UUID, so the same chapters always map to the same book identifier.
    static func uuidV5(name: String, namespace: UUID = UUID(uuidString: "6ba7b811-9dad-11d1-80b4-00c04fd430c8")!) -> UUID {
        var bytes = withUnsafeBytes(of: namespace.uuid) { Array($0) }
        bytes.append(contentsOf: Array(name.utf8))
        var hash = Array(Insecure.SHA1.hash(data: bytes)).prefix(16).map { $0 }
        hash[6] = (hash[6] & 0x0F) | 0x50
        hash[8] = (hash[8] & 0x3F) | 0x80
        let uuid: uuid_t = (
            hash[0], hash[1], hash[2], hash[3], hash[4], hash[5], hash[6], hash[7],
            hash[8], hash[9], hash[10], hash[11], hash[12], hash[13], hash[14], hash[15]
        )
        return UUID(uuid: uuid)
    }

    /// W3C date-time in UTC, without fractional seconds, as required by `dcterms:modified`.
    static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }
}

/// Compiles a regular expression literal from the Kindle export code.
enum KindleRegex {
    static func make(_ pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression {
        // patterns are constants covered by unit tests
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern, options: options)
    }
}
