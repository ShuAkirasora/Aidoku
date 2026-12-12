//
//  KindleMailTests.swift
//  AidokuTests
//
//  LOCAL PATCH: kindle — MIME writer and SMTP client against a scripted in-memory server.
//

import Foundation
import Testing
@testable import Aidoku

/// A scripted SMTP server behind the transport protocol.
final class MockSMTPServer: @unchecked Sendable {
    struct Behavior {
        var offersStartTLS = true
        var authMechanisms = "PLAIN LOGIN"
        var username = "reader@example.com"
        var password = "app-password"
        var sizeLimit: Int?
        /// Connections that time out before the greeting.
        var failingConnections = 0
        /// Messages answered with a temporary error after the final dot.
        var temporaryDataFailures = 0
        /// Seconds to wait before accepting a message.
        var acceptDelay: TimeInterval = 0
    }

    private let lock = NSLock()
    private var _behavior: Behavior
    private var _messages: [Data] = []
    private var _commands: [String] = []
    private var _connections = 0
    private var _tlsUpgrades = 0

    init(_ behavior: Behavior = .init()) {
        _behavior = behavior
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    var behavior: Behavior { locked { _behavior } }
    var messages: [Data] { locked { _messages } }
    var commands: [String] { locked { _commands } }
    var connections: Int { locked { _connections } }
    var tlsUpgrades: Int { locked { _tlsUpgrades } }

    fileprivate func connect() -> Bool {
        locked {
            _connections += 1
            if _behavior.failingConnections > 0 {
                _behavior.failingConnections -= 1
                return false
            }
            return true
        }
    }

    fileprivate func record(_ command: String) { locked { _commands.append(command) } }
    fileprivate func upgraded() { locked { _tlsUpgrades += 1 } }

    fileprivate func receive(_ message: Data) -> Bool {
        locked {
            if _behavior.temporaryDataFailures > 0 {
                _behavior.temporaryDataFailures -= 1
                return false
            }
            _messages.append(message)
            return true
        }
    }

    func client(_ configuration: SMTPConfiguration) -> SMTPClient {
        SMTPClient(configuration: configuration, transport: MockSMTPTransport(server: self))
    }

    var factory: KindleMailer.ClientFactory {
        { [self] configuration in client(configuration) }
    }
}

final class MockSMTPTransport: SMTPTransport, @unchecked Sendable {
    private enum AuthState { case none, loginUser, loginPassword }

    let server: MockSMTPServer
    private let lock = NSLock()
    private var output = Data()
    private var pending = Data()
    private var secure = false
    private var inData = false
    private var message = Data()
    private var authState = AuthState.none

    init(server: MockSMTPServer) {
        self.server = server
    }

    func open(tls: Bool) async throws {
        guard server.connect() else { throw SMTPError.timeout }
        withLock {
            secure = tls
            reply("220 mock.example ESMTP ready")
        }
    }

    func startTLS() async throws {
        withLock { secure = true }
        server.upgraded()
    }

