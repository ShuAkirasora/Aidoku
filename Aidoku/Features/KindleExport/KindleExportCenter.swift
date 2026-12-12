//
//  KindleExportCenter.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — main-actor front of the export queue: turns a tap on "Send to Kindle"
//  into a job (only chapters that are downloaded), mirrors the jobs for SwiftUI, keeps the app
//  alive while sending, and reports the result.
//

import AidokuRunner
@preconcurrency import BackgroundTasks
import SwiftUI
import UserNotifications

@MainActor
final class KindleExportCenter: ObservableObject {
    static let shared = KindleExportCenter()

    @Published private(set) var jobs: [KindleExportJob] = []

    private let manager: KindleExportManager
    private let background = KindleBackgroundActivity()
    private var started = false

    init(manager: KindleExportManager = .shared) {
        self.manager = manager
    }

    /// Loads saved jobs and removes stale work files; called at launch.
    func start() {
        guard !started else { return }
        started = true
        Task {
            await manager.setObserver({ jobs in
                Task { @MainActor in KindleExportCenter.shared.receive(jobs) }
            }, onFinish: { job in
                Task { @MainActor in KindleExportCenter.shared.finished(job) }
            })
            await manager.load()
        }
    }

    private func receive(_ jobs: [KindleExportJob]) {
        self.jobs = jobs
        let active = jobs.filter(\.status.isActive)
        if active.isEmpty {
            background.end()
        } else {
            let progress = active.map(\.progress).reduce(0, +) / Double(active.count)
            let title = active.last?.title ?? ""
            background.update(title: title, progress: progress)
        }
    }

    // MARK: Queueing

