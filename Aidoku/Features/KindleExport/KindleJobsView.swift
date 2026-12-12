//
//  KindleJobsView.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — the export jobs: progress, errors, retry, cancel, delete, and sending
//  the same chapters again as comic or novel when the automatic detection guessed wrong.
//

import SwiftUI

struct KindleJobsView: View {
    @ObservedObject private var center = KindleExportCenter.shared

    var body: some View {
        List {
            if center.jobs.isEmpty {
                Text(KindleL10n.string("KINDLE_NO_JOBS"))
                    .foregroundStyle(.secondary)
            }
            ForEach(center.jobs) { job in
                KindleJobRow(job: job, center: center)
                    .contextMenu { menu(for: job) }
                    .swipeActions {
                        Button(role: .destructive) {
                            center.remove(job)
                        } label: {
                            Label(KindleL10n.string("KINDLE_DELETE"), systemImage: "trash")
                        }
                        if job.status.isActive {
                            Button {
                                center.cancel(job)
                            } label: {
                                Label(KindleL10n.string("KINDLE_CANCEL"), systemImage: "xmark")
                            }
                        } else if !job.status.isSuccess {
                            Button {
                                center.retry(job)
                            } label: {
                                Label(KindleL10n.string("KINDLE_RETRY"), systemImage: "arrow.clockwise")
                            }
                            .tint(.blue)
                        }
                    }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if center.jobs.contains(where: { !$0.exportedParts.isEmpty }) {
                Text(KindleL10n.string("KINDLE_MANUAL_IMPORT_HINT"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.bar)
            }
        }
        .navigationTitle(KindleL10n.string("KINDLE_JOBS"))
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(KindleL10n.string("KINDLE_CLEAR_FINISHED")) {
                    center.removeFinished()
                }
                .disabled(!center.jobs.contains { !$0.status.isActive })
            }
        }
    }

    @ViewBuilder
    private func menu(for job: KindleExportJob) -> some View {
        if job.status.isActive {
            Button {
                center.cancel(job)
            } label: {
                Label(KindleL10n.string("KINDLE_CANCEL"), systemImage: "xmark.circle")
            }
        } else {
            ForEach(Array(job.exportedParts.enumerated()), id: \.offset) { _, part in
                Button {
                    center.saveToFiles(job, part: part)
                } label: {
                    Label(
                        job.exportedParts.count > 1
                            ? "\(KindleL10n.string("KINDLE_SAVE_TO_FILES")): \(part.title)"
                            : KindleL10n.string("KINDLE_SAVE_TO_FILES"),
                        systemImage: "square.and.arrow.down"
                    )
                }
            }
            if !job.status.isSuccess {
                Button {
                    center.retry(job)
                } label: {
                    Label(KindleL10n.string("KINDLE_RETRY"), systemImage: "arrow.clockwise")
                }
            }
            Button {
                center.resend(job, as: .comic)
            } label: {
                Label(KindleL10n.string("KINDLE_RESEND_AS_COMIC"), systemImage: "photo.on.rectangle")
            }
            Button {
                center.resend(job, as: .novel)
            } label: {
                Label(KindleL10n.string("KINDLE_RESEND_AS_NOVEL"), systemImage: "text.book.closed")
            }
        }
        Button(role: .destructive) {
            center.remove(job)
        } label: {
            Label(KindleL10n.string("KINDLE_DELETE"), systemImage: "trash")
        }
    }
}

private struct KindleJobRow: View {
    let job: KindleExportJob
    @ObservedObject var center: KindleExportCenter

    private var statusText: String {
        switch job.status {
            case .queued: KindleL10n.string("KINDLE_STATUS_QUEUED")
            case .preparing: KindleL10n.string("KINDLE_STATUS_PREPARING")
            case .building: KindleL10n.string("KINDLE_STATUS_BUILDING")
            case .sending: sendingText
            case .waitingToRetry: KindleL10n.string("KINDLE_STATUS_WAITING_RETRY")
            case .completed: KindleL10n.format("KINDLE_STATUS_COMPLETED", job.parts.count)
            case .exported: exportedText
            case .failed: KindleL10n.string("KINDLE_STATUS_FAILED")
            case .cancelled: KindleL10n.string("KINDLE_STATUS_CANCELLED")
        }
    }

