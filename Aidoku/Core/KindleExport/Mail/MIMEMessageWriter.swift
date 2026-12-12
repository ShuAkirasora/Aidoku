//
//  MIMEMessageWriter.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — writes a multipart/mixed mail with a text part and one attachment to a
//  file, streaming the base64 of the attachment so large books never sit in memory twice.
//  Every body line is base64, so no line starts with a dot and all lines stay under 78 octets.
//

import Foundation

struct MIMEAttachment: Sendable {
    var fileURL: URL
    var fileName: String
    var mimeType: String
}

struct MIMEMessage: Sendable {
    var from: String
    var fromName: String?
    var to: [String]
    var subject: String
    var body: String
    var attachment: MIMEAttachment?
    var date = Date()
    var messageID = "\(UUID().uuidString)@aidoku.local"
}

enum MIMEMessageWriter {
    /// Characters of base64 per line (RFC 2045 allows 76).
    static let lineLength = 76
    private static let bytesPerLine = lineLength / 4 * 3 // 57

    /// Size of the encoded mail for an attachment of `bytes`, plus `overhead` for headers and text.
    static func encodedSize(attachmentBytes bytes: Int, overhead: Int = 4096) -> Int {
        let lines = (bytes + bytesPerLine - 1) / bytesPerLine
        return lines * (lineLength + 2) + overhead
    }

    /// Largest attachment that keeps the encoded mail within `limit` bytes.
    static func maxAttachmentBytes(mailLimit limit: Int, overhead: Int = 64 * 1024) -> Int {
        max(0, (limit - overhead) / (lineLength + 2) * bytesPerLine)
    }

    static func write(_ message: MIMEMessage, to url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let output = try FileHandle(forWritingTo: url)
        defer { try? output.close() }
        func put(_ string: String) throws {
            try output.write(contentsOf: Data(string.utf8))
        }

        let boundary = "=_aidoku_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        var headers = [
            "From: \(address(message.from, name: message.fromName))",
            "To: \(message.to.joined(separator: ", "))",
            "Subject: \(encodedWord(message.subject, prefixLength: 9))",
            "Date: \(rfc5322Date(message.date))",
            "Message-ID: <\(message.messageID)>",
            "MIME-Version: 1.0"
        ]
        if message.attachment != nil {
            headers.append("Content-Type: multipart/mixed;\r\n boundary=\"\(boundary)\"")
        } else {
            headers.append("Content-Type: text/plain; charset=UTF-8")
            headers.append("Content-Transfer-Encoding: base64")
        }
        try put(headers.joined(separator: "\r\n") + "\r\n\r\n")

        guard let attachment = message.attachment else {
            try put(base64Lines(Data(message.body.utf8)))
            return
        }

        try put("This is a multi-part message in MIME format.\r\n")
        try put("--\(boundary)\r\n")
        try put("Content-Type: text/plain; charset=UTF-8\r\nContent-Transfer-Encoding: base64\r\n\r\n")
        try put(base64Lines(Data(message.body.utf8)))

        try put("--\(boundary)\r\n")
        let name = attachment.fileName
        try put([
            "Content-Type: \(attachment.mimeType); name=\"\(asciiFallback(name))\"",
            "Content-Transfer-Encoding: base64",
            "Content-Disposition: attachment;",
            parameterLines(name: "filename", value: name)
        ].joined(separator: "\r\n") + "\r\n\r\n")

        let input = try FileHandle(forReadingFrom: attachment.fileURL)
        defer { try? input.close() }
        let chunkSize = bytesPerLine * 4096
        while let chunk = try input.read(upToCount: chunkSize), !chunk.isEmpty {
            try output.write(contentsOf: Data(base64Lines(chunk).utf8))
        }
        try put("--\(boundary)--\r\n")
    }

    // MARK: Encoding helpers

    /// Base64 in lines of 76 characters, each ending with CRLF.
    static func base64Lines(_ data: Data) -> String {
        guard !data.isEmpty else { return "" }
        let encoded = data.base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
        return encoded + "\r\n"
    }

    static func address(_ email: String, name: String?) -> String {
        guard let name, !name.isEmpty else { return email }
        let isPlain = name.unicodeScalars.allSatisfy {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == " " || $0 == "-" || $0 == "_" || $0 == ".")
        }
        return isPlain ? "\(name) <\(email)>" : "\(encodedWord(name, prefixLength: 6)) <\(email)>"
    }

    /// RFC 2047 encoded words (B encoding) for non-ASCII header text, folded to stay under 76 columns.
    static func encodedWord(_ text: String, prefixLength: Int = 0) -> String {
        let isPrintableASCII = text.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value < 0x7F }
        if isPrintableASCII && text.count + prefixLength <= 76 {
            return text
        }
        // keep whole characters together; 39 bytes become 52 base64 characters + 12 of framing
        var words: [String] = []
        var current = Data()
        for character in text {
            let bytes = Data(String(character).utf8)
            if current.count + bytes.count > 39 && !current.isEmpty {
                words.append("=?UTF-8?B?\(current.base64EncodedString())?=")
                current = Data()
            }
            current.append(bytes)
        }
        if !current.isEmpty {
            words.append("=?UTF-8?B?\(current.base64EncodedString())?=")
        }
        return words.joined(separator: "\r\n ")
    }

    /// RFC 2231 parameter (`filename*=UTF-8''…`) for non-ASCII names, with a plain fallback first.
    static func parameterLines(name: String, value: String) -> String {
        let fallback = " \(name)=\"\(asciiFallback(value))\""
        guard value.unicodeScalars.contains(where: { !$0.isASCII || $0 == "\"" || $0 == "\\" }) else {
            return fallback
        }
        var allowed = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: Unicode.Scalar(0)..<Unicode.Scalar(128)))
        allowed.insert(charactersIn: "!#$&+-.^_`|~")
        let encoded = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? asciiFallback(value)
        // fold into continuation parameters of at most 50 characters
        var segments: [String] = []
        var rest = Substring(encoded)
        while !rest.isEmpty {
            var end = rest.index(rest.startIndex, offsetBy: min(50, rest.count))
            // do not cut a %XX escape in half
            if let percent = rest[rest.startIndex..<end].lastIndex(of: "%"), rest.distance(from: percent, to: end) < 3 {
                end = percent
            }
            segments.append(String(rest[rest.startIndex..<end]))
            rest = rest[end...]
        }
        let continued = segments.enumerated().map { index, segment in
            " \(name)*\(index)*=\(index == 0 ? "UTF-8''" : "")\(segment)"
        }
        return fallback + ";\r\n" + continued.joined(separator: ";\r\n")
    }

    /// ASCII-only version of a file name for old clients.
    static func asciiFallback(_ value: String) -> String {
        var result = ""
        for scalar in value.unicodeScalars {
            if scalar.isASCII && scalar.value >= 0x20 && scalar != "\"" && scalar != "\\" {
                result.unicodeScalars.append(scalar)
            } else if !result.hasSuffix("_") {
                result += "_"
            }
        }
        let ext = (value as NSString).pathExtension
        if !ext.isEmpty && !result.hasSuffix(".\(ext)") {
            result += ".\(ext)"
        }
        return result.isEmpty ? "book" : result
    }

    static func rfc5322Date(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return formatter.string(from: date)
    }
}
