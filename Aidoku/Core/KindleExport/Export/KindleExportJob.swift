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

    /// 「第1–3话」, 「第5话」; the volume(s) or chapter title(s) when the chapter numbers are missing or not
    /// trustworthy (a whole volume listed as one chapter, carrying an internal id as its number).
    static func range(_ chapters: [KindleExportChapter], unit: String) -> String {
        guard let first = chapters.first else { return "" }
        let numbers = chapters.compactMap(reliableChapterNumber)
        if numbers.count == chapters.count, let low = numbers.min(), let high = numbers.max() {
            let format = KindleL10n.string(low == high ? "KINDLE_RANGE_SINGLE" : "KINDLE_RANGE")
            return low == high
                ? String(format: format, number(low), unit)
                : String(format: format, number(low), number(high), unit)
        }
        if chapters.count == 1 { return entryName(first, unit: unit) }
        if let volumes = volumeRange(chapters) { return volumes }
        let last = chapters.last ?? first
        return "\(entryName(first, unit: unit)) – \(entryName(last, unit: unit))"
    }

    /// The name of one chapter entry: 「第12话 出发」, the title, the volume, or the key as a last resort.
    static func entryName(_ chapter: KindleExportChapter, unit: String) -> String {
        let title = chapter.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let chapterNumber = reliableChapterNumber(chapter) {
            let numbered = String(format: KindleL10n.string("KINDLE_RANGE_SINGLE"), number(chapterNumber), unit)
            if title.isEmpty { return numbered }
            // titles such as 「第12章 出发」 already carry the number
            if title.contains(number(chapterNumber)) { return title }
            return "\(numbered) \(title)"
        }
        if !title.isEmpty { return title }
        if let volume = chapter.volumeNumber { return volumeName(volume) }
        return chapter.key
    }

    /// What was selected, for the jobs list: the entry's name for a single chapter, the volume(s) when all
    /// chapters carry one, nil otherwise (the chapter count is shown instead).
    static func selectionLabel(_ chapters: [KindleExportChapter], unit: String) -> String? {
        if chapters.count == 1, let chapter = chapters.first { return entryName(chapter, unit: unit) }
        return volumeRange(chapters)
    }

    /// 「第3卷」 / 「第3–5卷」 when every chapter has a volume number.
    static func volumeRange(_ chapters: [KindleExportChapter]) -> String? {
        let volumes = chapters.compactMap(\.volumeNumber)
        guard !chapters.isEmpty, volumes.count == chapters.count, let low = volumes.min(), let high = volumes.max() else {
            return nil
        }
        if low == high { return volumeName(low) }
        return String(format: KindleL10n.string("KINDLE_VOLUME_RANGE"), number(low), number(high))
    }

    static func volumeName(_ volume: Float) -> String {
        String(format: KindleL10n.string("KINDLE_VOLUME_X"), number(volume))
    }

    /// The chapter number, unless the entry is evidently a whole volume whose number is something else:
    /// - the title names a volume (「第17卷」, 「Vol. 17」, 「单行本」) and not a chapter in it (「第17卷 第160话」
    ///   whose number is 160 is a chapter), or
    /// - the entry has a volume number and the chapter number is far beyond anything that volume could hold
    ///   (e.g. volume 17, “chapter” 2554 — a source's internal id).
    static func reliableChapterNumber(_ chapter: KindleExportChapter) -> Float? {
        guard let chapterNumber = chapter.chapterNumber else { return nil }
        let title = chapter.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if isVolumeTitle(title) && !(isChapterTitle(title) && titleNumbers(title).contains(chapterNumber)) {
            return nil
        }
        if let volume = chapter.volumeNumber, chapterNumber > max(volume, 4) * maxChaptersPerVolume {
            return nil
        }
        return chapterNumber
    }

    /// Generous upper bound of chapters per volume used to spot implausible chapter numbers.
    private static let maxChaptersPerVolume: Float = 50

    private static let numeral = "[0-9０-９零〇一二三四五六七八九十百千两兩]+"

    /// Whether a title names a volume: 「第17卷」, 「第十七巻」, 「17册」, 「卷17」, 「Vol. 17」, 「Volume 17」, 「单行本」.
    static func isVolumeTitle(_ title: String) -> Bool {
        let patterns = [
            "(^|第)\\s*\(numeral)\\s*[卷巻册冊]",
            "^[卷巻]\\s*\(numeral)",
            "(?i)\\bvol(ume)?\\.?\\s*[0-9]+",
            "单行本|單行本|単行本"
        ]
        return patterns.contains { title.range(of: $0, options: .regularExpression) != nil }
    }

    /// Whether a title names a chapter: 「第160话」, 「12章」, 「Ch. 160」, 「Chapter 160」.
    static func isChapterTitle(_ title: String) -> Bool {
        let patterns = ["\(numeral)\\s*[话話章回]", "(?i)\\bch(apter)?\\.?\\s*[0-9]+"]
        return patterns.contains { title.range(of: $0, options: .regularExpression) != nil }
    }

    /// Plain numbers in a title (「第12.5话」 → 12.5).
    private static func titleNumbers(_ title: String) -> [Float] {
        guard let regex = try? NSRegularExpression(pattern: "[0-9]+(\\.[0-9]+)?") else { return [] }
        let range = NSRange(title.startIndex..., in: title)
        return regex.matches(in: title, range: range).compactMap { match in
            Range(match.range, in: title).flatMap { Float(title[$0]) }
        }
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
            let base = "\(series) \(volumeName(volume))"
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