    private var sendingText: String {
        if job.parts.count > 1 {
            return KindleL10n.format("KINDLE_STATUS_SENDING_PART", job.currentPart + 1, job.parts.count)
        }
        return KindleL10n.string("KINDLE_STATUS_SENDING")
    }

    private var exportedText: String {
        let sent = job.parts.filter(\.sent).count
        if sent > 0 {
            return KindleL10n.format("KINDLE_STATUS_EXPORTED_MIXED", sent, job.exportedParts.count)
        }
        return KindleL10n.string("KINDLE_STATUS_EXPORTED")
    }

    /// What was sent: the volume or chapter for a single entry (a tankōbon is often one “chapter” in the
    /// source), the volume range for several when known.
    private var selectionLabel: String? {
        let unit = KindleL10n.string(job.kind == .novel ? "KINDLE_UNIT_NOVEL" : "KINDLE_UNIT_COMIC")
        return KindleBookNaming.selectionLabel(KindleBookAssembler.sortChapters(job.chapters), unit: unit)
    }

    private var details: String {
        var items: [String] = []
        if job.chapters.count != 1 {
            items.append(KindleL10n.format("KINDLE_CHAPTER_COUNT", job.chapters.count))
        }
        if let kind = job.kind {
            items.append(KindleL10n.string(kind == .comic ? "KINDLE_KIND_COMIC" : "KINDLE_KIND_NOVEL"))
        }
        let bytes = job.parts.reduce(0) { $0 + $1.bytes }
        if bytes > 0 {
            items.append(Self.size(bytes))
        }
        return items.joined(separator: " · ")
    }

    private static func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// Whether the per-book list is worth showing.
    private var showsParts: Bool {
        !job.status.isActive && (job.parts.count > 1 || !job.exportedParts.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(job.title)
                .font(.headline)
                .lineLimit(2)
            if let selectionLabel {
                Text(selectionLabel)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            HStack {
                Text(statusText)
                    .foregroundStyle(job.status == .exported ? Color.orange : Color.secondary)
                Spacer()
                Text(details)
                    .foregroundStyle(.secondary)
            }
            .font(.footnote)
            if job.status.isActive && job.status != .queued {
                ProgressView(value: min(1, max(0, job.progress)))
            }
            if let error = job.errorMessage, job.status == .failed || job.status == .waitingToRetry {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            if !job.skippedChapters.isEmpty {
                Text(KindleL10n.format("KINDLE_SKIPPED", job.skippedChapters.count))
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            if showsParts {
                ForEach(Array(job.parts.enumerated()), id: \.offset) { _, part in
                    partRow(part)
                }
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func partRow(_ part: KindleExportPart) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label {
                Text("\(part.title) · \(Self.size(part.bytes))")
            } icon: {
                Image(systemName: part.sent ? "checkmark.circle" : part.isExported ? "doc.zipper" : "circle")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if part.isExported {
                Text(KindleL10n.string(
                    part.exportReason == .mailNotConfigured ? "KINDLE_PART_EXPORTED_NO_MAIL" : "KINDLE_PART_EXPORTED_TOO_LARGE"
                ))
                .font(.caption)
                .foregroundStyle(.orange)
                if center.exportedFile(job, part: part) != nil {
                    Button {
                        center.saveToFiles(job, part: part)
                    } label: {
                        Label(KindleL10n.string("KINDLE_SAVE_TO_FILES"), systemImage: "square.and.arrow.down")
                            .font(.subheadline)
                    }
                    .buttonStyle(.bordered)
                } else {
                    Text(KindleL10n.string("KINDLE_EXPORT_FILE_MISSING"))
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
    }
}
