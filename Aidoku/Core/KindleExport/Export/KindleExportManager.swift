//
//  KindleExportManager.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — the export queue. Jobs run one at a time: read the downloaded pages,
//  detect comic or novel, build complete books, then deliver each one: books that fit one mail
//  are sent (three tries with backoff for temporary errors), bigger ones — or all of them when
//  no mail account is set up — are kept as files for the user to save and import by hand.
//  Delivered parts are remembered, so a retry only handles what is missing. Work files are
//  deleted when a job ends (kept seven days after a failure); exported books stay until the job
//  is deleted or seven days have passed.
//

import Foundation

actor KindleExportManager {
    static let shared = KindleExportManager()

    static let retentionInterval: TimeInterval = 7 * 24 * 60 * 60
    static let retryDelays: [UInt64] = [5, 15, 45]

    private(set) var jobs: [KindleExportJob] = []
    private var loaded = false
    private var runner: Task<Void, Never>?
    private var currentJobID: UUID?
    private var currentTask: Task<Void, Error>?
    private var lastPublished: [UUID: (status: KindleExportJob.Status, progress: Double)] = [:]

    private let stateURL: URL
    private let workRoot: URL
    /// Exported books, in Application Support so the system does not purge them like caches.
    nonisolated let exportRoot: URL
    private let optionsProvider: @Sendable () -> KindleExportOptions
    private let mailConfigurationProvider: @Sendable () throws -> KindleMailConfiguration
    private let mailFactory: KindleMailer.ClientFactory
    private let downloadsRoot: URL
    private let retryDelayUnit: UInt64
    private var observer: (@Sendable ([KindleExportJob]) -> Void)?
    private var finishHandler: (@Sendable (KindleExportJob) -> Void)?

    init(
        stateDirectory: URL? = nil,
        workRoot: URL? = nil,
        downloadsRoot: URL = DownloadManager.directory,
        options: @escaping @Sendable () -> KindleExportOptions = { KindleExportOptions.current() },
        mailConfiguration: @escaping @Sendable () throws -> KindleMailConfiguration = { try KindleMailConfiguration.current() },
        mailFactory: @escaping KindleMailer.ClientFactory = KindleMailer.defaultFactory,
        retryDelayUnit: UInt64 = 1_000_000_000
    ) {
        let fileManager = FileManager.default
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let stateDirectory = stateDirectory ?? support.appendingPathComponent("KindleExport", isDirectory: true)
        self.stateURL = stateDirectory.appendingPathComponent("jobs.json")
        self.exportRoot = stateDirectory.appendingPathComponent("Exports", isDirectory: true)
        self.workRoot = workRoot ?? caches.appendingPathComponent("KindleExport", isDirectory: true)
        self.downloadsRoot = downloadsRoot
        self.optionsProvider = options
        self.mailConfigurationProvider = mailConfiguration
        self.mailFactory = mailFactory
        self.retryDelayUnit = retryDelayUnit
    }

    func setObserver(_ observer: (@Sendable ([KindleExportJob]) -> Void)?, onFinish: (@Sendable (KindleExportJob) -> Void)?) {
        self.observer = observer
        self.finishHandler = onFinish
        observer?(jobs)
    }

    // MARK: Persistence

    /// Loads saved jobs; jobs that were running when the app quit are marked as interrupted.
    func load() {
        guard !loaded else { return }
        loaded = true
        if let data = try? Data(contentsOf: stateURL),
           let saved = try? JSONDecoder().decode([KindleExportJob].self, from: data) {
            jobs = saved.map { job in
                guard job.status.isActive else { return job }
                var job = job
                job.status = .failed
                job.errorMessage = KindleErrorMessages.message(for: KindleExportError.interrupted)
                job.finishedAt = Date()
                return job
            }
        }
        cleanupStale()
        save()
        publish(force: true)
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(jobs).write(to: stateURL, options: .atomic)
        } catch {
            LogManager.logger.error("Kindle: failed to save jobs: \(error)")
        }
    }

    func workDirectory(for id: UUID) -> URL {
        workRoot.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    nonisolated func exportDirectory(for id: UUID) -> URL {
        exportRoot.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    /// The exported file of a part, if it was exported.
    nonisolated func exportedFileURL(job id: UUID, part: KindleExportPart) -> URL? {
        part.exportedFileName.map { exportDirectory(for: id).appendingPathComponent($0) }
    }

    /// Removes finished jobs and work files older than the retention interval, and orphaned work folders.
    func cleanupStale(now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-Self.retentionInterval)
        jobs.removeAll { job in
            !job.status.isActive && (job.finishedAt ?? job.updatedAt) < cutoff
        }
        let known = Set(jobs.filter { $0.status == .failed || $0.status.isActive }.map(\.id.uuidString))
        let folders = (try? FileManager.default.contentsOfDirectory(at: workRoot, includingPropertiesForKeys: nil)) ?? []
        for folder in folders where !known.contains(folder.lastPathComponent) {
            try? FileManager.default.removeItem(at: folder)
        }
        let listed = Set(jobs.map(\.id.uuidString))
        let exports = (try? FileManager.default.contentsOfDirectory(at: exportRoot, includingPropertiesForKeys: nil)) ?? []
        for folder in exports where !listed.contains(folder.lastPathComponent) {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    // MARK: Queue

    @discardableResult
    func enqueue(_ job: KindleExportJob) -> KindleExportJob {
        load()
        jobs.insert(job, at: 0)
        save()
        publish(force: true)
        startRunner()
        return job
    }

    func cancel(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), jobs[index].status.isActive else { return }
        if currentJobID == id {
            currentTask?.cancel()
        } else {
            finish(index: index, status: .cancelled)
        }
    }

    func retry(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), !jobs[index].status.isActive else { return }
        jobs[index].status = .queued
        jobs[index].errorMessage = nil
        jobs[index].progress = 0
        jobs[index].attempts = 0
        jobs[index].finishedAt = nil
        jobs[index].updatedAt = Date()
        save()
        publish(force: true)
        startRunner()
    }

    /// Queues the same chapters again as a new job, built as the given kind.
    func resend(_ id: UUID, as kind: KindleContentKind?) {
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        let copy = KindleExportJob(
            id: UUID(),
            sourceKey: job.sourceKey,
            mangaKey: job.mangaKey,
            title: job.title,
            authors: job.authors,
            summary: job.summary,
            coverURL: job.coverURL,
            sourceName: job.sourceName,
            webURL: job.webURL,
            language: job.language,
            chapters: job.chapters,
            rightToLeft: job.rightToLeft,
            kindOverride: kind
        )
        enqueue(copy)
    }

    func remove(_ id: UUID) {
        if currentJobID == id {
            currentTask?.cancel()
        }
        jobs.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: workDirectory(for: id))
        try? FileManager.default.removeItem(at: exportDirectory(for: id))
        save()
        publish(force: true)
    }

    func removeFinished() {
        let finished = jobs.filter { !$0.status.isActive }
        for job in finished {
            try? FileManager.default.removeItem(at: workDirectory(for: job.id))
            try? FileManager.default.removeItem(at: exportDirectory(for: job.id))
        }
        jobs.removeAll { !$0.status.isActive }
        save()
        publish(force: true)
    }

    var hasActiveJobs: Bool {
        jobs.contains { $0.status.isActive }
    }

    /// Waits until the queue is idle (for tests and the background task).
    func waitUntilIdle() async {
        while let runner {
            await runner.value
        }
    }

    private func startRunner() {
        guard runner == nil else { return }
        runner = Task { [weak self] in
            await self?.runQueue()
        }
    }

    private func runQueue() async {
        while let index = jobs.lastIndex(where: { $0.status == .queued }) {
            let id = jobs[index].id
            currentJobID = id
            let task = Task { try await self.process(id) }
            currentTask = task
            do {
                try await task.value
            } catch where error is CancellationError || task.isCancelled {
                if let index = jobs.firstIndex(where: { $0.id == id }) {
                    finish(index: index, status: .cancelled)
                }
            } catch {
                if let index = jobs.firstIndex(where: { $0.id == id }) {
                    jobs[index].errorMessage = KindleErrorMessages.message(for: error)
                    finish(index: index, status: .failed)
                }
            }
            currentJobID = nil
            currentTask = nil
        }
        runner = nil
    }

    private func finish(index: Int, status: KindleExportJob.Status) {
        jobs[index].status = status
        jobs[index].finishedAt = Date()
        jobs[index].updatedAt = Date()
        if status.isSuccess {
            jobs[index].progress = 1
            jobs[index].errorMessage = nil
        }
        if status != .failed {
            try? FileManager.default.removeItem(at: workDirectory(for: jobs[index].id))
        }
        save()
        publish(force: true)
        finishHandler?(jobs[index])
    }

    private func update(_ id: UUID, save shouldSave: Bool = false, _ change: (inout KindleExportJob) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[index])
        jobs[index].updatedAt = Date()
        if shouldSave { save() }
        publish(force: shouldSave)
    }

    private func setProgress(_ id: UUID, _ progress: Double) {
        update(id) { job in
            guard job.status.isActive else { return }
            job.progress = progress
        }
    }

    private func publish(force: Bool) {
        guard let observer else { return }
        if !force {
            // limit progress updates to visible steps
            let changed = jobs.contains { job in
                guard let last = lastPublished[job.id] else { return true }
                return last.status != job.status || abs(last.progress - job.progress) >= 0.01
            }
            guard changed else { return }
        }
        lastPublished = Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, ($0.status, $0.progress)) })
        observer(jobs)
    }

    // MARK: Processing

    private func job(_ id: UUID) throws -> KindleExportJob {
        guard let job = jobs.first(where: { $0.id == id }) else { throw CancellationError() }
        return job
    }

    private func process(_ id: UUID) async throws {
        let options = optionsProvider()
        let workDirectory = workDirectory(for: id)
        let booksDirectory = workDirectory.appendingPathComponent("books", isDirectory: true)

        // books from an earlier attempt can be reused when the undelivered ones are still there
        let earlier = try job(id).parts
        let reusable = !earlier.isEmpty && earlier.filter { !$0.isDelivered }.allSatisfy {
            FileManager.default.fileExists(atPath: booksDirectory.appendingPathComponent($0.fileName).path)
        }
        if !reusable {
            let books = try await build(id, workDirectory: workDirectory, options: options)
            update(id, save: true) { job in
                job.parts = books.map { book in
                    var part = KindleExportPart(
                        title: book.title,
                        fileName: book.url.lastPathComponent,
                        bytes: book.bytes,
                        delivery: book.bytes <= options.bookBudget ? .mail : .file
                    )
                    if let old = earlier.first(where: { $0.title == book.title && $0.isDelivered }) {
                        part.sent = old.sent
                        part.exportReason = old.exportReason
                        part.exportedFileName = old.exportedFileName
                    }
                    return part
                }
            }
        }

        // deliver
        let parts = try job(id).parts
        var configuration: KindleMailConfiguration?
        var mailNotConfigured = false
        for (index, part) in parts.enumerated() where !part.isDelivered {
            try Task.checkCancellation()
            let file = booksDirectory.appendingPathComponent(part.fileName)
            if part.delivery == .mail && configuration == nil && !mailNotConfigured {
                do {
                    configuration = try mailConfigurationProvider()
                } catch let problem as KindleMailConfiguration.Problem where problem.isMissingSetup {
                    // without a mail account every book is exported instead
                    mailNotConfigured = true
                }
            }
            guard part.delivery == .mail, let configuration else {
                let name = try export(file, title: part.title, job: id)
                let reason: KindleExportPart.ExportReason = part.delivery == .file ? .tooLarge : .mailNotConfigured
                update(id, save: true) {
                    $0.parts[index].exportedFileName = name
                    $0.parts[index].exportReason = reason
                }
                continue
            }
            update(id) { $0.currentPart = index; $0.status = .sending }
            let book = KindleBuiltBook(title: part.title, url: file, bytes: part.bytes)
            try await send(book, part: (index, parts.count), id: id, configuration: configuration)
            update(id, save: true) { $0.parts[index].sent = true }
            try? FileManager.default.removeItem(at: file)
        }
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        finish(index: index, status: jobs[index].parts.contains(where: \.isExported) ? .exported : .completed)
    }

    /// Moves a built book into the job's export folder under a readable name.
    private func export(_ file: URL, title: String, job id: UUID) throws -> String {
        let directory = exportDirectory(for: id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let base = KindleBookNaming.fileName(title)
        var name = base
        var counter = 1
        while FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) {
            counter += 1
            name = (base as NSString).deletingPathExtension + " (\(counter)).epub"
        }
        try FileManager.default.moveItem(at: file, to: directory.appendingPathComponent(name))
        return name
    }

    private func send(
        _ book: KindleBuiltBook,
        part: (index: Int, count: Int),
        id: UUID,
        configuration: KindleMailConfiguration
    ) async throws {
        let workDirectory = workDirectory(for: id)
        var attempt = 0
        while true {
            attempt += 1
            update(id) { $0.attempts = attempt; $0.status = .sending }
            do {
                try await KindleMailer.sendBook(
                    book,
                    configuration: configuration,
                    workDirectory: workDirectory,
                    factory: mailFactory
                ) { [weak self] fraction in
                    Task { await self?.setProgress(id, (Double(part.index) + fraction) / Double(part.count)) }
                }
                return
            } catch let error as SMTPError where error.isTransient && attempt <= Self.retryDelays.count {
                LogManager.logger.warn("Kindle: sending failed (\(error)), retrying")
                update(id, save: true) {
                    $0.status = .waitingToRetry
                    $0.errorMessage = KindleErrorMessages.message(for: error)
                }
                try await Task.sleep(nanoseconds: Self.retryDelays[attempt - 1] * retryDelayUnit)
            } catch SMTPError.cancelled {
                throw CancellationError()
            }
        }
    }

    private func build(_ id: UUID, workDirectory: URL, options: KindleExportOptions) async throws -> [KindleBuiltBook] {
        let job = try job(id)
        update(id, save: true) { $0.status = .preparing; $0.progress = 0; $0.errorMessage = nil }
        try? FileManager.default.removeItem(at: workDirectory)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)

        // read the downloaded chapters
        let mangaDirectory = downloadsRoot
            .appendingSafePathComponent(job.sourceKey)
            .appendingSafePathComponent(job.mangaKey)
        var chapters: [(chapter: KindleExportChapter, pages: KindleChapterPages)] = []
        var skipped: [String] = []
        for chapter in KindleBookAssembler.sortChapters(job.chapters) {
            try Task.checkCancellation()
            let directory = mangaDirectory.appendingSafePathComponent(chapter.key)
            if let pages = try? KindlePageReader.read(chapterAt: directory), !pages.pages.isEmpty {
                chapters.append((chapter, pages))
            } else {
                skipped.append(chapter.title ?? chapter.key)
            }
        }
        guard !chapters.isEmpty else { throw KindleExportError.nothingDownloaded }

        let detected = KindleContentClassifier.classify(chapters.map(\.pages))
        update(id, save: true) {
            $0.detectedKind = detected
            $0.skippedChapters = skipped
            $0.status = .building
        }
        let kind = job.kindOverride ?? detected

        let coverURL = mangaDirectory.appendingPathComponent("cover.png")
        let input = KindleAssemblyInput(
            title: job.title,
            authors: job.authors,
            summary: job.summary,
            sourceName: job.sourceName,
            webURL: job.webURL,
            language: job.language,
            seriesID: "\(job.sourceKey)/\(job.mangaKey)",
            rightToLeft: job.rightToLeft,
            chapters: chapters,
            coverURL: FileManager.default.fileExists(atPath: coverURL.path) ? coverURL : nil,
            remoteCoverURL: job.coverURL.flatMap(URL.init(string:)).flatMap { $0.isFileURL ? nil : $0 }
        )
        let assembler = KindleBookAssembler(
            workDirectory: workDirectory,
            options: options,
            fetcher: KindleSourceImageFetcher(sourceKey: job.sourceKey)
        )
        let progress: KindleBookAssembler.Progress = { [weak self] fraction in
            Task { await self?.setProgress(id, fraction) }
        }
        let books = switch kind {
            case .comic: try await assembler.buildComic(input, progress: progress)
            case .novel: try await assembler.buildNovel(input, progress: progress)
        }
        // processed pages are no longer needed once the books exist
        try? FileManager.default.removeItem(at: workDirectory.appendingPathComponent("images", isDirectory: true))
        return books
    }
}
