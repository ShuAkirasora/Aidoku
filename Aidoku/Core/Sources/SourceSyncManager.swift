//
//  SourceSyncManager.swift
//  Aidoku
//
//  LOCAL PATCH (not upstream): sync source lists and installed (external) sources
//  between devices via iCloud key-value storage, when iCloud sync is enabled.
//
//  Each item is stored under its own key as `["id": String, "on": Bool, "t": Double]`,
//  so adds and removals both propagate (last writer wins per item).
//  Custom sources (Komga / Kavita / Suwayomi / local) are not synced.
//

import CryptoKit
import Foundation
import UIKit

final class SourceSyncManager: @unchecked Sendable {
    static let shared = SourceSyncManager()

    private enum Kind: String {
        case source = "src"
        case list = "lst"
    }

    private let store = NSUbiquitousKeyValueStore.default
    private let lock = NSLock()

    /// kv key -> timestamp of the last entry already reflected locally
    private let appliedKey = "SourceSync.applied"
    /// whether local state has been uploaded once
    private let seededKey = "SourceSync.seeded"

    private var applyTask: Task<Void, Never>?
    private var applyAgain = false
    private var registered = false

    private var isEnabled: Bool {
        AppSettings.general.icloudSync.get()
    }

    private init() {}

    // MARK: Setup

