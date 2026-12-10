import Foundation
import XCTest

@testable import DriveCore

final class PathAccessTests: XCTestCase {
    func testExistingFolderAcceptsLeadingCombiningMarkAndRejectsSiblingPaths() throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString, isDirectory: true)
        let root = scratch.appendingPathComponent("Selected", isDirectory: true)
        let sibling = scratch.appendingPathComponent("Selected-Other", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: false)

        let filename = "\u{0301}report.txt"
        let child = root.appendingPathComponent(filename)
        let outside = sibling.appendingPathComponent(filename)
        try Data().write(to: child)
        try Data().write(to: outside)

        let folder = try XCTUnwrap(PathAccess.ExistingFolder(root))
        XCTAssertEqual(try folder.entry(child)?.relativePath, filename)
        XCTAssertNil(try folder.entry(outside))
    }

    func testContainmentUsesComponentsAndRejectsRootItself() throws {
        let root = URL(fileURLWithPath: "/tmp/Selected.example", isDirectory: true)
        XCTAssertNotNil(try PathAccess.validatedURL(root.appendingPathComponent("notes.txt"), within: root))
        XCTAssertThrowsError(try PathAccess.validatedURL(root, within: root))
        XCTAssertThrowsError(
            try PathAccess.validatedURL(
                URL(fileURLWithPath: "/tmp/Selected.example-Other/private.txt"), within: root
            ))
        XCTAssertThrowsError(
            try PathAccess.validatedURL(
                root.appendingPathComponent("../private.txt"), within: root
            ))
        XCTAssertThrowsError(
            try PathAccess.validatedURL(
                URL(string: "https://example.invalid/notes.txt")!, within: root
            ))
    }

    func testSymlinkCannotEscapeUserSelectedFolder() throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString, isDirectory: true)
        let root = scratch.appendingPathComponent("Selected", isDirectory: true)
        let outside = scratch.appendingPathComponent("Outside", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let link = root.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        XCTAssertThrowsError(try PathAccess.validatedURL(link.appendingPathComponent("private.txt"), within: root))
        try Data("outside fixture".utf8).write(to: outside.appendingPathComponent("existing.txt"))
        XCTAssertThrowsError(try PathAccess.validatedURL(link.appendingPathComponent("existing.txt"), within: root))
    }

    func testInternalSymlinkIsAllowedWithExistingAndMissingLeaves() throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString, isDirectory: true)
        let root = scratch.appendingPathComponent("Selected", isDirectory: true)
        let destination = root.appendingPathComponent("Destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let link = root.appendingPathComponent("Internal", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: destination)
        XCTAssertNoThrow(try PathAccess.validatedURL(link.appendingPathComponent("missing.txt"), within: root))
        try Data("inside fixture".utf8).write(to: destination.appendingPathComponent("existing.txt"))
        XCTAssertNoThrow(try PathAccess.validatedURL(link.appendingPathComponent("existing.txt"), within: root))
    }
}
