//
//  KindleMailer.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — sends a book to the Kindle address with the configured SMTP account.
//

import Foundation

struct KindleMailConfiguration: Sendable, Hashable {
    var smtp: SMTPConfiguration
    var from: String
    var kindleAddress: String

    enum Problem: Error, Equatable {
        case missingKindleAddress
        case missingAccount
        case missingPassword
        case invalidAddress(String)

        /// Nothing (or not enough) has been entered yet, as opposed to a wrong entry.
        var isMissingSetup: Bool {
            switch self {
                case .missingKindleAddress, .missingAccount, .missingPassword: true
                case .invalidAddress: false
            }
        }
    }

    /// Reads the settings and the keychain.
    static func current() throws -> KindleMailConfiguration {
        let settings = AppSettings.kindle
        let kindle = settings.kindleAddress.get().trimmingCharacters(in: .whitespacesAndNewlines)
        let username = settings.smtpUsername.get().trimmingCharacters(in: .whitespacesAndNewlines)
        let host = settings.smtpHost.get().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kindle.isEmpty else { throw Problem.missingKindleAddress }
        guard !username.isEmpty, !host.isEmpty else { throw Problem.missingAccount }
        guard var password = KindleCredentials.password else { throw Problem.missingPassword }
        // Google shows app passwords in groups of four separated by spaces
        if host.lowercased().hasSuffix("gmail.com") || host.lowercased().hasSuffix("googlemail.com") {
            password = password.replacingOccurrences(of: " ", with: "")
        }
        let fromSetting = settings.fromAddress.get().trimmingCharacters(in: .whitespacesAndNewlines)
        let from = fromSetting.isEmpty ? username : fromSetting
        for address in [kindle, from] where !isValidAddress(address) {
            throw Problem.invalidAddress(address)
        }
        return KindleMailConfiguration(
            smtp: SMTPConfiguration(
                host: host,
                port: settings.smtpPort.get(),
                security: settings.smtpSecurity.get(),
                username: username,
                password: password
            ),
            from: from,
            kindleAddress: kindle
        )
    }

    static func isValidAddress(_ address: String) -> Bool {
        let parts = address.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."), !parts[1].hasPrefix("."), !parts[1].hasSuffix(".") else {
            return false
        }
        return !address.contains(where: { $0.isWhitespace || $0 == "<" || $0 == ">" || $0 == "," || $0 == ";" })
    }
}

enum KindleMailer {
    typealias ClientFactory = @Sendable (SMTPConfiguration) -> SMTPClient

    static let defaultFactory: ClientFactory = { SMTPClient(configuration: $0) }

    /// Connects and logs in only.
    static func testConnection(_ configuration: KindleMailConfiguration, factory: ClientFactory = defaultFactory) async throws {
        let client = factory(configuration.smtp)
        do {
            try await client.connect()
            await client.quit()
        } catch {
            client.close()
            throw error
        }
    }

    /// Sends a mail without attachment to `recipient` (the sender itself for the settings test).
    static func sendTestMail(
        _ configuration: KindleMailConfiguration,
        to recipient: String,
        workDirectory: URL,
        factory: ClientFactory = defaultFactory
    ) async throws {
        let message = MIMEMessage(
            from: configuration.from,
            fromName: "Aidoku",
            to: [recipient],
            subject: KindleL10n.string("KINDLE_TEST_MAIL_SUBJECT"),
            body: KindleL10n.string("KINDLE_TEST_MAIL_BODY")
        )
        try await send(message, configuration: configuration, workDirectory: workDirectory, factory: factory)
    }

    static func sendBook(
        _ book: KindleBuiltBook,
        configuration: KindleMailConfiguration,
        workDirectory: URL,
        factory: ClientFactory = defaultFactory,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        let message = MIMEMessage(
            from: configuration.from,
            fromName: "Aidoku",
            to: [configuration.kindleAddress],
            // Send to Kindle takes the title from the EPUB; the subject is only for the sender's records
            subject: book.title,
            body: book.title,
            attachment: MIMEAttachment(fileURL: book.url, fileName: KindleBookNaming.fileName(book.title), mimeType: "application/epub+zip")
        )
        try await send(message, configuration: configuration, workDirectory: workDirectory, factory: factory, progress: progress)
    }

    private static func send(
        _ message: MIMEMessage,
        configuration: KindleMailConfiguration,
        workDirectory: URL,
        factory: ClientFactory,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        let messageURL = workDirectory.appendingPathComponent("message-\(UUID().uuidString).eml")
        defer { try? FileManager.default.removeItem(at: messageURL) }
        try MIMEMessageWriter.write(message, to: messageURL)

        let client = factory(configuration.smtp)
        do {
            try await client.connect()
            try await client.send(from: configuration.from, to: message.to, messageURL: messageURL, progress: progress)
            await client.quit()
        } catch {
            client.close()
            throw error
        }
    }
}
