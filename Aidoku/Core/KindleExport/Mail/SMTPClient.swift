//
//  SMTPClient.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — minimal ESMTP client (RFC 5321) for sending the exported books:
//  EHLO, STARTTLS, AUTH PLAIN / LOGIN (only over TLS), SIZE, and a streamed, dot-stuffed DATA.
//

import Foundation

struct SMTPConfiguration: Sendable, Hashable {
    var host: String
    var port: Int
    var security: KindleSMTPSecurity
    var username: String
    var password: String
    /// Name sent with EHLO.
    var clientName = "aidoku.local"

    /// Timeout of ordinary commands.
    var commandTimeout: TimeInterval = 60
    /// Timeout of each chunk of the message body.
    var writeTimeout: TimeInterval = 180
    /// Time the server may take to accept the message after the final dot. Gmail scans attachments
    /// first; a 17.5MB mail took close to two minutes in tests, so this is generous.
    var dataTimeout: TimeInterval = 600
}

enum SMTPError: Error, Equatable, Sendable {
    case connectionFailed(String)
    case tlsFailed(String)
    case timeout
    /// The server does not offer STARTTLS or AUTH over TLS; the password is never sent in the clear.
    case insecureConnection
    case authenticationFailed(String)
    case unsupportedAuthentication
    case messageTooLarge(limit: Int)
    case rejected(code: Int, message: String)
    case protocolError(String)
    case cancelled

    init(transportError error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
                case NSURLErrorTimedOut: self = .timeout
                case NSURLErrorCancelled: self = .cancelled
                case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateUntrusted,
                     NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid,
                     NSURLErrorClientCertificateRejected, NSURLErrorClientCertificateRequired:
                    self = .tlsFailed(nsError.localizedDescription)
                default: self = .connectionFailed(nsError.localizedDescription)
            }
        } else if nsError.domain == NSOSStatusErrorDomain || nsError.domain == "kCFStreamErrorDomainSSL" {
            self = .tlsFailed(nsError.localizedDescription)
        } else {
            self = .connectionFailed(nsError.localizedDescription)
        }
    }

    /// Whether trying again later may succeed.
    var isTransient: Bool {
        switch self {
            case .connectionFailed, .timeout, .tlsFailed: true
            case let .rejected(code, _): (400..<500).contains(code)
            case .protocolError: true
            case .insecureConnection, .authenticationFailed, .unsupportedAuthentication, .messageTooLarge, .cancelled: false
        }
    }
}

struct SMTPReply: Sendable, Hashable {
    let code: Int
    let lines: [String]

    var message: String { lines.joined(separator: "\n") }
    var isPositive: Bool { (200..<400).contains(code) }
}

final class SMTPClient: @unchecked Sendable {
    let configuration: SMTPConfiguration
    private let transport: SMTPTransport
    private var buffer = Data()
    private(set) var capabilities: [String: String] = [:]
    private(set) var isSecure = false

    init(configuration: SMTPConfiguration, transport: SMTPTransport? = nil) {
        self.configuration = configuration
        self.transport = transport ?? StreamTaskSMTPTransport(host: configuration.host, port: configuration.port)
    }

    // MARK: Session

    /// Connects, upgrades to TLS when needed and logs in (unless `authenticate` is false).
    func connect(authenticate shouldAuthenticate: Bool = true) async throws {
        let implicit = configuration.security == .implicitTLS
        try await transport.open(tls: implicit)
        isSecure = implicit
        try await expect(readReply(timeout: configuration.commandTimeout), 220)
        try await ehlo()

        if !isSecure {
            guard capabilities["STARTTLS"] != nil else { throw SMTPError.insecureConnection }
            try await expect(command("STARTTLS"), 220)
            buffer.removeAll()
            try await transport.startTLS()
            isSecure = true
            try await ehlo()
        }

        if shouldAuthenticate {
            try await authenticate()
        }
    }

    private func ehlo() async throws {
        let reply = try await command("EHLO \(configuration.clientName)")
        try expect(reply, 250)
        capabilities = Self.parseCapabilities(reply)
    }

    static func parseCapabilities(_ reply: SMTPReply) -> [String: String] {
        var result: [String: String] = [:]
        // the first line is the greeting
        for line in reply.lines.dropFirst() {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard let keyword = parts.first?.uppercased() else { continue }
            result[keyword] = parts.count > 1 ? parts[1] : ""
        }
        return result
    }

    private func authenticate() async throws {
        guard isSecure else { throw SMTPError.insecureConnection }
        let mechanisms = Set((capabilities["AUTH"] ?? "").uppercased().split(separator: " ").map(String.init))
        let username = configuration.username
        let password = configuration.password

        if mechanisms.contains("PLAIN") || mechanisms.isEmpty {
            let token = Data("\0\(username)\0\(password)".utf8).base64EncodedString()
            let reply = try await command("AUTH PLAIN \(token)")
            try checkAuthentication(reply)
        } else if mechanisms.contains("LOGIN") {
            let first = try await command("AUTH LOGIN")
            guard first.code == 334 else { return try checkAuthentication(first) }
            let second = try await command(Data(username.utf8).base64EncodedString())
            guard second.code == 334 else { return try checkAuthentication(second) }
            let reply = try await command(Data(password.utf8).base64EncodedString())
            try checkAuthentication(reply)
        } else {
            throw SMTPError.unsupportedAuthentication
        }
    }

