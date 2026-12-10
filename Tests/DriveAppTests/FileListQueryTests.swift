import DriveCore
import Foundation
import XCTest

@testable import iCloudDriveManager

final class FileListQueryTests: XCTestCase {
    func testIncrementalResultsUpdateMetadataAndMatchFreshSort() throws {
        let query = FileListQuery(root: nil, section: .all, search: "", ascending: true)
        let file2 = item("A/file2")
        let duplicateName = item("B/file2")
        let file10 = item("A/file10")
        let deleted = item("A/deleted")

        let previous = try query.execute(items: [file10, duplicateName, deleted, file2])
        XCTAssertEqual(previous.items, [deleted, file2, duplicateName, file10])

        let updatedFile2 = item("A/file2", state: .current)
        let added = item("A/file3")
        let snapshot = [file10, updatedFile2, added, duplicateName]
        let incremental = try query.execute(items: snapshot, previous: previous)
        XCTAssertNotEqual(incremental.rowOrderRevision, previous.rowOrderRevision)
        XCTAssertEqual(incremental.items, [updatedFile2, duplicateName, added, file10])
        XCTAssertEqual(incremental.items, try query.execute(items: snapshot).items)
        XCTAssertEqual(incremental.files(for: [deleted.id, file10.id, file2.id]), [updatedFile2, file10])

        let refreshed = item("B/file2", state: .current)
        let sameRows = try query.execute(items: [file10, refreshed, added, updatedFile2], previous: incremental)
        XCTAssertEqual(sameRows.rowOrderRevision, incremental.rowOrderRevision)
        XCTAssertEqual(sameRows.files(for: [duplicateName.id]), [refreshed])
    }

    func testSearchUsesRelativePathAndRetainsSectionAndReverseSort() throws {
        let query = FileListQuery(root: nil, section: .cloud, search: "cafe", ascending: false)
        let pathMatch = item("Café/file2")
        let nameMatch = item("Other/Cafe file10")
        let wrongSection = item("Café/file20", state: .current)
        let wrongPath = item("Other/file20")
        let snapshot = [pathMatch, wrongPath, wrongSection, nameMatch]

        let result = try query.execute(items: snapshot)
        XCTAssertEqual(result.items, [pathMatch, nameMatch])
        XCTAssertEqual(result.files(for: Set(snapshot.map(\.id))), result.items)
    }

    func testScopedDownloadCandidatesTrackCurrentStatesWithoutChangingRowOrder() throws {
        let query = FileListQuery(root: nil, section: .activity, search: "Match", ascending: true)
        let queued = item("Match/queued", state: .queued)
        let active = item("Match/active", state: .downloading)
        let uploading = item("Match/uploading", state: .uploading)
        let directory = item("Match/folder", state: .queued, isDirectory: true)
        let outsideSearch = item("Other/queued", state: .queued)
        let first = try query.execute(items: [queued, active, uploading, directory, outsideSearch])
        XCTAssertEqual(first.downloadCandidates, [active, queued])

        let nowActive = item("Match/queued", state: .downloading)
        let next = try query.execute(items: [nowActive, active, uploading, directory, outsideSearch], previous: first)
        XCTAssertEqual(next.rowOrderRevision, first.rowOrderRevision)
        XCTAssertEqual(next.downloadCandidates, [active, nowActive])

        let runningPaths: Set<String> = [nowActive.url.path, outsideSearch.url.path]
        typealias DownloadCategory = FileListQuery.DownloadCategory
        XCTAssertEqual(DownloadCategory.active.select(next.downloadCandidates, runningPaths: runningPaths), [nowActive])
        XCTAssertEqual(DownloadCategory.queued.select(next.downloadCandidates, runningPaths: runningPaths), [active])
        XCTAssertEqual(
            DownloadCategory.all.select(next.downloadCandidates, runningPaths: runningPaths), [nowActive, active])
        XCTAssertTrue(DownloadCategory.active.select(next.downloadCandidates, runningPaths: nil).isEmpty)
    }

    private func item(_ relativePath: String, state: SyncState = .cloudOnly, isDirectory: Bool = false) -> DriveItem {
        let url = URL(fileURLWithPath: "/tmp/file-list-query/\(relativePath)")
        return DriveItem(
            url: url, name: url.lastPathComponent, relativePath: relativePath, state: state, isDirectory: isDirectory
        )
    }
}