    func write(_ data: Data, timeout _: TimeInterval) async throws {
        let delay = withLock { () -> TimeInterval in
            pending.append(data)
            var accepted = false
            while let range = pending.range(of: Data("\r\n".utf8)) {
                let line = String(bytes: pending[pending.startIndex..<range.lowerBound], encoding: .utf8) ?? ""
                pending.removeSubrange(pending.startIndex..<range.upperBound)
                if handle(line) { accepted = true }
            }
            return accepted ? server.behavior.acceptDelay : 0
        }
        if delay > 0 {
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
    }

    func read(timeout _: TimeInterval) async throws -> Data {
        try withLock {
            guard !output.isEmpty else { throw SMTPError.protocolError("mock: no reply queued") }
            defer { output.removeAll() }
            return output
        }
    }

    func close() {}

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func reply(_ line: String) {
        output.append(Data((line + "\r\n").utf8))
    }

    /// Returns true when a message was accepted.
    private func handle(_ line: String) -> Bool {
        let behavior = server.behavior
        if inData {
            if line == "." {
                inData = false
                if server.receive(message) {
                    reply("250 2.0.0 OK queued")
                    return true
                }
                reply("451 4.3.0 try again later")
                return false
            }
            // undo dot-stuffing
            let unstuffed = line.hasPrefix("..") ? String(line.dropFirst()) : line
            message.append(Data((unstuffed + "\r\n").utf8))
            return false
        }
        switch authState {
            case .loginUser:
                authState = .loginPassword
                server.record("AUTH LOGIN user \(decode(line))")
                reply("334 UGFzc3dvcmQ6")
                return false
            case .loginPassword:
                authState = .none
                reply(decode(line) == behavior.password ? "235 2.7.0 Accepted" : "535 5.7.8 Username and Password not accepted")
                return false
            case .none:
                break
        }
        let upper = line.uppercased()
        server.record(upper.hasPrefix("AUTH PLAIN") ? "AUTH PLAIN" : line)
        if upper.hasPrefix("EHLO") {
            var lines = ["mock.example at your service"]
            if !secure && behavior.offersStartTLS { lines.append("STARTTLS") }
            if secure && !behavior.authMechanisms.isEmpty { lines.append("AUTH \(behavior.authMechanisms)") }
            if let limit = behavior.sizeLimit { lines.append("SIZE \(limit)") }
            lines.append("8BITMIME")
            for (index, text) in lines.enumerated() {
                reply("250\(index == lines.count - 1 ? " " : "-")\(text)")
            }
        } else if upper == "STARTTLS" {
            reply("220 2.0.0 Ready to start TLS")
        } else if upper.hasPrefix("AUTH PLAIN ") {
            let parts = decode(String(line.dropFirst(11))).split(separator: "\0", omittingEmptySubsequences: false)
            let ok = parts.count == 3 && parts[1] == behavior.username && parts[2] == behavior.password
            reply(ok ? "235 2.7.0 Accepted" : "535 5.7.8 Username and Password not accepted")
        } else if upper == "AUTH LOGIN" {
            authState = .loginUser
            reply("334 VXNlcm5hbWU6")
        } else if upper.hasPrefix("MAIL FROM:") || upper.hasPrefix("RCPT TO:") {
            reply("250 2.1.0 OK")
        } else if upper == "DATA" {
            inData = true
            message = Data()
            reply("354 Go ahead")
        } else if upper == "QUIT" {
            reply("221 2.0.0 closing connection")
        } else {
            reply("502 5.5.1 Unrecognized command")
        }
        return false
    }

    private func decode(_ base64: String) -> String {
        Data(base64Encoded: base64).flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
    }
}

extension SMTPConfiguration {
    static func mock(security: KindleSMTPSecurity = .implicitTLS, password: String = "app-password") -> SMTPConfiguration {
        SMTPConfiguration(host: "mock.example", port: 465, security: security, username: "reader@example.com", password: password)
    }
}

/// Decodes the parts of a mail written by `MIMEMessageWriter`.
enum MIMETestParser {
    static func split(_ message: Data) -> (headers: String, body: String) {
        let text = String(bytes: message, encoding: .utf8) ?? ""
        guard let range = text.range(of: "\r\n\r\n") else { return (text, "") }
        return (String(text[..<range.lowerBound]), String(text[range.upperBound...]))
    }

    static func boundary(_ headers: String) -> String? {
        guard let range = headers.range(of: "boundary=\"") else { return nil }
        let rest = headers[range.upperBound...]
        return rest.firstIndex(of: "\"").map { String(rest[..<$0]) }
    }

