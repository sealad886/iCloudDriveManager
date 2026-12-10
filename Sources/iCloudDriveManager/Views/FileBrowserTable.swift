import AppKit
import DriveCore
import SwiftUI

struct FileBrowserTable: NSViewRepresentable {
    static let pageSize = 200

    let result: FileListQuery.Result
    @Binding var selectedIDs: Set<String>
    @Binding var ascending: Bool
    let stopStatuses: [String: DownloadStopStatus]
    let rowHover: RowHoverController
    let canStop: (DriveItem) -> Bool
    let stop: ([DriveItem]) -> Void
    let showDetails: () -> Void
    var pageStart = 0

    private var pageRange: Range<Int> {
        let start = min(max(0, pageStart), result.items.count)
        return start..<min(start + Self.pageSize, result.items.count)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.makeScrollView()
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(self, in: scroll)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        private var view: FileBrowserTable
        private var renderedOrderRevision: UUID?
        private var appliedSelection: Set<String> = []
        private var applyingUpdate = false
        private var pendingMenuStop: (() -> Void)?
        private weak var table: BrowserTable?

        init(_ view: FileBrowserTable) {
            self.view = view
        }

        func makeScrollView() -> NSScrollView {
            let table = BrowserTable()
            table.setAccessibilityIdentifier("file-table")
            table.setAccessibilityLabel("Files")
            table.dataSource = self
            table.delegate = self
            table.headerView = NSTableHeaderView()
            table.allowsMultipleSelection = true
            table.allowsEmptySelection = true
            table.allowsColumnReordering = false
            table.usesAutomaticRowHeights = false
            table.rowHeight = 54
            table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
            table.usesAlternatingRowBackgroundColors = true
            table.style = .fullWidth
            table.target = self
            table.doubleAction = #selector(openClickedRow)
            table.openSelection = { [weak self] in self?.view.showDetails() }
            table.selectAllResults = { [weak self] in self?.selectAllResults() }
            for column in Column.allCases {
                table.addTableColumn(column.makeColumn(ascending: view.ascending))
            }
            table.sortDescriptors = [NSSortDescriptor(key: Column.name.rawValue, ascending: view.ascending)]
            let menu = NSMenu()
            menu.delegate = self
            table.menu = menu
            self.table = table

            let scroll = NSScrollView()
            scroll.hasVerticalScroller = true
            scroll.hasHorizontalScroller = true
            scroll.autohidesScrollers = true
            scroll.documentView = table
            return scroll
        }

        func update(_ next: FileBrowserTable, in scroll: NSScrollView) {
            guard let table else { return }
            let previous = view
            view = next
            applyingUpdate = true
            defer { applyingUpdate = false }
            let rowOrderChanged = renderedOrderRevision != next.result.rowOrderRevision
            let pageChanged = previous.pageRange.lowerBound != next.pageRange.lowerBound
            if rowOrderChanged || pageChanged {
                let origin = scroll.contentView.bounds.origin
                let row = table.rows(in: table.visibleRect).location
                let topID = item(atTableRow: row, in: previous)?.id
                let offset = topID == nil ? 0 : origin.y - table.rect(ofRow: row).minY
                renderedOrderRevision = next.result.rowOrderRevision
                table.reloadData()
                if pageChanged {
                    next.rowHover.dismiss()
                    scroll.contentView.scroll(to: NSPoint(x: origin.x, y: 0))
                    scroll.reflectScrolledClipView(scroll.contentView)
                } else if origin.y > 0, let topID, let position = next.result.index(of: topID),
                    next.pageRange.contains(position)
                {
                    let newRow = position - next.pageRange.lowerBound
                    let proposed = NSRect(
                        x: origin.x, y: table.rect(ofRow: newRow).minY + offset,
                        width: scroll.contentView.bounds.width, height: scroll.contentView.bounds.height)
                    scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(proposed).origin)
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
            } else if previous.result.revision != next.result.revision || previous.stopStatuses != next.stopStatuses {
                let visible = table.rows(in: table.visibleRect)
                if visible.length > 0, visible.location < next.pageRange.count {
                    let changedRows = IndexSet(
                        (visible.location..<min(NSMaxRange(visible), next.pageRange.count)).filter { row in
                            let position = next.pageRange.lowerBound + row
                            let id = next.result.items[position].id
                            return previous.result.items[position] != next.result.items[position]
                                || previous.stopStatuses[id] != next.stopStatuses[id]
                        })
                    if !changedRows.isEmpty {
                        table.reloadData(
                            forRowIndexes: changedRows, columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
                    }
                }
            }
            if rowOrderChanged || pageChanged || appliedSelection != next.selectedIDs {
                let rows = IndexSet(
                    next.pageRange.lazy.filter { next.selectedIDs.contains(next.result.items[$0].id) }
                        .map { $0 - next.pageRange.lowerBound })
                if table.selectedRowIndexes != rows { table.selectRowIndexes(rows, byExtendingSelection: false) }
                appliedSelection = next.selectedIDs
            }
            if table.sortDescriptors.first?.ascending != next.ascending {
                table.sortDescriptors = [NSSortDescriptor(key: Column.name.rawValue, ascending: next.ascending)]
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { view.pageRange.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let identifier = tableColumn?.identifier,
                let column = Column(rawValue: identifier.rawValue), let item = item(atTableRow: row, in: view)
            else { return nil }
            let content = Cell(item: item, column: column, status: view.stopStatuses[item.id], rowHover: view.rowHover)
            if let host = tableView.makeView(withIdentifier: identifier, owner: nil) as? NSHostingView<Cell> {
                host.rootView = content
                return host
            }
            let host = NSHostingView(rootView: content)
            host.identifier = identifier
            host.sizingOptions = []
            return host
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !applyingUpdate, let table else { return }
            let ids = filesSelected(in: table)
            appliedSelection = ids
            if view.selectedIDs != ids { view.selectedIDs = ids }
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard !applyingUpdate, let ascending = tableView.sortDescriptors.first?.ascending,
                view.ascending != ascending
            else { return }
            view.rowHover.dismiss()
            view.ascending = ascending
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            pendingMenuStop = nil
            guard let table else { return }
            if item(atTableRow: table.clickedRow, in: view) != nil,
                !table.selectedRowIndexes.contains(table.clickedRow)
            {
                table.selectRowIndexes(IndexSet(integer: table.clickedRow), byExtendingSelection: false)
            }
            let menuSelection = appliedSelection
            guard !menuSelection.isEmpty else { return }
            let result = view.result
            if menuSelection.contains(where: { id in
                result.index(of: id).map { view.canStop(result.items[$0]) } ?? false
            }) {
                let title = menuSelection.count == 1 ? "Stop download" : "Stop selected downloads"
                let stop = view.stop
                pendingMenuStop = { stop(result.files(for: menuSelection)) }
                menu.addItem(withTitle: title, action: #selector(stopMenuSelection), keyEquivalent: "").target = self
            }
            menu.addItem(withTitle: "Show details", action: #selector(openDetails), keyEquivalent: "").target = self
        }

        private func filesSelected(in table: NSTableView) -> Set<String> {
            Set(table.selectedRowIndexes.compactMap { item(atTableRow: $0, in: view)?.id })
        }

        private func item(atTableRow row: Int, in view: FileBrowserTable) -> DriveItem? {
            guard 0..<view.pageRange.count ~= row else { return nil }
            return view.result.items[view.pageRange.lowerBound + row]
        }

        private func selectAllResults() {
            guard let table else { return }
            let ids = Set(view.result.items.lazy.map(\.id))
            applyingUpdate = true
            table.selectRowIndexes(IndexSet(integersIn: 0..<view.pageRange.count), byExtendingSelection: false)
            applyingUpdate = false
            appliedSelection = ids
            if view.selectedIDs != ids { view.selectedIDs = ids }
        }

        @objc private func stopMenuSelection() {
            let stop = pendingMenuStop
            pendingMenuStop = nil
            stop?()
        }

        @objc private func openDetails() { view.showDetails() }

        @objc private func openClickedRow() {
            if let table, item(atTableRow: table.clickedRow, in: view) != nil { view.showDetails() }
        }
    }

    private final class BrowserTable: NSTableView {
        var openSelection: (() -> Void)?
        var selectAllResults: (() -> Void)?

        override func selectAll(_ sender: Any?) {
            selectAllResults?()
        }

        override func keyDown(with event: NSEvent) {
            if !selectedRowIndexes.isEmpty, event.keyCode == 36 || event.keyCode == 76 {
                openSelection?()
            } else {
                super.keyDown(with: event)
            }
        }
    }

    private enum Column: String, CaseIterable {
        case name = "Name"
        case state = "Sync state"
        case size = "Size"
        case modified = "Modified"

        func makeColumn(ascending: Bool) -> NSTableColumn {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(rawValue))
            column.title = rawValue
            switch self {
            case .name:
                column.minWidth = 170
                column.width = 300
                column.resizingMask = [.autoresizingMask, .userResizingMask]
                column.sortDescriptorPrototype = NSSortDescriptor(key: rawValue, ascending: ascending)
            case .state:
                column.minWidth = 140
                column.width = 170
                column.resizingMask = .userResizingMask
            case .size, .modified:
                column.minWidth = 80
                column.width = 80
                column.resizingMask = .userResizingMask
            }
            return column
        }
    }

    private struct Cell: View {
        let item: DriveItem
        let column: Column
        let status: DownloadStopStatus?
        let rowHover: RowHoverController

        var body: some View {
            content
                .accessibilityElement(children: .combine)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .rowHoverCard(.file(item), id: item.id, controller: rowHover)
        }

        @ViewBuilder private var content: some View {
            switch column {
            case .name:
                HStack(spacing: 10) {
                    Image(systemName: DriveFormatting.fileSymbol(item))
                        .font(.system(size: 20, weight: .light))
                        .foregroundStyle(BrandTheme.accent)
                        .frame(width: 25)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                        Text(item.relativePath)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            case .state:
                VStack(alignment: .leading, spacing: 3) {
                    SyncStateLabel(item: item)
                    if let status {
                        Text(status.title)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .help(status.title)
                    }
                }
            case .size:
                Text(DriveFormatting.bytes(item.byteCount))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            case .modified:
                Group {
                    if let modified = item.modifiedAt {
                        Text(modified, format: .dateTime.month(.abbreviated).day())
                    } else {
                        Text("—")
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
        }
    }
}