    func register() {
        let alreadyRegistered = lock.withLock {
            let value = registered
            registered = true
            return value
        }
        guard !alreadyRegistered else { return }

        let center = NotificationCenter.default
        center.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: store,
            queue: nil
        ) { [weak self] _ in
            self?.scheduleApply()
        }
        center.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.store.synchronize()
            self?.scheduleApply()
        }
        center.addObserver(
            forName: .init(AppSettings.general.icloudSync.key),
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            if !self.isEnabled {
                // changes made while disabled aren't recorded; merge local state again when re-enabled
                UserDefaults.standard.set(false, forKey: self.seededKey)
            }
            self.scheduleApply()
        }

        store.synchronize()
        scheduleApply()
    }

    // MARK: Local changes (called from SourceManager)

    func recordSource(key: String, installed: Bool) {
        record(kind: .source, id: key, on: installed)
    }

    func recordSourceList(url: URL, added: Bool) {
        record(kind: .list, id: url.absoluteString, on: added)
    }

    private func record(kind: Kind, id: String, on: Bool) {
        guard isEnabled else { return }
        let kvKey = Self.kvKey(kind: kind, id: id)
        let existing = entry(forKVKey: kvKey)
        if let existing, existing.on == on {
            return // already reflects this state (e.g. applying a remote change)
        }
        if existing == nil && !on {
            return // never synced (e.g. custom source), nothing to remove remotely
        }
        let t = Date().timeIntervalSince1970
        store.set(["id": id, "on": on, "t": t], forKey: kvKey)
        setApplied(kvKey, t)
    }

    // MARK: Remote changes

    private func scheduleApply() {
        guard isEnabled else { return }
        lock.lock()
        if applyTask != nil {
            applyAgain = true
            lock.unlock()
            return
        }
        applyTask = Task { [weak self] in
            guard let self else { return }
            while true {
                await self.applyRemoteChanges()
                let again = self.lock.withLock {
                    if self.applyAgain {
                        self.applyAgain = false
                        return true
                    }
                    self.applyTask = nil
                    return false
                }
                if !again { break }
            }
        }
        lock.unlock()
    }

    private func applyRemoteChanges() async {
        guard isEnabled else { return }
        let manager = SourceManager.shared
        await manager.waitForSourcesLoad()
        await manager.waitForSourceListsLoad()

        if !UserDefaults.standard.bool(forKey: seededKey) {
            await seedLocalState()
            UserDefaults.standard.set(true, forKey: seededKey)
        }

        let entries = allEntries()

        // 1. source lists
        var listsChanged = false
        for (kvKey, entry) in entries where entry.kind == .list && entry.t > applied(kvKey) {
            guard let url = URL(string: entry.id) else {
                setApplied(kvKey, entry.t)
                continue
            }
            let present = await manager.getSourceListURLs().contains(url)
            if entry.on && !present {
                _ = await manager.addSourceList(url: url, allowUnavailable: true)
                listsChanged = true
            } else if !entry.on && present {
                await manager.removeSourceList(url: url)
                listsChanged = true
            }
            setApplied(kvKey, entry.t)
        }
        if listsChanged {
            await manager.waitForSourceListsLoad()
        }

        // 2. sources
        let installedKeys = await installedExternalSourceKeys()
        var toInstall: [String: (kvKey: String, t: Double)] = [:]
        for (kvKey, entry) in entries where entry.kind == .source && entry.t > applied(kvKey) {
            if entry.on {
                if installedKeys.contains(entry.id) {
                    setApplied(kvKey, entry.t)
                } else {
                    toInstall[entry.id] = (kvKey, entry.t)
                }
            } else {
                if installedKeys.contains(entry.id) {
                    await manager.remove(sourceKey: entry.id)
                }
                setApplied(kvKey, entry.t)
            }
        }

        guard !toInstall.isEmpty else { return }
        if let (stream, _) = await manager.installExternalSources(keys: Set(toInstall.keys)) {
            for await key in stream {
                if let item = toInstall[key] {
                    setApplied(item.kvKey, item.t)
                }
            }
        }
        // sources that couldn't be installed (not in any loaded list) stay pending and are retried later
        LogManager.logger.info("SourceSync: applied remote changes, pending install: \(toInstall.count)")
    }

    /// Upload local items that the cloud doesn't know about yet (first run only).
    private func seedLocalState() async {
        let t = Date().timeIntervalSince1970
        for url in await SourceManager.shared.getSourceListURLs() {
            let kvKey = Self.kvKey(kind: .list, id: url.absoluteString)
            if entry(forKVKey: kvKey) == nil {
                store.set(["id": url.absoluteString, "on": true, "t": t], forKey: kvKey)
                setApplied(kvKey, t)
            }
        }
        for key in await installedExternalSourceKeys() {
            let kvKey = Self.kvKey(kind: .source, id: key)
            if entry(forKVKey: kvKey) == nil {
                store.set(["id": key, "on": true, "t": t], forKey: kvKey)
                setApplied(kvKey, t)
            }
        }
    }

    private func installedExternalSourceKeys() async -> Set<String> {
        await CoreDataManager.shared.container.performBackgroundTask { context in
            Set(
                CoreDataManager.shared.getSources(context: context)
                    .filter { $0.customSource == nil }
                    .compactMap(\.id)
            )
        }
    }

    // MARK: Storage helpers

    private struct Entry {
        let kind: Kind
        let id: String
        let on: Bool
        let t: Double
    }

    private static func kvKey(kind: Kind, id: String) -> String {
        let digest = SHA256.hash(data: Data(id.utf8))
        let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return "sync.\(kind.rawValue).\(hex)"
    }

    private func entry(forKVKey kvKey: String) -> Entry? {
        guard
            let parts = kvKey.split(separator: ".").dropFirst().first,
            let kind = Kind(rawValue: String(parts)),
            let dict = store.dictionary(forKey: kvKey),
            let id = dict["id"] as? String,
            let on = dict["on"] as? Bool,
            let t = dict["t"] as? Double
        else { return nil }
        return Entry(kind: kind, id: id, on: on, t: t)
    }

    private func allEntries() -> [(String, Entry)] {
        store.dictionaryRepresentation.keys
            .filter { $0.hasPrefix("sync.") }
            .compactMap { key in entry(forKVKey: key).map { (key, $0) } }
    }

    private func applied(_ kvKey: String) -> Double {
        lock.lock()
        defer { lock.unlock() }
        let dict = UserDefaults.standard.dictionary(forKey: appliedKey) ?? [:]
        return dict[kvKey] as? Double ?? 0
    }

    private func setApplied(_ kvKey: String, _ t: Double) {
        lock.lock()
        defer { lock.unlock() }
        var dict = UserDefaults.standard.dictionary(forKey: appliedKey) ?? [:]
        dict[kvKey] = t
        UserDefaults.standard.set(dict, forKey: appliedKey)
    }
}
