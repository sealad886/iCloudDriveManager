import Foundation
import XCTest

@testable import DriveCore

final class ScopedDownloadStopTests: XCTestCase {
    func testFileIdentityMatchesHardLinksAndParentPathAliases() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let original = folder.appendingPathComponent("original.txt")
        let hardLink = folder.appendingPathComponent("hard-link.txt")
        let folderAlias = root.appendingPathComponent("folder-alias")
        let symbolicLink = folder.appendingPathComponent("symbolic-link.txt")
        try Data("fixture".utf8).write(to: original)
        try FileManager.default.linkItem(at: original, to: hardLink)
        try FileManager.default.createSymbolicLink(at: folderAlias, withDestinationURL: folder)
        try FileManager.default.createSymbolicLink(at: symbolicLink, withDestinationURL: original)

        let identity = try XCTUnwrap(FileIdentity.read(at: original))
        XCTAssertEqual(FileIdentity.read(at: hardLink), identity)
        XCTAssertEqual(FileIdentity.read(at: folderAlias.appendingPathComponent(original.lastPathComponent)), identity)
        XCTAssertNil(FileIdentity.read(at: symbolicLink))
        XCTAssertNil(FileIdentity.read(at: folder))
    }

    @MainActor
    func testStopRejectsSamePathReplacementWithMatchingSizeAndModificationTime() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let target = root.appendingPathComponent("target.txt")
        let renamed = root.appendingPathComponent("renamed.txt")
        let attributes: [FileAttributeKey: Any] = [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)]
        try Data("original".utf8).write(to: target)
        try FileManager.default.setAttributes(attributes, ofItemAtPath: target.path)
        let originalRead = await ScopedDownloadStop.read(target, within: root)
        let original = try XCTUnwrap(originalRead)
        let expected = DriveItem(
            url: target, name: target.lastPathComponent, relativePath: target.lastPathComponent,
            byteCount: original.fields.byteCount, modifiedAt: original.fields.modifiedAt, state: .queued,
            fileIdentity: original.fileIdentity)
        XCTAssertTrue(original.matches(expected))

        try FileManager.default.moveItem(at: target, to: renamed)
        try Data("replaced".utf8).write(to: target)
        try FileManager.default.setAttributes(attributes, ofItemAtPath: target.path)
        let replacementRead = await ScopedDownloadStop.read(target, within: root)
        let replacement = try XCTUnwrap(replacementRead)
        XCTAssertEqual(replacement.fields.byteCount, expected.byteCount)
        XCTAssertEqual(replacement.fields.modifiedAt, expected.modifiedAt)
        XCTAssertFalse(replacement.matches(expected))

        let outcome = await ScopedDownloadStop.stop(
            at: target, within: root, expectedFile: expected, stillAllowed: { true },
            onDispatched: { XCTFail("A replacement file must never dispatch a cancellation") })
        XCTAssertEqual(outcome, .unavailable)
    }

    func testGroupFreezesDistinctQueuedAndDownloadingLeavesWithinRoot() {
        let root = URL(fileURLWithPath: "/tmp/approved")
        let queued = item(root.appendingPathComponent("queued"), state: .queued)
        let downloading = item(root.appendingPathComponent("downloading"), state: .downloading)
        let candidates = ScopedDownloadStop.groupCandidates(
            [
                queued, downloading, queued,
                item(root.appendingPathComponent("folder"), state: .queued, directory: true),
                item(root.appendingPathComponent("upload"), state: .uploading),
                item(root.appendingPathComponent(".DS_Store"), state: .queued),
                item(URL(fileURLWithPath: "/tmp/approved-other/download"), state: .downloading),
            ], within: root)
        XCTAssertEqual(candidates.map(\.id), [queued.id, downloading.id])
    }

    @MainActor
    func testGroupStartsAtMostTheWorkerLimitAndDoesNotAdmitWorkAfterRevocation() async {
        let root = URL(fileURLWithPath: "/tmp/approved")
        let candidates = (0..<12).map { item(root.appendingPathComponent(String($0)), state: .queued) }
        let probe = GroupProbe()
        let summary = await ScopedDownloadStop.runGroup(
            candidates, concurrency: 3,
            stillAllowed: { probe.allowed },
            onProgress: { _ in },
            operation: { _ in
                probe.running += 1
                probe.highWaterMark = max(probe.highWaterMark, probe.running)
                probe.started += 1
                if probe.started == 3 { probe.allowed = false }
                while probe.allowed { await Task.yield() }
                probe.running -= 1
                return .interrupted
            }
        )
        XCTAssertEqual(probe.highWaterMark, 3)
        XCTAssertEqual(probe.started, 3)
        XCTAssertEqual(summary.interrupted, 3)
        XCTAssertEqual(summary.remaining, 9)
    }

    @MainActor
    func testCancelledGroupLeavesUnstartedFilesUnchecked() async {
        let root = URL(fileURLWithPath: "/tmp/approved")
        let candidates = (0..<4).map { item(root.appendingPathComponent(String($0)), state: .queued) }
        let probe = GroupProbe()
        let task = Task {
            await ScopedDownloadStop.runGroup(
                candidates, concurrency: 1, stillAllowed: { true }, onProgress: { _ in }
            ) { _ in
                probe.started += 1
                try? await Task.sleep(for: .seconds(60))
                return .interrupted
            }
        }
        while probe.started == 0 { await Task.yield() }
        task.cancel()
        let summary = await task.value
        XCTAssertEqual(summary.interrupted, 1)
        XCTAssertEqual(summary.remaining, 3)
    }

    @MainActor
    func testGroupSeparatesEachOutcomeFromUncheckedFiles() async {
        let root = URL(fileURLWithPath: "/tmp/approved")
        let outcomes: [ScopedDownloadStop.Outcome] = [
            .stopped, .completed, .unavailable, .noPublication, .publicationUnavailable, .unconfirmed, .interrupted,
        ]
        let candidates = outcomes.indices.map { item(root.appendingPathComponent(String($0)), state: .queued) }
        let summary = await ScopedDownloadStop.runGroup(
            candidates, concurrency: 2,
            stillAllowed: { true },
            onProgress: { _ in },
            operation: { item in outcomes[Int(item.name)!] }
        )
        XCTAssertEqual(summary.total, 7)
        XCTAssertEqual(summary.stopped, 1)
        XCTAssertEqual(summary.completed, 1)
        XCTAssertEqual(summary.unavailable, 3)
        XCTAssertEqual(summary.noPublication, 1)
        XCTAssertEqual(summary.publicationUnavailable, 1)
        XCTAssertEqual(summary.unconfirmed, 1)
        XCTAssertEqual(summary.interrupted, 1)
        XCTAssertEqual(summary.remaining, 0)
    }

    @MainActor
    private final class GroupProbe {
        var allowed = true
        var started = 0
        var running = 0
        var highWaterMark = 0
    }

    private func item(_ url: URL, state: SyncState, directory: Bool = false) -> DriveItem {
        DriveItem(
            url: url, name: url.lastPathComponent, relativePath: url.lastPathComponent,
            state: state, isDirectory: directory)
    }

    @MainActor
    func testRejectsTargetsWithoutAnEligibleCloudFile() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString, isDirectory: true)
        let root = scratch.appendingPathComponent("Selected", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let local = root.appendingPathComponent("local.txt")
        try Data("local fixture".utf8).write(to: local)
        let link = root.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: local)

        for target in [
            root, local, link, root.appendingPathComponent("missing.txt"),
            scratch.appendingPathComponent("outside.txt"),
        ] {
            let outcome = await ScopedDownloadStop.stop(
                at: target, within: root, stillAllowed: { true },
                onDispatched: { XCTFail("An ineligible target must never dispatch a cancellation") }
            )
            XCTAssertEqual(outcome, .unavailable, target.lastPathComponent)
        }
    }

    @MainActor
    func testNoLongerAuthorizedReturnsInterrupted() async {
        let root = FileManager.default.temporaryDirectory
        let outcome = await ScopedDownloadStop.stop(
            at: root.appendingPathComponent("unused.txt"), within: root, stillAllowed: { false },
            onDispatched: { XCTFail("An interrupted request must never dispatch a cancellation") }
        )
        XCTAssertEqual(outcome, .interrupted)
    }
}