    /// The decoded body of every part, with its headers.
    static func parts(_ message: Data) -> [(headers: String, data: Data)] {
        let (headers, body) = split(message)
        guard let boundary = boundary(headers) else { return [] }
        return body.components(separatedBy: "--\(boundary)").dropFirst().compactMap { chunk in
            guard !chunk.hasPrefix("--"), let range = chunk.range(of: "\r\n\r\n") else { return nil }
            let partHeaders = String(chunk[..<range.lowerBound])
            let base64 = chunk[range.upperBound...].replacingOccurrences(of: "\r\n", with: "")
            return (partHeaders, Data(base64Encoded: base64) ?? Data())
        }
    }
}

@Suite struct MIMEMessageWriterTests {
    @Test("Attachment round-trips through base64 lines of at most 76 characters")
    func attachmentRoundTrip() throws {
        var bytes = [UInt8](repeating: 0, count: 300_001)
        for index in bytes.indices { bytes[index] = UInt8(truncatingIfNeeded: index &* 31 &+ 7) }
        let payload = Data(bytes)
        let attachmentURL = KindleTestSupport.temporaryURL(ext: "epub")
        try payload.write(to: attachmentURL)
        defer { try? FileManager.default.removeItem(at: attachmentURL) }

        let message = MIMEMessage(
            from: "reader@example.com",
            fromName: "Aidoku",
            to: ["someone@kindle.com"],
            subject: "西游记 第1–3章 (1/2)",
            body: "西游记 第1–3章",
            attachment: MIMEAttachment(fileURL: attachmentURL, fileName: "西游记 第1–3章 (1_2).epub", mimeType: "application/epub+zip")
        )
        let url = KindleTestSupport.temporaryURL(ext: "eml")
        try MIMEMessageWriter.write(message, to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let data = try Data(contentsOf: url)
        let text = try #require(String(bytes: data, encoding: .utf8))

        for line in text.components(separatedBy: "\r\n") {
            #expect(line.utf8.count <= 78, "line too long: \(line.prefix(40))")
            #expect(!line.hasPrefix("."))
        }
        #expect(!text.replacingOccurrences(of: "\r\n", with: "").contains("\n"))

        let (headers, _) = MIMETestParser.split(data)
        #expect(headers.contains("Subject: =?UTF-8?B?"))
        #expect(headers.contains("To: someone@kindle.com"))
        #expect(headers.contains("MIME-Version: 1.0"))
        let parts = MIMETestParser.parts(data)
        #expect(parts.count == 2)
        #expect(String(bytes: parts[0].data, encoding: .utf8) == "西游记 第1–3章")
        let attachment = try #require(parts.last)
        #expect(attachment.headers.contains("application/epub+zip"))
        #expect(attachment.headers.contains("filename*0*=UTF-8''"))
        #expect(attachment.data == payload)

        // the size estimate used for planning is close to the real size
        let estimate = MIMEMessageWriter.encodedSize(attachmentBytes: payload.count)
        #expect(abs(estimate - data.count) < 4096)
    }

    @Test("Encoded subject words decode back to the original text")
    func encodedWords() {
        let subject = "一二三四五六七八九十一二三四五六七八九十一二三四五六七八九十 (2/3)"
        let encoded = MIMEMessageWriter.encodedWord(subject, prefixLength: 9)
        let decoded = encoded.components(separatedBy: "\r\n ").map { word -> String in
            let base64 = word.dropFirst("=?UTF-8?B?".count).dropLast(2)
            return Data(base64Encoded: String(base64)).flatMap { String(bytes: $0, encoding: .utf8) } ?? "?"
        }.joined()
        #expect(decoded == subject)
        for line in encoded.components(separatedBy: "\r\n ") {
            #expect(line.count + 9 <= 76)
        }
        #expect(MIMEMessageWriter.encodedWord("Plain ASCII") == "Plain ASCII")
    }

    @Test("Attachment budget leaves room for encoding")
    func budget() {
        let limit = 25_000_000
        let maximum = MIMEMessageWriter.maxAttachmentBytes(mailLimit: limit)
        #expect(MIMEMessageWriter.encodedSize(attachmentBytes: maximum, overhead: 64 * 1024) <= limit)
        #expect(maximum > 18_000_000)
        #expect(KindleVolumePlanner.budget(mailLimit: limit) <= maximum)
    }

    @Test("ASCII fallback file names keep the extension")
    func asciiFallback() {
        #expect(MIMEMessageWriter.asciiFallback("西游记 第1章.epub") == "_ _1_.epub")
        #expect(MIMEMessageWriter.asciiFallback("Book \"One\".epub") == "Book _One_.epub")
    }
}

@Suite struct SMTPClientTests {
    private func messageFile(_ text: String) throws -> URL {
        let url = KindleTestSupport.temporaryURL(ext: "eml")
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test("Implicit TLS, AUTH PLAIN and a dot-stuffed message")
    func implicitTLS() async throws {
        let server = MockSMTPServer()
        let client = server.client(.mock())
        try await client.connect()
        let url = try messageFile("Subject: x\r\n\r\n.leading dot\r\nnormal\r\n..two dots")
        defer { try? FileManager.default.removeItem(at: url) }
        try await client.send(from: "reader@example.com", to: ["a@kindle.com"], messageURL: url)
        await client.quit()

        #expect(server.tlsUpgrades == 0)
        #expect(server.commands.contains("AUTH PLAIN"))
        #expect(server.commands.contains("MAIL FROM:<reader@example.com>"))
        #expect(server.commands.contains("RCPT TO:<a@kindle.com>"))
        let received = try #require(server.messages.first)
        #expect(String(bytes: received, encoding: .utf8) == "Subject: x\r\n\r\n.leading dot\r\nnormal\r\n..two dots\r\n")
    }

    @Test("STARTTLS upgrades before logging in")
    func startTLS() async throws {
        let server = MockSMTPServer()
        let client = server.client(.mock(security: .startTLS))
        try await client.connect()
        await client.quit()
        #expect(server.tlsUpgrades == 1)
        let commands = server.commands
        let startTLS = try #require(commands.firstIndex(of: "STARTTLS"))
        let auth = try #require(commands.firstIndex(of: "AUTH PLAIN"))
        #expect(startTLS < auth)
        #expect(commands.filter { $0.hasPrefix("EHLO") }.count == 2)
    }

    @Test("Without STARTTLS the password is never sent")
    func refusesPlainText() async throws {
        let server = MockSMTPServer(.init(offersStartTLS: false))
        let client = server.client(.mock(security: .startTLS))
        await #expect(throws: SMTPError.insecureConnection) {
            try await client.connect()
        }
        #expect(!server.commands.contains { $0.hasPrefix("AUTH") })
    }