    private func checkAuthentication(_ reply: SMTPReply) throws {
        if reply.code == 235 { return }
        if reply.code == 535 || reply.code == 534 || reply.code == 530 {
            throw SMTPError.authenticationFailed(reply.message)
        }
        throw SMTPError.rejected(code: reply.code, message: reply.message)
    }

    /// Sends one message whose complete RFC 5322 source is in `messageURL`.
    func send(
        from sender: String,
        to recipients: [String],
        messageURL: URL,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        let size = (try? messageURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        var mailFrom = "MAIL FROM:<\(sender)>"
        if let limitText = capabilities["SIZE"] {
            if let limit = Int(limitText), limit > 0, size > limit {
                throw SMTPError.messageTooLarge(limit: limit)
            }
            mailFrom += " SIZE=\(size)"
        }
        try await expect(command(mailFrom), 250)
        for recipient in recipients {
            let reply = try await command("RCPT TO:<\(recipient)>")
            guard reply.code == 250 || reply.code == 251 else {
                throw SMTPError.rejected(code: reply.code, message: reply.message)
            }
        }
        try await expect(command("DATA"), 354)

        let handle = try FileHandle(forReadingFrom: messageURL)
        defer { try? handle.close() }
        var stuffer = SMTPDotStuffer()
        var sent = 0
        while true {
            try Task.checkCancellation()
            let chunk = try handle.read(upToCount: 256 * 1024) ?? Data()
            if chunk.isEmpty { break }
            try await transport.write(stuffer.stuff(chunk), timeout: configuration.writeTimeout)
            sent += chunk.count
            if size > 0 {
                progress?(min(1, Double(sent) / Double(size)))
            }
        }
        try await transport.write(stuffer.terminator(), timeout: configuration.writeTimeout)
        let reply = try await readReply(timeout: configuration.dataTimeout)
        if reply.code == 552 {
            throw SMTPError.messageTooLarge(limit: Int(capabilities["SIZE"] ?? "") ?? 0)
        }
        try expect(reply, 250)
    }

    func quit() async {
        _ = try? await command("QUIT")
        transport.close()
    }

    func close() {
        transport.close()
    }

    // MARK: Protocol

    @discardableResult
    private func command(_ line: String) async throws -> SMTPReply {
        try Task.checkCancellation()
        try await transport.write(Data((line + "\r\n").utf8), timeout: configuration.commandTimeout)
        return try await readReply(timeout: configuration.commandTimeout)
    }

    private func expect(_ reply: SMTPReply, _ code: Int) throws {
        guard reply.code == code else {
            throw SMTPError.rejected(code: reply.code, message: reply.message)
        }
    }

    private func readLine(timeout: TimeInterval) async throws -> String {
        while true {
            if let range = buffer.range(of: Data("\n".utf8)) {
                var lineData = buffer.subdata(in: buffer.startIndex..<range.lowerBound)
                buffer.removeSubrange(buffer.startIndex..<range.upperBound)
                if lineData.last == UInt8(ascii: "\r") {
                    lineData.removeLast()
                }
                return String(bytes: lineData, encoding: .utf8) ?? String(bytes: lineData, encoding: .isoLatin1) ?? ""
            }
            guard buffer.count < 64 * 1024 else { throw SMTPError.protocolError("reply line too long") }
            let data = try await transport.read(timeout: timeout)
            if data.isEmpty {
                throw SMTPError.connectionFailed("connection closed by server")
            }
            buffer.append(data)
        }
    }

    func readReply(timeout: TimeInterval) async throws -> SMTPReply {
        var lines: [String] = []
        var code = 0
        while true {
            let line = try await readLine(timeout: timeout)
            let digits = line.prefix(3)
            guard digits.count == 3, let lineCode = Int(digits) else {
                throw SMTPError.protocolError("unexpected reply: \(line.prefix(80))")
            }
            if lines.isEmpty {
                code = lineCode
            } else if lineCode != code {
                throw SMTPError.protocolError("mixed reply codes")
            }
            let separator = line.dropFirst(3).first
            lines.append(String(line.dropFirst(4)))
            if separator != "-" {
                return SMTPReply(code: code, lines: lines)
            }
            guard lines.count < 200 else { throw SMTPError.protocolError("reply too long") }
        }
    }
}

/// Doubles a leading dot on every line (RFC 5321 §4.5.2), across chunk boundaries.
struct SMTPDotStuffer {
    private var atLineStart = true
    private var endsWithCRLF = true
    private var previous: UInt8 = 0

    mutating func stuff(_ chunk: Data) -> Data {
        var output = Data()
        output.reserveCapacity(chunk.count + 16)
        for byte in chunk {
            if atLineStart && byte == UInt8(ascii: ".") {
                output.append(UInt8(ascii: "."))
            }
            output.append(byte)
            atLineStart = byte == UInt8(ascii: "\n")
            previous = byte
        }
        if !chunk.isEmpty {
            endsWithCRLF = previous == UInt8(ascii: "\n")
        }
        return output
    }

    /// The end-of-data marker, preceded by a line break when the message does not end with one.
    func terminator() -> Data {
        Data(((endsWithCRLF ? "" : "\r\n") + ".\r\n").utf8)
    }
}
