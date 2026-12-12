//
//  KindleBookAssembler.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — turns downloaded chapters into one or more EPUB files that each fit a
//  mail: processes every image once (kept on disk, not in memory), plans the books by real
//  sizes, writes them, and plans again with a smaller budget if a book still came out too big.
//

import Foundation

/// Fetches images that novels reference by URL.
protocol KindleRemoteImageFetching: Sendable {
    func fetch(_ url: URL) async throws -> Data
}

struct KindleBuiltBook: Sendable, Hashable {
    var title: String
    var url: URL
    var bytes: Int
}

struct KindleAssemblyInput: Sendable {
    var title: String
    var authors: [String] = []
    var summary: String?
    var sourceName: String?
    var webURL: String?
    var language: String?
    var seriesID: String
    var rightToLeft = true
    /// Chapters in reading order, each with its pages.
    var chapters: [(chapter: KindleExportChapter, pages: KindleChapterPages)]
    /// Local cover art (the download folder's `cover.png`).
    var coverURL: URL?
    var remoteCoverURL: URL?
}

enum KindleAssemblyError: Error, Equatable {
    case noPages
    case bookTooLarge(bytes: Int)
}

final class KindleBookAssembler: @unchecked Sendable {
    typealias Progress = @Sendable (_ fraction: Double) -> Void

    private struct StoredImage: Sendable, Hashable {
        var url: URL
        var width: Int
        var height: Int
        var isColor: Bool
        var bytes: Int

        func load() throws -> KindleProcessedImage {
            KindleProcessedImage(data: try Data(contentsOf: url), width: width, height: height, isColor: isColor)
        }
    }

    let workDirectory: URL
    let options: KindleExportOptions
    let fetcher: KindleRemoteImageFetching?
    private var imageCounter = 0

    init(workDirectory: URL, options: KindleExportOptions, fetcher: KindleRemoteImageFetching? = nil) {
        self.workDirectory = workDirectory
        self.options = options
        self.fetcher = fetcher
    }

