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
            readFields: { _ in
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
            readFields: { _ in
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
        let batches = DiscoveryBatches()
        let result = try await MetadataDiscovery.scan(
            root: root, readFields: { _ in MetadataFields() },
            progress: { await batches.append($0) }
        )
        XCTAssertTrue(result.completed)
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
            readFields: { url in
                if url.lastPathComponent == "unavailable.txt" { throw CocoaError(.fileReadNoPermission) }
                return MetadataFields(isUbiquitous: false)
            },
            progress: { await batches.append($0) }
        )
        XCTAssertEqual(result.unreadable, 1)
        let candidates = await batches.candidates
        XCTAssertEqual(candidates.map(\.name), ["unavailable.txt"])
        XCTAssertEqual(candidates.first?.fields.syncFacts.state, .unknown)
    }
}
