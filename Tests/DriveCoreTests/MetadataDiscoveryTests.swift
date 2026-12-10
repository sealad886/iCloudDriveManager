import Darwin
import Foundation
import XCTest

@testable import DriveCore

private actor DiscoveryBatches {
    private(set) var candidates: [MetadataCandidate] = []
    func append(_ batch: MetadataDiscoveryBatch) { candidates.append(contentsOf: batch.candidates) }
}

final class MetadataDiscoveryTests: XCTestCase {
    func testFilesystemDiscoveryPreservesUnknownAndHiddenEntriesWithoutAnIndex() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["visible.txt", ".pending.icloud"] {
            XCTAssertTrue(FileManager.default.createFile(atPath: root.appendingPathComponent(name).path, contents: nil))
        }
        let batches = DiscoveryBatches()
        let result = try await MetadataDiscovery.scan(
            root: root,
            readFields: { _, _ in
                XCTAssertEqual(
                    getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD),
                    IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
                return MetadataFields()
            },
            progress: { await batches.append($0) }
        )
        XCTAssertTrue(result.completed)
        XCTAssertEqual(result.inspected, 2)
        XCTAssertEqual(result.seenIDs.count, 2)
        let candidates = await batches.candidates
        XCTAssertEqual(Set(candidates.map(\.name)), ["visible.txt", ".pending.icloud"])
        XCTAssertTrue(candidates.allSatisfy { $0.fields.syncFacts.state == .unknown })
    }

    func testParallelBatchesKeepCanonicalIDsAndSkipFinderArtifacts() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let names = (0..<400).map { "cafe\u{301} \($0).txt" }
        let files = names.map { root.appendingPathComponent($0) }
        for url in files + [root.appendingPathComponent(".DS_Store")] {
            XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
        }
        let batches = DiscoveryBatches()
        let result = try await MetadataDiscovery.scan(
            root: root,
            parallelism: 4,
            readFields: { _, _ in
                XCTAssertEqual(
                    getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD),
                    IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
                return MetadataFields()
            },
            progress: { await batches.append($0) }
        )
        let records = await batches.candidates
        XCTAssertEqual(records.count, files.count)
        XCTAssertTrue(result.seenIDs == Set(files.map { $0.standardizedFileURL.absoluteString }))
        XCTAssertTrue(Set(records.map(\.name)) == Set(names))
    }

    func testMetadataReadRestoresThreadPolicyAfterFailure() {
        let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let scope = IOPOL_SCOPE_THREAD
        let previous = getiopolicy_np(type, scope)
        XCTAssertGreaterThanOrEqual(previous, 0)
        XCTAssertThrowsError(
            try MetadataFields.withoutMaterializingDatalessFiles {
                XCTAssertEqual(getiopolicy_np(type, scope), IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
                throw CocoaError(.fileReadUnknown)
            })
        XCTAssertEqual(getiopolicy_np(type, scope), previous)
    }

    func testFilesystemDiscoveryDoesNotFollowLinksOutsideSelectedRoot() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString, isDirectory: true)
        let root = scratch.appendingPathComponent("Selected", isDirectory: true)
        let outside = scratch.appendingPathComponent("Outside", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        XCTAssertTrue(
            FileManager.default.createFile(atPath: root.appendingPathComponent("visible.txt").path, contents: nil))
        XCTAssertTrue(
            FileManager.default.createFile(atPath: outside.appendingPathComponent("outside.txt").path, contents: nil))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("loop").path, withDestinationPath: "loop")
        let batches = DiscoveryBatches()
        let result = try await MetadataDiscovery.scan(
            root: root, readFields: { _, _ in MetadataFields() },
            progress: { await batches.append($0) }
        )
        XCTAssertTrue(result.completed)
        XCTAssertEqual(result.unreadable, 0)
        let candidates = await batches.candidates
        XCTAssertEqual(candidates.map(\.name), ["visible.txt"])
    }

    func testExplicitNonCloudMetadataIsExcludedButReadErrorsRemainUnknown() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["ordinary.txt", "unavailable.txt"] {
            XCTAssertTrue(FileManager.default.createFile(atPath: root.appendingPathComponent(name).path, contents: nil))
        }
        let batches = DiscoveryBatches()
        let result = try await MetadataDiscovery.scan(
            root: root,
            readFields: { url, _ in
                if url.lastPathComponent == "unavailable.txt" { throw CocoaError(.fileReadNoPermission) }
                return MetadataFields(isUbiquitous: false)
            },
            progress: { await batches.append($0) }
        )
        XCTAssertEqual(result.unreadable, 1)
        XCTAssertEqual(
            result.excludedIDs, [root.appendingPathComponent("ordinary.txt").standardizedFileURL.absoluteString])
        let candidates = await batches.candidates
        XCTAssertEqual(candidates.map(\.name), ["unavailable.txt"])
        XCTAssertEqual(candidates.first?.fields.syncFacts.state, .unknown)
        XCTAssertEqual(candidates.first?.resourceReadSucceeded, false)
    }

    func testDiscoveryDiscardsFieldsWhenSelectedFolderMovesDuringRead() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString, isDirectory: true)
        let root = scratch.appendingPathComponent("Selected", isDirectory: true)
        let moved = scratch.appendingPathComponent("Moved", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let file = root.appendingPathComponent("sample.txt")
        XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: nil))

        let batches = DiscoveryBatches()
        let result = try await MetadataDiscovery.scan(
            root: root,
            readFields: { _, _ in
                try FileManager.default.moveItem(at: root, to: moved)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
                try FileManager.default.linkItem(at: moved.appendingPathComponent("sample.txt"), to: file)
                return MetadataFields(isUbiquitous: true, isDownloading: true)
            },
            progress: { await batches.append($0) }
        )
        XCTAssertGreaterThan(result.unreadable, 0)
        XCTAssertTrue(result.seenIDs.isEmpty)
        let candidates = await batches.candidates
        XCTAssertTrue(candidates.isEmpty)
    }

    func testResourceReadRejectsReplacementInode() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("sample.txt")
        XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: nil))
        var original = stat()
        XCTAssertEqual(lstat(file.path, &original), 0)

        try MetadataFields.withoutMaterializingDatalessFiles {
            XCTAssertNoThrow(try MetadataFields.readResources(at: file, expectedInode: UInt64(original.st_ino)))
            try FileManager.default.moveItem(at: file, to: root.appendingPathComponent("previous.txt"))
            XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: nil))
            XCTAssertThrowsError(try MetadataFields.readResources(at: file, expectedInode: UInt64(original.st_ino))) {
                XCTAssertEqual(($0 as? POSIXError)?.code, .ESTALE)
            }
        }
    }
}
