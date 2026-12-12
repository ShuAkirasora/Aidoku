//
//  SMTPTransport.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — byte stream under the SMTP client: a TCP connection with TLS from the
//  start (implicit, port 465) or upgraded later (STARTTLS, port 587).
//

import Foundation

protocol SMTPTransport: AnyObject, Sendable {
    /// Opens the connection; with `tls` the TLS handshake starts before the first byte is exchanged.
    func open(tls: Bool) async throws
    /// Upgrades the connection to TLS (after a `220` reply to STARTTLS).
    func startTLS() async throws
    func write(_ data: Data, timeout: TimeInterval) async throws
    /// Reads whatever is available (at least one byte); empty data means the server closed the connection.
    func read(timeout: TimeInterval) async throws -> Data
    func close()
}

final class StreamTaskSMTPTransport: NSObject, SMTPTransport, @unchecked Sendable {
    let host: String
    let port: Int

    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionStreamTask?

    init(host: String, port: Int) {
        self.host = host
        self.port = port
    }

    private var streamTask: URLSessionStreamTask {
        get throws {
            lock.lock()
            defer { lock.unlock() }
            guard let task else { throw SMTPError.connectionFailed("not connected") }
            return task
        }
    }

    func open(tls: Bool) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 60 * 60
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration)
        let task = session.streamTask(withHostName: host, port: port)
        setConnection(session: session, task: task)
        if tls {
            task.startSecureConnection()
        }
        task.resume()
    }

    private func setConnection(session: URLSession, task: URLSessionStreamTask) {
        lock.lock()
        defer { lock.unlock() }
        self.session = session
        self.task = task
    }

    func startTLS() async throws {
        try streamTask.startSecureConnection()
    }

    func write(_ data: Data, timeout: TimeInterval) async throws {
        let task = try streamTask
        try await Self.withWatchdog(timeout, task: task) {
            try await Self.write(data, timeout: timeout, task: task)
        }
    }

    private static func write(_ data: Data, timeout: TimeInterval, task: URLSessionStreamTask) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                task.write(data, timeout: timeout) { error in
                    if let error {
                        continuation.resume(throwing: SMTPError(transportError: error))
                    } else {
                        continuation.resume()
                    }
                }
            }
        } onCancel: {
            task.cancel()
        }
    }

    func read(timeout: TimeInterval) async throws -> Data {
        let task = try streamTask
        return try await Self.withWatchdog(timeout, task: task) {
            try await Self.read(timeout: timeout, task: task)
        }
    }

    private static func read(timeout: TimeInterval, task: URLSessionStreamTask) async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                task.readData(ofMinLength: 1, maxLength: 64 * 1024, timeout: timeout) { data, atEOF, error in
                    if let error {
                        continuation.resume(throwing: SMTPError(transportError: error))
                    } else if let data, !data.isEmpty {
                        continuation.resume(returning: data)
                    } else if atEOF {
                        continuation.resume(returning: Data())
                    } else {
                        continuation.resume(throwing: SMTPError.timeout)
                    }
                }
            }
        } onCancel: {
            task.cancel()
        }
    }

    /// The stream task's own timeouts do not always fire (e.g. while a TLS upgrade stalls), so every
    /// operation is also raced against a timer that tears the connection down.
    private static func withWatchdog<T: Sendable>(
        _ timeout: TimeInterval,
        task: URLSessionStreamTask,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64((timeout + 5) * 1_000_000_000))
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw SMTPError.timeout }
            guard let result = first else {
                task.cancel()
                throw SMTPError.timeout
            }
            return result
        }
    }

    func close() {
        lock.lock()
        let task = task
        let session = session
        self.task = nil
        self.session = nil
        lock.unlock()
        task?.closeWrite()
        task?.cancel()
        session?.invalidateAndCancel()
    }
}
