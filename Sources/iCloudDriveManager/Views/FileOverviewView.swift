import DriveCore
import Foundation
import SwiftUI

struct FileOverviewView: View {
    @EnvironmentObject private var model: DriveViewModel
    let section: DriveSection
    let search: String
    @Binding var selectedIDs: Set<String>
    @Binding var showingInspector: Bool
    @State private var ascending = true
    @State private var pageStart = 0
    @State private var result = FileListQuery.Result()
    @State private var pendingItems: [DriveItem]?
    @State private var query: FileListQuery?
    @State private var queryTask: Task<Void, Never>?
    @StateObject private var rowHover = RowHoverController()

    private var fileQuery: FileListQuery {
        FileListQuery(root: model.rootURL, section: section, search: search, ascending: ascending)
    }

    private var isUpdatingList: Bool { queryTask != nil }

    private var visiblePageStart: Int { min(pageStart, lastPageStart(total: result.items.count)) }

    private var hasCurrentDownloadScope: Bool {
        query == fileQuery && (!model.isFileDiscoveryComplete || !isUpdatingList)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            overviewHeader
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text(section.title)
                    .font(.system(size: 13, weight: .semibold))
                Text(result.items.count, format: .number)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                Spacer()
                if isUpdatingList || model.isGathering {
                    ProgressView().controlSize(.small)
                    Text(scanStatus)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                if model.isShowingLongDiscoveryNotice {
                    Button("Continue", action: model.continueDiscovery)
                        .help("Dismiss the long scan notice and keep scanning")
                }
                if model.isGathering {
                    Button("Cancel scan", action: model.cancelDiscovery)
                        .help("Stop discovery and keep the files already found")
                }
                if section == .all || section == .activity {
                    stopDownloadsMenu
                }
            }
            .controlSize(.small)
            .padding(.horizontal, 22)
            .padding(.top, 23)
            .padding(.bottom, 12)
            .fixedSize(horizontal: false, vertical: true)

            fileTable
                .layoutPriority(-1)

            if result.items.count > FileBrowserTable.pageSize {
                paginationFooter
            }

            HStack(spacing: 12) {
                if selectedIDs.isEmpty {
                    Label("Select files to view details", systemImage: "cursorarrow")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(selectedIDs.count) selected")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    if selectedIDs.contains(where: { id in
                        result.index(of: id).map { model.canStopSystemDownload(result.items[$0]) } ?? false
                    }) {
                        Button("Stop selected downloads") { model.stopSystemDownloads(result.files(for: selectedIDs)) }
                    }
                    Button("Show details") { showingInspector = true }
                }
                Spacer(minLength: 0)
                if let updated = model.lastUpdated {
                    Text("Updated \(updated, style: .time)")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .help("Time of the latest metadata snapshot")
                }
            }
            .controlSize(.small)
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { model.beginFileObservation() }
        .onReceive(model.$items) { items in
            updateQuery(fileQuery, items: items)
        }
        .onChange(of: fileQuery) { _, query in
            updateQuery(query, items: model.items)
        }
        .onChange(of: visiblePageStart) { _, _ in rowHover.dismiss() }
        .onDisappear {
            rowHover.dismiss()
            queryTask?.cancel()
            queryTask = nil
            pendingItems = nil
            query = nil
            pageStart = 0
            result = FileListQuery.Result()
        }
    }

    private var paginationFooter: some View {
        let total = result.items.count
        let start = visiblePageStart
        let last = lastPageStart(total: total)
        let size = FileBrowserTable.pageSize
        let end = min(start + size, total)
        return HStack(spacing: 8) {
            Text("\((start + 1).formatted())–\(end.formatted()) of \(total.formatted())")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .accessibilityLabel(
                    "Files \((start + 1).formatted()) through \(end.formatted()) of \(total.formatted())"
                )
            Spacer(minLength: 4)
            Button("First") { pageStart = 0 }
                .disabled(start == 0)
            Button("Previous") { pageStart = max(0, start - size) }
                .disabled(start == 0)
            Button("Next") { pageStart = min(last, start + size) }
                .disabled(start == last)
            Button("Last") { pageStart = last }
                .disabled(start == last)
        }
        .controlSize(.small)
        .padding(.horizontal, 22)
        .padding(.top, 8)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func lastPageStart(total: Int) -> Int {
        let size = FileBrowserTable.pageSize
        return (max(0, total - 1) / size) * size
    }

    private var scanStatus: String {
        if model.isShowingLongDiscoveryNotice { return "Scan still running…" }
        return model.isGathering ? "Reading file metadata…" : "Updating file list…"
    }

    private var stopDownloadsMenu: some View {
        HStack(spacing: 8) {
            Menu("Stop downloads") {
                ForEach(FileListQuery.DownloadCategory.allCases, id: \.self) { category in
                    let candidates = result.downloadCandidates
                    let title =
                        category == .all
                        ? "\(category.rawValue) (\(candidates.count.formatted()))"
                        : "\(category.rawValue)…"
                    Button(title) {
                        guard hasCurrentDownloadScope else { return }
                        let categoryScope = "\(section.title) · \(category.rawValue)"
                        let scope = search.isEmpty ? categoryScope : "\(categoryScope) · Search “\(search)”"
                        model.stopDownloadGroup(
                            candidates, scope: scope, isPartial: !model.isFileDiscoveryComplete, category: category)
                    }
                    .disabled(candidates.isEmpty)
                }
            }
            .disabled(
                model.isDryRun || model.isStoppingDownloadGroup || model.rootURL == nil || !hasCurrentDownloadScope
            )
            .help("Request stops for queued or active downloads in the current view and search.")
            if model.isDryRun {
                Text("Enable Allow Stops")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }

    @MainActor
    private func updateQuery(_ requested: FileListQuery, items: [DriveItem]) {
        let sameQuery = query == requested
        if !sameQuery {
            rowHover.dismiss()
            pageStart = 0
            if query?.root != requested.root || query?.section != requested.section || query?.search != requested.search
            {
                selectedIDs.removeAll()
                result = FileListQuery.Result()
            }
            queryTask?.cancel()
            queryTask = nil
            query = requested
        }
        pendingItems = items
        guard queryTask == nil else { return }

        let previousResult = sameQuery ? result : FileListQuery.Result()
        queryTask = Task { @MainActor in
            // Process one snapshot to completion and keep only the latest waiting snapshot.
            var previous = previousResult
            while !Task.isCancelled, let items = pendingItems {
                pendingItems = nil
                let candidates = previous
                let worker = Task.detached(priority: .userInitiated) {
                    try requested.execute(items: items, previous: candidates)
                }
                let next = await withTaskCancellationHandler {
                    try? await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard !Task.isCancelled, model.rootURL == requested.root else { return }
                guard let next else { break }
                if selectedIDs.contains(where: { next.index(of: $0) == nil }) {
                    selectedIDs = selectedIDs.filter { next.index(of: $0) != nil }
                }
                result = next
                pageStart = min(pageStart, lastPageStart(total: next.items.count))
                previous = next
            }
            guard !Task.isCancelled else { return }
            queryTask = nil
        }
    }

    private var overviewHeader: some View {
        VStack(alignment: .leading, spacing: 19) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Sync overview")
                        .font(.system(size: 26, weight: .semibold))
                        .tracking(-0.5)
                    Text("Files discovered in your selected folder.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(model.rootURL?.path ?? "")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(model.rootURL?.path ?? "")
                }
                Spacer(minLength: 15)
                Label(
                    "Observing",
                    systemImage: "dot.radiowaves.left.and.right"
                )
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(BrandTheme.accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(BrandTheme.accent.opacity(0.09), in: Capsule())
            }
            SystemActivityView(
                snapshot: model.systemActivity,
                isReading: model.isReadingSystemActivity,
                error: model.systemActivityError
            )
            HStack(spacing: 0) {
                metric(
                    title: "Discovered items", value: model.items.count.formatted(), symbol: "doc.on.doc",
                    tint: .primary)
                Divider().frame(height: 39)
                metric(
                    title: "Folder activity reported",
                    value: reportedCount(model.reportedActivityCount),
                    symbol: "arrow.triangle.2.circlepath", tint: .blue)
                Divider().frame(height: 39)
                metric(
                    title: "Folder issues reported", value: reportedCount(model.reportedIssueCount),
                    symbol: "exclamationmark.circle", tint: .orange)
            }
            .padding(.vertical, 16)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.05))
            }
            Label("Selected folder only · Apple controls transfer scheduling", systemImage: "info.circle")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 22)
        .padding(.top, 24)
        .padding(.bottom, 1)
    }

    private func reportedCount(_ count: Int) -> String {
        if count == 0 && model.unknownItemCount > 0 { return "Unavailable" }
        return count.formatted()
    }

    private func metric(title: String, value: String, symbol: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 25, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 18)
        .accessibilityElement(children: .combine)
    }

    private var fileTable: some View {
        FileBrowserTable(
            result: result,
            selectedIDs: $selectedIDs,
            ascending: $ascending,
            stopStatuses: model.downloadStopStatuses,
            rowHover: rowHover,
            canStop: model.canStopSystemDownload,
            stop: model.stopSystemDownloads,
            showDetails: { showingInspector = true },
            pageStart: visiblePageStart
        )
        .frame(minHeight: 0, maxHeight: .infinity)
        .overlay {
            if result.items.isEmpty {
                emptyState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 11) {
            if isUpdatingList || model.isGathering {
                ProgressView().controlSize(.large)
            } else {
                Image(systemName: emptySymbol)
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(.secondary)
            }
            Text(emptyTitle)
                .font(.system(size: 14, weight: .semibold))
            Text(emptyDescription)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 330)
        }
        .padding(30)
    }

    private var emptySymbol: String {
        if !search.isEmpty { return "magnifyingglass" }
        if model.isGathering { return "arrow.triangle.2.circlepath" }
        return section == .attention ? "checkmark.circle" : "icloud"
    }

    private var emptyTitle: String {
        if isUpdatingList { return "Updating file list" }
        if !search.isEmpty { return "No matching files" }
        if model.isGathering { return "Reading file metadata" }
        if section == .attention || section == .activity, model.unknownItemCount > 0 {
            return "Per-file sync metadata unavailable"
        }
        if section == .attention { return "No reported issues" }
        if section == .activity { return "No reported sync activity" }
        if section == .cloud { return "No cloud-only files reported" }
        return "No iCloud files reported"
    }

    private var emptyDescription: String {
        if isUpdatingList { return "Sorting and filtering the files discovered in your selected folder." }
        if !search.isEmpty { return "Try another file name or folder path." }
        if model.isGathering { return "Reading file metadata directly from your selected folder." }
        return "This view depends on the metadata macOS provides. Finder may show additional items or sync information."
    }
}
