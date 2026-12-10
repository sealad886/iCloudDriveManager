import DriveCore
import SwiftUI

struct SystemDownloadInventoryView: View {
    @EnvironmentObject private var model: DriveViewModel
    @Binding var search: String
    @State private var page: SystemDownloadPage?
    @State private var searchError: (query: String, message: String)?
    @State private var requestID: UUID?
    @State private var isRefreshing = false
    @State private var pendingRefreshUptime: UInt64 = 0
    @State private var displayedSearch = ""
    @State private var displayedRefreshUptime: UInt64 = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Outstanding downloads", systemImage: "list.bullet.rectangle")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                if requestID != nil { ProgressView().controlSize(.small) }
                Button("Refresh list") { model.refreshSystemDownloadInventory() }
            }
            if let searchError, searchError.query == query {
                Label(searchError.message, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
            if let page {
                inventory(page)
            } else if requestID != nil {
                Text("Reading outstanding jobs and their file locations…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear {
            let uptime = model.systemRefreshUptime
            if requestID == nil, page == nil || displayedRefreshUptime < uptime {
                load(minimumObservationUptime: uptime)
            }
        }
        .onDisappear {
            requestID = nil
            isRefreshing = false
            pendingRefreshUptime = 0
        }
        .onChange(of: model.systemRefreshUptime) { _, uptime in load(minimumObservationUptime: uptime) }
        .task(id: search) {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            if page == nil, searchError?.query == query { return }
            if searchError?.query != query { searchError = nil }
            guard page == nil || displayedSearch != query else { return }
            load()
        }
    }

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func inventory(_ page: SystemDownloadPage) -> some View {
        let canPage = requestID == nil && displayedSearch == query
        let lastOffset = max(0, page.matchingCount - 1) / SystemDownloadPage.pageSize * SystemDownloadPage.pageSize
        return VStack(alignment: .leading, spacing: 8) {
            Text("\(page.listedCount.formatted()) jobs listed · Observed \(page.backlog.observedAt, style: .time)")
                .font(.callout)
                .foregroundStyle(.secondary)
            if page.listedCount != page.backlog.pendingItemCount {
                Label(
                    "The provider counted \(page.backlog.pendingItemCount.formatted()) items and listed \(page.listedCount.formatted()) jobs in this snapshot.",
                    systemImage: "exclamationmark.triangle"
                )
                .font(.callout)
                .foregroundStyle(.orange)
            }
            if page.resolvedCount < page.listedCount {
                Text(
                    "\((page.listedCount - page.resolvedCount).formatted()) jobs shown by item ID because a path was unavailable."
                )
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            if page.rows.isEmpty {
                Text(
                    displayedSearch.isEmpty
                        ? "This snapshot contains no listed downloads." : "No jobs match this search."
                )
                .font(.callout)
                .foregroundStyle(.secondary)
            } else {
                Table(page.rows) {
                    TableColumn("File") { row in
                        Text(row.path.map { ($0 as NSString).lastPathComponent } ?? row.id)
                    }
                    .width(min: 180, ideal: 250)
                    TableColumn("Location") { row in
                        Text(
                            row.path.map {
                                (($0 as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
                            }
                                ?? "Path unavailable"
                        )
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    }
                    .width(min: 180, ideal: 340)
                    TableColumn("Status") { row in
                        Text(row.isRunning ? "Running" : "Pending")
                    }
                    .width(80)
                }
                .frame(height: min(330, CGFloat(page.rows.count) * 23 + 35))
                .accessibilityLabel("Outstanding iCloud Drive downloads")
                HStack {
                    Text(
                        "\((page.offset + 1).formatted())–\((page.offset + page.rows.count).formatted()) of \(page.matchingCount.formatted())"
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    Spacer()
                    Button("First") { load() }
                        .disabled(!canPage || page.offset == 0)
                    Button("Previous") { load(offset: page.offset - SystemDownloadPage.pageSize) }
                        .disabled(!canPage || page.offset == 0)
                    Button("Next") { load(offset: page.offset + SystemDownloadPage.pageSize) }
                        .disabled(!canPage || page.offset == lastOffset)
                    Button("Last") { load(offset: lastOffset) }
                        .disabled(!canPage || page.offset == lastOffset)
                }
            }
        }
    }

    private func load(offset: Int = 0, minimumObservationUptime: UInt64 = 0) {
        if isRefreshing {
            pendingRefreshUptime = max(pendingRefreshUptime, minimumObservationUptime)
            return
        }
        let id = UUID()
        let sentSearch = query
        let snapshotID = minimumObservationUptime > 0 ? nil : page?.snapshotID
        isRefreshing = snapshotID == nil
        requestID = id
        searchError = nil
        model.readSystemDownloadPage(
            snapshotID: snapshotID, search: sentSearch, offset: offset,
            minimumObservationUptime: minimumObservationUptime
        ) { response, failure in
            guard requestID == id else { return }
            requestID = nil
            isRefreshing = false
            searchError = failure.map { (query: sentSearch, message: $0) }
            if let response {
                page = response
                displayedSearch = sentSearch
                displayedRefreshUptime = max(displayedRefreshUptime, minimumObservationUptime)
            }
            if pendingRefreshUptime > 0 {
                let uptime = pendingRefreshUptime
                pendingRefreshUptime = 0
                load(minimumObservationUptime: uptime)
            } else if sentSearch != query, page == nil || displayedSearch != query {
                load()
            }
        }
    }
}
