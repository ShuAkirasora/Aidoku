//
//  KindleExportJob.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — a queued export: which chapters of which series, how to build them,
//  and how far sending got. Persisted as JSON so the jobs list survives relaunches.
//

import Foundation

struct KindleExportChapter: Codable, Sendable, Hashable {
    var key: String
    var title: String?
    var chapterNumber: Float?
    var volumeNumber: Float?
    /// Position in the source's chapter list (0 = first listed, usually the newest).
    var sourceOrder: Int?
}

struct KindleExportPart: Codable, Sendable, Hashable {
    enum Delivery: String, Codable, Sendable {
        /// Small enough for one mail: sent to the Kindle address.
        case mail
        /// Kept as a file for the user to save and import by hand.
        case file
    }

    enum ExportReason: String, Codable, Sendable {
        /// Bigger than the mail size limit.
        case tooLarge
        /// No mail account set up.
        case mailNotConfigured
    }

    var title: String
    var fileName: String
    var bytes: Int
    var delivery: Delivery = .mail
    /// Mailed successfully.
    var sent = false
    /// Why the book was exported instead of mailed (set once it is exported).
    var exportReason: ExportReason?
    /// Name of the exported file in the job's export folder.
    var exportedFileName: String?

    var isExported: Bool { exportedFileName != nil }
    var isDelivered: Bool { sent || isExported }

    init(title: String, fileName: String, bytes: Int, delivery: Delivery = .mail, sent: Bool = false) {
        self.title = title
        self.fileName = fileName
        self.bytes = bytes
        self.delivery = delivery
        self.sent = sent
    }

    // jobs saved by earlier versions have no delivery fields
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decode(String.self, forKey: .title)
        fileName = try container.decode(String.self, forKey: .fileName)
        bytes = try container.decode(Int.self, forKey: .bytes)
        delivery = try container.decodeIfPresent(Delivery.self, forKey: .delivery) ?? .mail
        sent = try container.decodeIfPresent(Bool.self, forKey: .sent) ?? false
        exportReason = try container.decodeIfPresent(ExportReason.self, forKey: .exportReason)
        exportedFileName = try container.decodeIfPresent(String.self, forKey: .exportedFileName)
    }
}

struct KindleExportJob: Codable, Sendable, Hashable, Identifiable {
    enum Status: String, Codable, Sendable {
        case queued
        case preparing
        case building
        case sending
        case waitingToRetry
        case completed
        /// Finished, with at least one book kept as a file to import by hand.
        case exported
        case failed
        case cancelled

        var isActive: Bool {
            switch self {
                case .queued, .preparing, .building, .sending, .waitingToRetry: true
                case .completed, .exported, .failed, .cancelled: false
            }
        }

        var isSuccess: Bool { self == .completed || self == .exported }
    }

    let id: UUID
    var createdAt = Date()
    var updatedAt = Date()

    var sourceKey: String
    var mangaKey: String
    var title: String
    var authors: [String] = []
    var summary: String?
    var coverURL: String?
    var sourceName: String?
    var webURL: String?
    var language: String?
    var chapters: [KindleExportChapter]

    /// Page order of comics, resolved from the reading mode when the job was queued.
    var rightToLeft = true
    /// Forced content type; detected when nil.
    var kindOverride: KindleContentKind?
    var detectedKind: KindleContentKind?

    var status: Status = .queued
    /// 0…1 of the current step.
    var progress: Double = 0
    var parts: [KindleExportPart] = []
    var currentPart = 0
    var attempts = 0
    var errorMessage: String?
    /// Chapters that could not be read and were skipped.
    var skippedChapters: [String] = []
    var finishedAt: Date?

    var kind: KindleContentKind? { kindOverride ?? detectedKind }
    var allPartsDelivered: Bool { !parts.isEmpty && parts.allSatisfy(\.isDelivered) }
    var exportedParts: [KindleExportPart] { parts.filter(\.isExported) }
}

enum KindleBookNaming {
    /// `12`, `12.5`
    static func number(_ value: Float) -> String {
        if value.rounded() == value, abs(value) < 1e7 {
            return String(Int(value))
        }
        var text = String(format: "%.2f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    /// 「第1–3话」, 「第5话」, or the chapter title(s) when chapters are unnumbered.
    static func range(_ chapters: [KindleExportChapter], unit: String) -> String {
        let numbers = chapters.compactMap(\.chapterNumber)
        guard let first = chapters.first else { return "" }
        if numbers.count == chapters.count, let low = numbers.min(), let high = numbers.max() {
            let format = KindleL10n.string(low == high ? "KINDLE_RANGE_SINGLE" : "KINDLE_RANGE")
            return low == high
                ? String(format: format, number(low), unit)
                : String(format: format, number(low), number(high), unit)
        }
        let firstTitle = first.title ?? first.key
        if chapters.count == 1 { return firstTitle }
        let lastTitle = chapters.last?.title ?? chapters.last?.key ?? ""
        return "\(firstTitle) – \(lastTitle)"
    }

    /// 「漫画名 第1–3话 (1/2)」
    static func comicTitle(series: String, chapters: [KindleExportChapter], part: Int, of total: Int) -> String {
        withPart("\(series) \(range(chapters, unit: KindleL10n.string("KINDLE_UNIT_COMIC")))", part: part, of: total)
    }

    /// 「书名 第3卷」 for a whole source volume, otherwise 「书名 第1–120章 (1/3)」.
    static func novelTitle(
        series: String,
        chapters: [KindleExportChapter],
        volume: Float?,
        part: Int,
        of total: Int
    ) -> String {
        if let volume {
            let base = "\(series) \(String(format: KindleL10n.string("KINDLE_VOLUME_X"), number(volume)))"
            return withPart(base, part: part, of: total)
        }
        return withPart("\(series) \(range(chapters, unit: KindleL10n.string("KINDLE_UNIT_NOVEL")))", part: part, of: total)
    }

    static func withPart(_ title: String, part: Int, of total: Int) -> String {
        total > 1 ? "\(title) (\(part)/\(total))" : title
    }

    /// A file name for the attachment: the title without characters mail clients and file systems dislike.
    static func fileName(_ title: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|\u{0}").union(.controlCharacters).union(.newlines)
        let cleaned = String(title.unicodeScalars.map { forbidden.contains($0) ? "_" : Character($0) })
            .trimmingCharacters(in: .whitespaces)
        let limited = String(cleaned.prefix(120))
        return (limited.isEmpty ? "book" : limited) + ".epub"
    }
}
