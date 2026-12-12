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
                KindleJobRow(job: job)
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
                        } else if job.status != .completed {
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
            if job.status != .completed {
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

    private var statusText: String {
        switch job.status {
            case .queued: KindleL10n.string("KINDLE_STATUS_QUEUED")
            case .preparing: KindleL10n.string("KINDLE_STATUS_PREPARING")
            case .building: KindleL10n.string("KINDLE_STATUS_BUILDING")
            case .sending: sendingText
            case .waitingToRetry: KindleL10n.string("KINDLE_STATUS_WAITING_RETRY")
            case .completed: KindleL10n.format("KINDLE_STATUS_COMPLETED", job.parts.count)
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

    private var details: String {
        var items = [KindleL10n.format("KINDLE_CHAPTER_COUNT", job.chapters.count)]
        if let kind = job.kind {
            items.append(KindleL10n.string(kind == .comic ? "KINDLE_KIND_COMIC" : "KINDLE_KIND_NOVEL"))
        }
        let bytes = job.parts.reduce(0) { $0 + $1.bytes }
        if bytes > 0 {
            items.append(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
        }
        return items.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(job.title)
                .font(.headline)
                .lineLimit(2)
            HStack {
                Text(statusText)
                Spacer()
                Text(details)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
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
            if job.parts.count > 1 && !job.status.isActive {
                ForEach(Array(job.parts.enumerated()), id: \.offset) { _, part in
                    Label(part.title, systemImage: part.sent ? "checkmark.circle" : "circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }
}
