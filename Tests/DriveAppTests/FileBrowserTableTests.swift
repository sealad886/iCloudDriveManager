import AppKit
import DriveCore
import SwiftUI
import XCTest

@testable import iCloudDriveManager

final class FileBrowserTableTests: XCTestCase {
    func testLargeFileTableRendersVisibleRowsAndSelectsAcrossFullScope() async throws {
        let count = 160_453
        let root = URL(fileURLWithPath: "/tmp/file-browser-fixture", isDirectory: true)
        let items = (0..<count).map { index in
            let name = "file\(index)"
            return DriveItem(
                url: root.appendingPathComponent(name, isDirectory: false),
                name: name, relativePath: name, state: .cloudOnly)
        }
        let ascendingQuery = FileListQuery(root: root, section: .all, search: "", ascending: true)
        let descendingQuery = FileListQuery(root: root, section: .all, search: "", ascending: false)
        let result = try await Task.detached { try ascendingQuery.execute(items: items) }.value
        let reversed = try await Task.detached { try descendingQuery.execute(items: items) }.value

        try await MainActor.run {
            _ = NSApplication.shared
            var selection = Set<String>()
            var ascending = true
            var stopped: [DriveItem] = []
            let hover = RowHoverController()
            var stopAllowed = false
            func browser(_ result: FileListQuery.Result, pageStart: Int = 0) -> FileBrowserTable {
                FileBrowserTable(
                    result: result,
                    selectedIDs: Binding(get: { selection }, set: { selection = $0 }),
                    ascending: Binding(get: { ascending }, set: { ascending = $0 }),
                    stopStatuses: [:], rowHover: hover, canStop: { _ in stopAllowed },
                    stop: { stopped = $0 }, showDetails: {}, pageStart: pageStart
                )
            }

            let initial = browser(result)
            let coordinator = initial.makeCoordinator()
            let scroll = coordinator.makeScrollView()
            let table = try XCTUnwrap(scroll.documentView as? NSTableView)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 700, height: 360),
                styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = scroll
            coordinator.update(initial, in: scroll)
            scroll.layoutSubtreeIfNeeded()
            table.layoutSubtreeIfNeeded()

            XCTAssertEqual(table.numberOfRows, FileBrowserTable.pageSize)
            XCTAssertEqual(table.accessibilityRows()?.count, FileBrowserTable.pageSize)
            XCTAssertEqual(table.tableColumns.map(\.title), ["Name", "Sync state", "Size", "Modified"])
            XCTAssertGreaterThan(try XCTUnwrap(table.headerView).frame.height, 0)
            var availableRows = 0
            table.enumerateAvailableRowViews { _, _ in availableRows += 1 }
            XCTAssertGreaterThan(availableRows, 0)
            XCTAssertLessThan(availableRows, 40)
            let firstCell = try XCTUnwrap(table.view(atColumn: 0, row: 0, makeIfNecessary: false))
            XCTAssertNil(table.view(atColumn: 0, row: FileBrowserTable.pageSize - 1, makeIfNecessary: false))
            coordinator.update(initial, in: scroll)
            XCTAssertIdentical(firstCell, table.view(atColumn: 0, row: 0, makeIfNecessary: false))

            let lastPageStart = (count - 1) / FileBrowserTable.pageSize * FileBrowserTable.pageSize
            let lastRow = count - 1 - lastPageStart
            coordinator.update(browser(result, pageStart: lastPageStart), in: scroll)
            XCTAssertEqual(table.numberOfRows, lastRow + 1)
            table.scrollRowToVisible(lastRow)
            scroll.layoutSubtreeIfNeeded()
            table.layoutSubtreeIfNeeded()
            XCTAssertNotNil(table.view(atColumn: 0, row: lastRow, makeIfNecessary: false))
            table.selectRowIndexes(IndexSet(integer: lastRow), byExtendingSelection: false)
            XCTAssertEqual(selection, [items[count - 1].id])

            let menu = try XCTUnwrap(table.menu)
            coordinator.menuNeedsUpdate(menu)
            XCTAssertEqual(menu.items.map(\.title), ["Show details"])
            stopAllowed = true
            coordinator.menuNeedsUpdate(menu)
            XCTAssertEqual(menu.items.map(\.title), ["Stop download", "Show details"])
            let selectedItem = items[count - 1]
            let replacement = DriveItem(
                url: selectedItem.url, name: selectedItem.name, relativePath: selectedItem.relativePath, state: .queued
            )
            let refreshed = try ascendingQuery.execute(items: [replacement])
            coordinator.update(browser(refreshed), in: scroll)
            menu.performActionForItem(at: 0)
            XCTAssertEqual(stopped, [selectedItem])

            coordinator.update(browser(result, pageStart: lastPageStart), in: scroll)
            table.selectAll(nil)
            XCTAssertEqual(selection.count, count)
            table.selectRowIndexes(IndexSet(integer: lastRow), byExtendingSelection: false)
            table.sortDescriptors = [NSSortDescriptor(key: "Name", ascending: false)]
            XCTAssertFalse(ascending)
            coordinator.update(browser(reversed), in: scroll)
            XCTAssertEqual(table.selectedRowIndexes, IndexSet(integer: 0))
            XCTAssertEqual(selection, [items[count - 1].id])
        }
    }
}
