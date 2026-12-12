//
//  KindleExportErrors.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — user-facing messages of export and mail errors.
//

import Foundation

enum KindleExportError: Error, Equatable {
    case nothingDownloaded
    case interrupted
}

enum KindleErrorMessages {
    static func message(for error: Error) -> String {
        if let problem = error as? KindleMailConfiguration.Problem {
            switch problem {
                case .missingKindleAddress: return KindleL10n.string("KINDLE_ERROR_NO_KINDLE_ADDRESS")
                case .missingAccount: return KindleL10n.string("KINDLE_ERROR_NO_ACCOUNT")
                case .missingPassword: return KindleL10n.string("KINDLE_ERROR_NO_PASSWORD")
                case let .invalidAddress(address): return KindleL10n.format("KINDLE_ERROR_INVALID_ADDRESS", address)
            }
        }
        if let error = error as? SMTPError {
            switch error {
                case .authenticationFailed: return KindleL10n.string("KINDLE_ERROR_AUTH")
                case .timeout: return KindleL10n.string("KINDLE_ERROR_TIMEOUT")
                case let .connectionFailed(detail): return KindleL10n.format("KINDLE_ERROR_CONNECTION", detail)
                case let .tlsFailed(detail): return KindleL10n.format("KINDLE_ERROR_TLS", detail)
                case .insecureConnection: return KindleL10n.string("KINDLE_ERROR_INSECURE")
                case .unsupportedAuthentication: return KindleL10n.string("KINDLE_ERROR_AUTH_UNSUPPORTED")
                case .messageTooLarge: return KindleL10n.string("KINDLE_ERROR_TOO_LARGE")
                case let .rejected(code, message): return KindleL10n.format("KINDLE_ERROR_REJECTED", code, message)
                case let .protocolError(detail): return KindleL10n.format("KINDLE_ERROR_PROTOCOL", detail)
                case .cancelled: return KindleL10n.string("KINDLE_STATUS_CANCELLED")
            }
        }
        if let error = error as? KindleAssemblyError {
            switch error {
                case .noPages: return KindleL10n.string("KINDLE_ERROR_NO_PAGES")
                case .bookTooLarge: return KindleL10n.string("KINDLE_ERROR_BOOK_TOO_LARGE")
            }
        }
        if let error = error as? KindleExportError {
            switch error {
                case .nothingDownloaded: return KindleL10n.string("KINDLE_ERROR_NOT_DOWNLOADED")
                case .interrupted: return KindleL10n.string("KINDLE_ERROR_INTERRUPTED")
            }
        }
        return error.localizedDescription
    }
}