    /// Sends the downloaded ones of `chapters`.
    func send(manga: AidokuRunner.Manga, chapters: [AidokuRunner.Chapter], kind: KindleContentKind? = nil) {
        guard checkConfiguration() else { return }
        let sourceOrder = Dictionary(
            (manga.chapters ?? chapters).enumerated().map { ($1.key, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let downloaded = chapters.filter {
            DownloadManager.shared.getDownloadStatus(for: ChapterIdentifier(
                sourceKey: manga.sourceKey, mangaKey: manga.key, chapterKey: $0.key
            )) == .finished
        }
        guard !downloaded.isEmpty else {
            showMessage(KindleL10n.string("KINDLE_NOTHING_DOWNLOADED"))
            return
        }
        let exportChapters = downloaded.map {
            KindleExportChapter(
                key: $0.key,
                title: $0.title,
                chapterNumber: $0.chapterNumber,
                volumeNumber: $0.volumeNumber,
                sourceOrder: sourceOrder[$0.key]
            )
        }
        Task {
            await enqueue(manga: manga, chapters: exportChapters, kind: kind)
        }
    }

    /// Sends every downloaded chapter of each series.
    func sendAllDownloaded(manga list: [AidokuRunner.Manga]) {
        guard checkConfiguration() else { return }
        Task {
            var queued = 0
            for manga in list {
                let manga = Self.withStoredDetails(manga)
                let downloaded = await DownloadManager.shared.getDownloadedChapters(for: manga.identifier).filter { !$0.failed }
                guard !downloaded.isEmpty else { continue }
                let order = await CoreDataManager.shared.getChapters(mangaId: manga.identifier)
                let sourceOrder = Dictionary(order.map { ($0.id, $0.sourceOrder) }, uniquingKeysWith: { first, _ in first })
                let chapters = downloaded.map { info in
                    let key = info.chapter?.key ?? info.chapterId
                    return KindleExportChapter(
                        key: key,
                        title: info.chapter?.title ?? info.title,
                        chapterNumber: info.chapter?.chapterNumber ?? info.chapterNumber,
                        volumeNumber: info.chapter?.volumeNumber ?? info.volumeNumber,
                        sourceOrder: sourceOrder[key]
                    )
                }
                await enqueue(manga: manga, chapters: chapters, kind: nil, announce: list.count == 1)
                queued += 1
            }
            if queued == 0 {
                showMessage(KindleL10n.string("KINDLE_NOTHING_DOWNLOADED"))
            } else if list.count > 1 {
                showMessage(KindleL10n.format("KINDLE_QUEUED_SERIES", queued))
            }
        }
    }

    /// Library and download list items only carry the title and cover; use the stored details when there are any.
    private static func withStoredDetails(_ manga: AidokuRunner.Manga) -> AidokuRunner.Manga {
        guard manga.authors == nil && manga.description == nil,
              let stored = CoreDataManager.shared.getManga(mangaId: manga.identifier)?.toNewManga()
        else { return manga }
        return stored
    }

    private func enqueue(
        manga: AidokuRunner.Manga,
        chapters: [KindleExportChapter],
        kind: KindleContentKind?,
        announce: Bool = true
    ) async {
        let manga = Self.withStoredDetails(manga)
        let source = await SourceManager.shared.source(for: manga.sourceKey)
        let preference = AppSettings.kindle.contentPreference.get()
        let job = KindleExportJob(
            id: UUID(),
            sourceKey: manga.sourceKey,
            mangaKey: manga.key,
            title: manga.title.isEmpty ? manga.key : manga.title,
            authors: manga.authors ?? [],
            summary: manga.description,
            coverURL: manga.cover,
            sourceName: source?.name,
            webURL: manga.url?.absoluteString,
            language: nil,
            chapters: chapters,
            rightToLeft: Self.rightToLeft(for: manga),
            kindOverride: kind ?? (preference == .comic ? .comic : preference == .novel ? .novel : nil)
        )
        if AppSettings.kindle.notifyOnFinish.get() {
            _ = await NotificationManager.shared.requestAuthorization()
        }
        await manager.enqueue(job)
        if announce {
            let key = exportOnly ? "KINDLE_QUEUED_EXPORT_ONLY" : "KINDLE_QUEUED"
            showMessage(KindleL10n.format(key, job.title, chapters.count))
        }
    }

    /// Page order of a comic: the setting, or the reading mode of the series (right-to-left when unknown).
    static func rightToLeft(for manga: AidokuRunner.Manga) -> Bool {
        switch AppSettings.kindle.readingDirection.get() {
            case .rightToLeft: return true
            case .leftToRight: return false
            case .auto: break
        }
        var mode = UserDefaults.standard.string(forKey: "Reader.readingMode.\(manga.identifier)") ?? "default"
        if mode == "default" {
            mode = UserDefaults.standard.string(forKey: "Reader.readingMode") ?? "auto"
        }
        switch mode {
            case "rtl": return true
            case "ltr", "vertical", "scroll", "webtoon", "continuous": return false
            default: break
        }
        switch manga.viewer {
            case .rightToLeft: return true
            case .leftToRight, .vertical, .webtoon: return false
            case .unknown:
                let stored = CoreDataManager.shared.getMangaSourceReadingMode(mangaId: manga.identifier)
                return !(2...5).contains(stored)
        }
    }

    // MARK: Job actions

    func cancel(_ job: KindleExportJob) { Task { await manager.cancel(job.id) } }
    func retry(_ job: KindleExportJob) {
        guard checkConfiguration() else { return }
        Task { await manager.retry(job.id) }
    }
    func resend(_ job: KindleExportJob, as kind: KindleContentKind) {
        guard checkConfiguration() else { return }
        Task { await manager.resend(job.id, as: kind) }
    }

    // MARK: Exported books

    /// The exported book of a part, when it still exists.
    func exportedFile(_ job: KindleExportJob, part: KindleExportPart) -> URL? {
        guard let url = manager.exportedFileURL(job: job.id, part: part),
              FileManager.default.fileExists(atPath: url.path)
        else { return nil }
        return url
    }

    /// Lets the user save a copy with the system file exporter (Files, iCloud Drive, …).
    func saveToFiles(_ job: KindleExportJob, part: KindleExportPart) {
        guard let url = exportedFile(job, part: part) else {
            showMessage(KindleL10n.string("KINDLE_EXPORT_FILE_MISSING"))
            return
        }
        guard let presenter = UIApplication.shared.appDelegate?.topViewController else { return }
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.shouldShowFileExtensions = true
        presenter.present(picker, animated: true)
    }
    func remove(_ job: KindleExportJob) { Task { await manager.remove(job.id) } }
    func removeFinished() { Task { await manager.removeFinished() } }

    // MARK: Feedback

    /// Whether books can only be exported as files (no mail account set up yet).
    private var exportOnly: Bool {
        (try? KindleMailConfiguration.current()) == nil
    }

    /// A missing mail account is fine (books are then exported as files); a wrong entry is not.
    private func checkConfiguration() -> Bool {
        do {
            _ = try KindleMailConfiguration.current()
            return true
        } catch let problem as KindleMailConfiguration.Problem where problem.isMissingSetup {
            return true
        } catch {
            UIApplication.shared.appDelegate?.presentAlert(
                title: KindleL10n.string("KINDLE_NOT_CONFIGURED"),
                message: KindleErrorMessages.message(for: error) + "\n\n" + KindleL10n.string("KINDLE_NOT_CONFIGURED_HINT")
            )
            return false
        }
    }

    private func showMessage(_ message: String) {
        KindleToast.show(message)
    }

    private func finished(_ job: KindleExportJob) {
        let message: String
        let title: String
        let body: String
        switch job.status {
            case .completed:
                message = KindleL10n.format("KINDLE_SENT", job.title)
                title = KindleL10n.string("KINDLE_SENT_TITLE")
                body = job.title
            case .exported:
                message = KindleL10n.format("KINDLE_EXPORTED", job.title)
                title = KindleL10n.string("KINDLE_EXPORTED_TITLE")
                body = KindleL10n.format("KINDLE_EXPORTED_BODY", job.title)
            case .failed:
                message = KindleL10n.format("KINDLE_FAILED", job.title)
                title = KindleL10n.string("KINDLE_FAILED_TITLE")
                body = "\(job.title)\n\(job.errorMessage ?? "")"
            default:
                return
        }
        if UIApplication.shared.applicationState == .active {
            showMessage(message)
        } else if AppSettings.kindle.notifyOnFinish.get() {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.threadIdentifier = "kindleExport"
            let request = UNNotificationRequest(identifier: "kindleExport.\(job.id.uuidString)", content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request)
        }
    }
}

/// Keeps the app running while books are built and sent: a continued-processing task (iOS 26,
/// with system progress UI) when available, otherwise the short classic background time.
@MainActor
final class KindleBackgroundActivity {
    static let taskIdentifier = (Bundle.main.bundleIdentifier ?? "") + ".kindle"

    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var continuedTask: AnyObject?
    private var requested = false
    private static var registered = false
    private var title = ""
    private var progress: Double = 0

    func update(title: String, progress: Double) {
        self.title = title
        self.progress = progress
        if backgroundTaskID == .invalid {
            backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "KindleExport") { [weak self] in
                Task { @MainActor in self?.endClassicTask() }
            }
        }
#if !targetEnvironment(simulator)
        if #available(iOS 26.0, *), !ProcessInfo.processInfo.isMacCatalystApp {
            updateContinuedTask()
        }
#endif
    }

    func end() {
#if !targetEnvironment(simulator)
        if #available(iOS 26.0, *), let task = continuedTask as? BGContinuedProcessingTask {
            task.progress.completedUnitCount = task.progress.totalUnitCount
            task.setTaskCompleted(success: true)
        }
#endif
        continuedTask = nil
        requested = false
        endClassicTask()
    }