    /// Reading order: by volume and chapter number when every chapter has one, otherwise the reverse of
    /// the source list (sources list the newest chapter first).
    static func sortChapters(_ chapters: [KindleExportChapter]) -> [KindleExportChapter] {
        let numbered = chapters.allSatisfy { $0.chapterNumber != nil }
        return chapters.enumerated().sorted { lhs, rhs in
            let left = lhs.element
            let right = rhs.element
            if numbered {
                let leftVolume = left.volumeNumber ?? -1
                let rightVolume = right.volumeNumber ?? -1
                if leftVolume != rightVolume, left.volumeNumber != nil, right.volumeNumber != nil {
                    return leftVolume < rightVolume
                }
                if let leftNumber = left.chapterNumber, let rightNumber = right.chapterNumber, leftNumber != rightNumber {
                    return leftNumber < rightNumber
                }
            }
            if let leftOrder = left.sourceOrder, let rightOrder = right.sourceOrder, leftOrder != rightOrder {
                return leftOrder > rightOrder
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    static func chapterTitle(_ chapter: KindleExportChapter, kind: KindleContentKind) -> String {
        let unit = KindleL10n.string(kind == .comic ? "KINDLE_UNIT_COMIC" : "KINDLE_UNIT_NOVEL")
        let title = chapter.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let number = chapter.chapterNumber else {
            return title.isEmpty ? chapter.key : title
        }
        let numbered = String(format: KindleL10n.string("KINDLE_RANGE_SINGLE"), KindleBookNaming.number(number), unit)
        if title.isEmpty { return numbered }
        // titles such as 「第12章 出发」 already carry the number
        if title.contains(KindleBookNaming.number(number)) { return title }
        return "\(numbered) \(title)"
    }

    private func nextImageURL() throws -> URL {
        let directory = workDirectory.appendingPathComponent("images", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        imageCounter += 1
        return directory.appendingPathComponent(String(format: "%06d.jpg", imageCounter))
    }

    private func store(_ image: KindleProcessedImage) throws -> StoredImage {
        let url = try nextImageURL()
        try image.data.write(to: url)
        return StoredImage(url: url, width: image.width, height: image.height, isColor: image.isColor, bytes: image.data.count)
    }

    private func metadata(_ input: KindleAssemblyInput, title: String, chapterKeys: [String]) -> EPUBMetadata {
        let identity = "aidoku:\(input.seriesID):\(chapterKeys.first ?? ""):\(chapterKeys.last ?? ""):\(chapterKeys.count)"
        let language = input.language ?? input.chapters.lazy.compactMap { $0.pages.comicInfo?.languageIso }.first
        return EPUBMetadata(
            identifier: "urn:uuid:\(EPUBXML.uuidV5(name: identity).uuidString.lowercased())",
            title: title,
            creators: input.authors,
            language: EPUBXML.languageTag(language),
            description: input.summary,
            publisher: input.sourceName,
            source: input.webURL
        )
    }

    private func fileURL(for title: String, index: Int) throws -> URL {
        let directory = workDirectory.appendingPathComponent("books", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(String(format: "%02d-", index + 1) + KindleBookNaming.fileName(title))
    }

    private static func fileSize(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }

    // MARK: - Comics

    func buildComic(_ input: KindleAssemblyInput, progress: Progress? = nil) async throws -> [KindleBuiltBook] {
        let imageOptions = options.comicImageOptions(rightToLeft: input.rightToLeft)
        let totalPages = max(1, input.chapters.reduce(0) { $0 + $1.pages.imageCount })
        var done = 0

        // 1. process every page once
        var pagesByChapter: [[StoredImage]] = []
        for entry in input.chapters {
            var stored: [StoredImage] = []
            for page in entry.pages.pages {
                try Task.checkCancellation()
                guard case let .image(location, _) = page else { continue }
                do {
                    let data = try location.loadData()
                    for image in try KindleImageProcessor.process(data: data, options: imageOptions) {
                        stored.append(try store(image))
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    LogManager.logger.warn("Kindle: skipped unreadable page \(location.fileName): \(error)")
                }
                done += 1
                progress?(0.9 * Double(done) / Double(totalPages))
                await Task.yield()
            }
            pagesByChapter.append(stored)
        }
        guard pagesByChapter.contains(where: { !$0.isEmpty }) else { throw KindleAssemblyError.noPages }

        // 2. plan and write, shrinking the budget if a book overshoots
        let pageOverhead = 1_500
        let largestPage = pagesByChapter.flatMap { $0 }.map(\.bytes).max() ?? 0
        var budget = options.bookBudget
        for _ in 0..<4 {
            let plannerChapters = pagesByChapter.map { pages in
                KindlePlannerChapter(itemSizes: pages.map { $0.bytes + pageOverhead })
            }
            let plan = KindleVolumePlanner.plan(plannerChapters, budget: budget, overhead: largestPage + 32 * 1024)
                .filter { $0.slices.contains { !$0.items.isEmpty } }
            var books: [KindleBuiltBook] = []
            var overshoot: Int?
            for (index, planned) in plan.enumerated() {
                try Task.checkCancellation()
                let chapters = planned.chapterIndices.map { input.chapters[$0].chapter }
                let title = KindleBookNaming.comicTitle(series: input.title, chapters: chapters, part: index + 1, of: plan.count)
                var fixedChapters: [FixedLayoutChapter] = []
                for slice in planned.slices where !slice.items.isEmpty {
                    let chapter = input.chapters[slice.chapter].chapter
                    let pages = try pagesByChapter[slice.chapter][slice.items].map { try $0.load() }
                    let chapterTitle = Self.chapterTitle(chapter, kind: .comic)
                    if let last = fixedChapters.last, last.title == chapterTitle {
                        fixedChapters[fixedChapters.count - 1].pages += pages
                    } else {
                        fixedChapters.append(FixedLayoutChapter(title: chapterTitle, pages: pages))
                    }
                }
                let book = FixedLayoutBook(
                    metadata: metadata(input, title: title, chapterKeys: chapters.map(\.key)),
                    rightToLeft: input.rightToLeft,
                    device: options.device,
                    cover: nil,
                    chapters: fixedChapters
                )
                let url = try fileURL(for: title, index: index)
                try? FileManager.default.removeItem(at: url)
                try FixedLayoutEPUBBuilder.build(book, to: url)
                let bytes = Self.fileSize(url)
                books.append(KindleBuiltBook(title: title, url: url, bytes: bytes))
                if bytes > options.bookBudget {
                    overshoot = bytes
                    break
                }
                progress?(0.9 + 0.1 * Double(index + 1) / Double(plan.count))
            }
            guard let overshoot else { return books }
            for book in books {
                try? FileManager.default.removeItem(at: book.url)
            }
            if plan.allSatisfy({ $0.slices.reduce(0) { $0 + $1.items.count } <= 1 }) {
                throw KindleAssemblyError.bookTooLarge(bytes: overshoot)
            }
            budget = Int(Double(budget) * 0.85)
        }
        throw KindleAssemblyError.bookTooLarge(bytes: budget)
    }

    // MARK: - Novels

    func buildNovel(_ input: KindleAssemblyInput, progress: Progress? = nil) async throws -> [KindleBuiltBook] {
        let normalizeOptions = NovelNormalizeOptions(dedupeTitle: options.dedupeTitle, punctuationFix: options.punctuationFix)

        // 1. text → blocks; image pages become full-page image blocks with local keys
        var localImages: [String: KindleImageLocation] = [:]
        var chapters: [NovelChapter] = []
        for (chapterIndex, entry) in input.chapters.enumerated() {
            try Task.checkCancellation()
            var raw: [NovelRawPage] = []
            for (pageIndex, page) in entry.pages.pages.enumerated() {
                switch page {
                    case let .text(text):
                        raw.append(.text(text))
                    case let .image(location, description):
                        let key = "aidoku-page:\(chapterIndex)/\(pageIndex)"
                        localImages[key] = location
                        raw.append(.image(key: key, caption: description))
                }
            }
            let title = Self.chapterTitle(entry.chapter, kind: .novel)
            let blocks = NovelTextNormalizer.blocks(from: raw, chapterTitle: entry.chapter.title ?? title, options: normalizeOptions)
            chapters.append(NovelChapter(title: title, blocks: blocks))
            progress?(0.1 * Double(chapterIndex + 1) / Double(max(1, input.chapters.count)))
        }

        // 2. illustrations (local pages, remote URLs, data URLs)
        var images: [String: StoredImage] = [:]
        let keys = chapters.flatMap { $0.blocks.flatMap(\.imageKeys) }.uniqued()
        for (index, key) in keys.enumerated() {
            try Task.checkCancellation()
            if let image = try await resolveImage(key: key, local: localImages[key]) {
                images[key] = image
            }
            progress?(0.1 + 0.6 * Double(index + 1) / Double(max(1, keys.count)))
        }
        let cover = try await novelCover(input)

        // 3. plan: items are blocks; source volumes start new books
        let groupStarts = Self.volumeGroupStarts(input.chapters.map(\.chapter), enabled: options.splitBySourceVolume)
        var budget = options.bookBudget
        for _ in 0..<4 {
            let plannerChapters = chapters.enumerated().map { index, chapter in
                KindlePlannerChapter(
                    itemSizes: chapter.blocks.map { Self.estimate($0, images: images) },
                    startsGroup: groupStarts.contains(index)
                )
            }
            let overhead = (cover?.bytes ?? 120 * 1024) + 64 * 1024
            let plan = KindleVolumePlanner.plan(
                plannerChapters, budget: budget, overhead: overhead, maxChapters: options.maxChaptersPerBook
            )
            let books = try writeNovelBooks(
                plan: plan, chapters: chapters, input: input, assets: NovelAssets(images: images, cover: cover), progress: progress
            )
            guard let overshoot = books.first(where: { $0.bytes > options.bookBudget }) else { return books }
            for book in books {
                try? FileManager.default.removeItem(at: book.url)
            }
            if plan.allSatisfy({ $0.slices.reduce(0) { $0 + $1.items.count } <= 1 }) {
                throw KindleAssemblyError.bookTooLarge(bytes: overshoot.bytes)
            }
            budget = Int(Double(budget) * 0.85)
        }
        throw KindleAssemblyError.bookTooLarge(bytes: budget)
    }

    private struct NovelAssets {
        var images: [String: StoredImage]
        var cover: StoredImage?
    }

    private func writeNovelBooks(
        plan: [KindlePlannedBook],
        chapters: [NovelChapter],
        input: KindleAssemblyInput,
        assets: NovelAssets,
        progress: Progress?
    ) throws -> [KindleBuiltBook] {
        let images = assets.images
        let booksPerGroup = Dictionary(grouping: plan, by: \.group).mapValues(\.count)
        var partInGroup: [Int: Int] = [:]
        var books: [KindleBuiltBook] = []
        let coverImage = try assets.cover?.load()

        for (index, planned) in plan.enumerated() {
            try Task.checkCancellation()
            let sourceChapters = planned.chapterIndices.map { input.chapters[$0].chapter }
            partInGroup[planned.group, default: 0] += 1
            let volumes = Set(sourceChapters.map(\.volumeNumber))
            let singleVolume: Float? = options.splitBySourceVolume && volumes.count == 1 ? volumes.first ?? nil : nil
            let title = KindleBookNaming.novelTitle(
                series: input.title,
                chapters: sourceChapters,
                volume: singleVolume,
                part: partInGroup[planned.group] ?? 1,
                of: booksPerGroup[planned.group] ?? 1
            )

            // chapters (or pieces of them), grouped by source volume when the book spans several
            var novelVolumes: [NovelVolume] = []
            var currentVolume: Float??
            var usedKeys: Set<String> = []
            for slice in planned.slices where !slice.items.isEmpty {
                let source = input.chapters[slice.chapter].chapter
                var chapter = chapters[slice.chapter]
                let isWhole = slice.items == 0..<chapter.blocks.count
                if !isWhole && slice.items.lowerBound > 0 {
                    chapter.title += KindleL10n.string("KINDLE_CONTINUED")
                }
                chapter.blocks = Array(chapter.blocks[slice.items])
                usedKeys.formUnion(chapter.blocks.flatMap(\.imageKeys))
                if novelVolumes.isEmpty || currentVolume != .some(source.volumeNumber) {
                    let volumeTitle = volumes.count > 1
                        ? source.volumeNumber.map { String(format: KindleL10n.string("KINDLE_VOLUME_X"), KindleBookNaming.number($0)) }
                        : nil
                    novelVolumes.append(NovelVolume(title: volumeTitle, chapters: []))
                    currentVolume = .some(source.volumeNumber)
                }
                novelVolumes[novelVolumes.count - 1].chapters.append(chapter)
            }

            var bookImages: [String: KindleProcessedImage] = [:]
            for key in usedKeys {
                if let image = images[key] {
                    bookImages[key] = try image.load()
                }
            }

            var bookOptions = ReflowableEPUBOptions()
            bookOptions.device = options.device
            bookOptions.writingMode = options.writingMode
            bookOptions.paragraphStyle = options.paragraphStyle
            bookOptions.includeInfoPage = options.includeInfoPage
            bookOptions.includeTocPage = options.includeTocPage
            bookOptions.fullPageImageStyle = .percent

            let rangeText = KindleBookNaming.range(sourceChapters, unit: KindleL10n.string("KINDLE_UNIT_NOVEL"))
            let book = ReflowableBook(
                metadata: metadata(input, title: title, chapterKeys: sourceChapters.map(\.key)),
                volumes: novelVolumes,
                cover: coverImage,
                images: bookImages,
                info: NovelBookInfo(
                    description: input.summary,
                    sourceName: input.sourceName,
                    sourceURL: input.webURL,
                    rangeText: rangeText
                ),
                options: bookOptions
            )
            let url = try fileURL(for: title, index: index)
            try? FileManager.default.removeItem(at: url)
            try ReflowableEPUBBuilder.build(book, to: url)
            books.append(KindleBuiltBook(title: title, url: url, bytes: Self.fileSize(url)))
            progress?(0.7 + 0.3 * Double(index + 1) / Double(max(1, plan.count)))
        }
        return books
    }

    /// Indices of chapters that start a new source volume.
    static func volumeGroupStarts(_ chapters: [KindleExportChapter], enabled: Bool) -> Set<Int> {
        guard enabled, chapters.contains(where: { $0.volumeNumber != nil }) else { return [] }
        var starts: Set<Int> = []
        for index in chapters.indices.dropFirst() where chapters[index].volumeNumber != chapters[index - 1].volumeNumber {
            starts.insert(index)
        }
        return starts
    }

    /// Compressed size estimate of a block: deflate brings CJK text to roughly half.
    private static func estimate(_ block: NovelBlock, images: [String: StoredImage]) -> Int {
        let text = block.plainText.utf8.count
        let imageBytes = block.imageKeys.reduce(0) { $0 + (images[$1]?.bytes ?? 0) }
        return Int(Double(text) * 0.6) + 24 + imageBytes
    }

    private func resolveImage(key: String, local: KindleImageLocation?) async throws -> StoredImage? {
        let data: Data?
        if let local {
            data = try? local.loadData()
        } else if key.hasPrefix("data:"), let comma = key.firstIndex(of: ",") {
            let header = key[key.startIndex..<comma]
            let payload = String(key[key.index(after: comma)...])
            data = header.contains(";base64") ? Data(base64Encoded: payload, options: .ignoreUnknownCharacters) : nil
        } else if options.fetchRemoteImages, let fetcher, let url = URL(string: key), ["http", "https"].contains(url.scheme?.lowercased()) {
            do {
                data = try await fetcher.fetch(url)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                LogManager.logger.warn("Kindle: could not fetch illustration \(url.absoluteString): \(error)")
                data = nil
            }
        } else {
            data = nil
        }
        guard let data, let image = try? KindleImageProcessor.process(data: data, options: options.illustrationOptions).first else {
            return nil
        }
        return try store(image)
    }

    private func novelCover(_ input: KindleAssemblyInput) async throws -> StoredImage? {
        var data: Data?
        if let url = input.coverURL {
            data = try? Data(contentsOf: url)
        }
        if data == nil, options.fetchRemoteImages, let fetcher, let url = input.remoteCoverURL {
            data = try? await fetcher.fetch(url)
        }
        guard let data else { return nil }
        var coverOptions = options.illustrationOptions
        coverOptions.allowUpscale = true
        guard let image = try? KindleImageProcessor.process(data: data, options: coverOptions).first else { return nil }
        return try store(image)
    }
}

extension NovelBlock {
    /// Image references of the block, in order.
    var imageKeys: [String] {
        func keys(_ inlines: [NovelInline]) -> [String] {
            inlines.flatMap { inline -> [String] in
                switch inline {
                    case let .image(key): [key]
                    case let .emphasis(children), let .strong(children), let .superscript(children), let .subscript(children):
                        keys(children)
                    case .text, .ruby, .lineBreak: []
                }
            }
        }
        switch self {
            case let .image(key, _, _): return [key]
            case let .paragraph(inlines), let .heading(_, inlines): return keys(inlines)
            case let .quote(paragraphs): return paragraphs.flatMap(keys)
            case let .list(_, items): return items.flatMap(keys)
            case let .table(rows): return rows.flatMap { $0.flatMap { keys($0.content) } }
            case .sceneBreak, .preformatted: return []
        }
    }
}

private extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen: Set<Element> = []
        return filter { seen.insert($0).inserted }
    }
}
