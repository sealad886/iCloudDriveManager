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
        let fixtures = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: fixtures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixtures) }
        let identities = try ["pending", "running", "unmatched"].map { name in
            let path = fixtures.appendingPathComponent(name)
            try Data("verification".utf8).write(to: path)
            return try XCTUnwrap(FileIdentity.read(at: path))
        }
        let query = FileListQuery(root: nil, section: .activity, search: "Match", ascending: true)
        let queued = item("Match/queued", state: .queued, fileIdentity: identities[1])
        let active = item("Match/active", state: .downloading, fileIdentity: identities[0])
        let unmatched = item("Match/unmatched", state: .downloading, fileIdentity: identities[2])
        let uploading = item("Match/uploading", state: .uploading)
        let directory = item("Match/folder", state: .queued, isDirectory: true)
        let outsideSearch = item("Other/queued", state: .queued)
        let first = try query.execute(items: [queued, active, unmatched, uploading, directory, outsideSearch])
        XCTAssertEqual(first.downloadCandidates, [active, queued, unmatched])

        let nowActive = item("Match/queued", state: .downloading, fileIdentity: identities[1])
        let next = try query.execute(
            items: [nowActive, active, unmatched, uploading, directory, outsideSearch], previous: first)
        XCTAssertEqual(next.rowOrderRevision, first.rowOrderRevision)
        XCTAssertEqual(next.downloadCandidates, [active, nowActive, unmatched])

        let membership = SystemDownloadMembership(
            observedAt: Date(), reportedRunningCount: 1, running: [identities[1]],
            reportedQueuedCount: 1, queued: [identities[0]])
        typealias DownloadCategory = FileListQuery.DownloadCategory
        XCTAssertEqual(DownloadCategory.active.select(next.downloadCandidates, membership: membership), [nowActive])
        XCTAssertEqual(DownloadCategory.queued.select(next.downloadCandidates, membership: membership), [active])
        XCTAssertEqual(
            DownloadCategory.all.select(next.downloadCandidates, membership: membership),
            [nowActive, active, unmatched])
        XCTAssertTrue(DownloadCategory.active.select(next.downloadCandidates, membership: nil).isEmpty)
    }

    private func item(
        _ relativePath: String, state: SyncState = .cloudOnly, isDirectory: Bool = false,
        fileIdentity: FileIdentity? = nil
    ) -> DriveItem {
        let url = URL(fileURLWithPath: "/tmp/file-list-query/\(relativePath)")
        return DriveItem(
            url: url, name: url.lastPathComponent, relativePath: relativePath, state: state,
            isDirectory: isDirectory, fileIdentity: fileIdentity
        )
    }
}