    private func endClassicTask() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }

#if !targetEnvironment(simulator)
    @available(iOS 26.0, *)
    private func updateContinuedTask() {
        if let task = continuedTask as? BGContinuedProcessingTask {
            task.progress.totalUnitCount = 100
            task.progress.completedUnitCount = Int64(min(1, max(0, progress)) * 100)
            task.updateTitle(KindleL10n.string("KINDLE_SENDING_TITLE"), subtitle: title)
            return
        }
        // the request has to be made while the app is in the foreground
        guard !requested, UIApplication.shared.applicationState == .active else { return }
        requested = true
        if !Self.registered {
            Self.registered = true
            BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.taskIdentifier, using: nil) { task in
                guard let task = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                Task { @MainActor in
                    KindleExportCenter.shared.backgroundTaskStarted(task)
                }
            }
        }
        let request = BGContinuedProcessingTaskRequest(
            identifier: Self.taskIdentifier,
            title: KindleL10n.string("KINDLE_SENDING_TITLE"),
            subtitle: title
        )
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            LogManager.logger.error("Kindle: could not start background task: \(error)")
        }
    }

    @available(iOS 26.0, *)
    func started(_ task: BGContinuedProcessingTask) {
        guard requested else {
            // the queue finished before the system started the task
            task.setTaskCompleted(success: true)
            return
        }
        continuedTask = task
        task.expirationHandler = { [weak self] in
            Task { @MainActor in self?.continuedTask = nil }
        }
        updateContinuedTask()
    }
#endif
}

#if !targetEnvironment(simulator)
extension KindleExportCenter {
    @available(iOS 26.0, *)
    fileprivate func backgroundTaskStarted(_ task: BGContinuedProcessingTask) {
        background.started(task)
    }
}
#endif