    @Test("AUTH LOGIN is used when PLAIN is not offered")
    func authLogin() async throws {
        let server = MockSMTPServer(.init(authMechanisms: "LOGIN XOAUTH2"))
        let client = server.client(.mock())
        try await client.connect()
        await client.quit()
        #expect(server.commands.contains("AUTH LOGIN"))
        #expect(server.commands.contains("AUTH LOGIN user reader@example.com"))
    }

    @Test("A wrong password is reported as an authentication failure, not retried")
    func wrongPassword() async throws {
        let server = MockSMTPServer()
        let client = server.client(.mock(password: "wrong"))
        do {
            try await client.connect()
            Issue.record("expected failure")
        } catch let error as SMTPError {
            guard case .authenticationFailed = error else {
                Issue.record("unexpected \(error)")
                return
            }
            #expect(!error.isTransient)
            #expect(KindleErrorMessages.message(for: error) == KindleL10n.string("KINDLE_ERROR_AUTH"))
        }
    }

    @Test("Messages above the advertised SIZE are refused before DATA")
    func sizeLimit() async throws {
        let server = MockSMTPServer(.init(sizeLimit: 10))
        let client = server.client(.mock())
        try await client.connect()
        let url = try messageFile("Subject: too big\r\n\r\nbody body body")
        defer { try? FileManager.default.removeItem(at: url) }
        await #expect(throws: SMTPError.messageTooLarge(limit: 10)) {
            try await client.send(from: "reader@example.com", to: ["a@kindle.com"], messageURL: url)
        }
        #expect(!server.commands.contains("DATA"))
    }

    @Test("Multi-line replies and capabilities are parsed")
    func capabilities() {
        let reply = SMTPReply(code: 250, lines: ["smtp.example greets you", "SIZE 35882577", "AUTH LOGIN PLAIN XOAUTH2", "8BITMIME"])
        let capabilities = SMTPClient.parseCapabilities(reply)
        #expect(capabilities["SIZE"] == "35882577")
        #expect(capabilities["AUTH"] == "LOGIN PLAIN XOAUTH2")
        #expect(capabilities["8BITMIME"] == "")
        #expect(capabilities["SMTP.EXAMPLE"] == nil)
    }

    @Test("Temporary and permanent errors")
    func transience() {
        #expect(SMTPError.timeout.isTransient)
        #expect(SMTPError.connectionFailed("x").isTransient)
        #expect(SMTPError.rejected(code: 451, message: "later").isTransient)
        #expect(!SMTPError.rejected(code: 550, message: "no").isTransient)
        #expect(!SMTPError.messageTooLarge(limit: 1).isTransient)
        #expect(!SMTPError.insecureConnection.isTransient)
    }

    @Test("Dot stuffing works across chunk boundaries")
    func dotStuffer() {
        var stuffer = SMTPDotStuffer()
        var output = stuffer.stuff(Data("a\r".utf8))
        output += stuffer.stuff(Data("\n.b\r\n".utf8))
        output += stuffer.stuff(Data(".".utf8))
        output += stuffer.terminator()
        #expect(String(bytes: output, encoding: .utf8) == "a\r\n..b\r\n..\r\n.\r\n")
    }

    @Test("Mail configuration checks addresses")
    func addresses() {
        #expect(KindleMailConfiguration.isValidAddress("name@kindle.com"))
        #expect(!KindleMailConfiguration.isValidAddress("name@kindle"))
        #expect(!KindleMailConfiguration.isValidAddress("name kindle@kindle.com"))
        #expect(!KindleMailConfiguration.isValidAddress("@kindle.com"))
        #expect(!KindleMailConfiguration.isValidAddress("a@b.com>, c@d.com"))
    }
}

@Suite struct KeychainStoreTests {
    @Test("Values are stored, replaced and removed")
    func roundTrip() throws {
        let store = KeychainStore(service: "app.aidoku.tests.\(UUID().uuidString)")
        let account = "smtp-password"
        defer { try? store.remove(account) }
        #expect(store.string(for: account) == nil)
        try store.set("first", for: account)
        #expect(store.string(for: account) == "first")
        try store.set("second 密码", for: account)
        #expect(store.string(for: account) == "second 密码")
        try store.remove(account)
        #expect(store.string(for: account) == nil)
        // removing a missing item is not an error
        try store.remove(account)
    }
}

/// Opt-in check of the real network path (TLS handshakes of URLSessionStreamTask) against a
/// public SMTP server: reads the greeting and capabilities, never logs in or sends anything.
/// Run with `TEST_RUNNER_KINDLE_SMTP_PROBE_HOST=smtp.gmail.com`.
@Suite struct SMTPLiveProbeTests {
    private static let host = ProcessInfo.processInfo.environment["KINDLE_SMTP_PROBE_HOST"]

    @Test("Implicit TLS on port 465 and STARTTLS on port 587", .enabled(if: host != nil))
    func probe() async throws {
        let host = try #require(Self.host)
        for (port, security) in [(465, KindleSMTPSecurity.implicitTLS), (587, .startTLS)] {
            let transport = RecordingTransport(StreamTaskSMTPTransport(host: host, port: port))
            var configuration = SMTPConfiguration(host: host, port: port, security: security, username: "", password: "")
            configuration.commandTimeout = 20
            let client = SMTPClient(configuration: configuration, transport: transport)
            do {
                try await client.connect(authenticate: false)
            } catch {
                Issue.record("port \(port): \(error) — \(transport.log.joined(separator: " / "))")
                client.close()
                continue
            }
            #expect(client.isSecure)
            #expect(client.capabilities["AUTH"]?.contains("PLAIN") == true, "port \(port)")
            await client.quit()
        }
    }
}

/// Records what goes over a transport, for diagnosing the live probe.
final class RecordingTransport: SMTPTransport, @unchecked Sendable {
    private let inner: SMTPTransport
    private let lock = NSLock()
    private var entries: [String] = []

    init(_ inner: SMTPTransport) {
        self.inner = inner
    }

    var log: [String] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    private func add(_ entry: String) {
        lock.lock()
        entries.append(entry)
        lock.unlock()
    }

    func open(tls: Bool) async throws {
        add("open tls=\(tls)")
        try await inner.open(tls: tls)
    }

    func startTLS() async throws {
        add("startTLS")
        try await inner.startTLS()
    }

    func write(_ data: Data, timeout: TimeInterval) async throws {
        add("C: " + (String(bytes: data.prefix(40), encoding: .utf8) ?? "?").trimmingCharacters(in: .newlines))
        try await inner.write(data, timeout: timeout)
    }

    func read(timeout: TimeInterval) async throws -> Data {
        do {
            let data = try await inner.read(timeout: timeout)
            add("S: " + (data.isEmpty ? "<EOF>" : (String(bytes: data.prefix(60), encoding: .utf8) ?? "?")))
            return data
        } catch {
            add("read error \(error)")
            throw error
        }
    }

    func close() {
        inner.close()
    }
}
