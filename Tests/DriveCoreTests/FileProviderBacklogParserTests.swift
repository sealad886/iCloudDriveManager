import XCTest

@testable import DriveCore

final class FileProviderBacklogParserTests: XCTestCase {
    private func section(_ identifier: String = FileProviderBacklogParser.iCloudProviderIdentifier) -> String {
        "================\n\(identifier)\n================\n"
    }

    private func counter(_ count: String, bytes: String) -> String {
        "      + Materialize counters : \(count) items with size \(bytes)\n"
    }

    func testReadsCounterOnlyWithinKnownProviderScope() throws {
        let output =
            section("com.example.OtherProvider") + counter("999", bytes: "999")
            + section() + "\u{001B}[32m" + counter("2", bytes: "4096") + "\u{001B}[0m"
        let snapshot = try FileProviderBacklogParser.parse(output: output)
        XCTAssertEqual(snapshot.pendingItemCount, 2)
        XCTAssertEqual(snapshot.logicalBytes, 4096)
    }

    func testRecognizedEmptyCounterDiffersFromUnavailableOrMalformedOutput() throws {
        let empty = try FileProviderBacklogParser.parse(output: section() + counter("0", bytes: "0"))
        XCTAssertEqual(empty.pendingItemCount, 0)
        XCTAssertEqual(empty.logicalBytes, 0)
        XCTAssertThrowsError(try FileProviderBacklogParser.parse(output: "unavailable"))
        XCTAssertThrowsError(try FileProviderBacklogParser.parse(output: counter("0", bytes: "0")))
        XCTAssertThrowsError(
            try FileProviderBacklogParser.parse(
                output: section("com.example.OtherProvider") + counter("0", bytes: "0")
            ))
        XCTAssertThrowsError(
            try FileProviderBacklogParser.parse(output: section() + counter("1", bytes: "unknown")))
        XCTAssertThrowsError(
            try FileProviderBacklogParser.parse(output: section() + counter("1", bytes: "999999999999999999999999")))
    }

    func testRejectsDuplicateCountersOrProviderSectionsInsteadOfDoubleCounting() {
        XCTAssertThrowsError(
            try FileProviderBacklogParser.parse(
                output: section() + counter("2", bytes: "4096") + counter("2", bytes: "4096")
            ))
        XCTAssertThrowsError(
            try FileProviderBacklogParser.parse(
                output: section() + counter("2", bytes: "4096") + section() + counter("2", bytes: "4096")
            ))
    }

    func testInventoryKeepsDistinctOutstandingJobsInProviderOrderAndPreservesCounterMismatch() throws {
        let waiting =
            "<FP25f34 ⏯  fetch-content(item_a) why:materialization|pinnedChanged sched:background#1796860207.68>\n"
        let running =
            "<FP25f35 ▶️  (started 1796860252 (-1min15s)) fetch-content(item-b) why:itemChangedRemotely|materialization sched:userInitiated.1796860239.74#1796860207.68>\n"
        let withoutStart =
            "<FP123 ▶️  fetch-content(itm001) why:materialization|itemChangedRemotely|pinnedChanged sched:background#1796670578.369862>\n"
        let output =
            section("com.example.OtherProvider") + waiting + running
            + section() + "\u{001B}[32m" + running + "\u{001B}[0m" + waiting + waiting + withoutStart
            + "<FP25f36 ⏯ cancel-fetch-content(item_c) why:materialization sched:background#1796860207.68>\n"
            + "<FP25f37 ✅ fetch-content(item_d) why:materialization sched:background#1796860207.68>\n"
            + "<FP25f38 ⏯ fetch-content(item_e) why:itemChangedRemotely sched:background#1796860207.68>\n"
            + counter("4", bytes: "500")
            + section("com.example.AnotherProvider")
            + "<FP25f39 ⏯ fetch-content(other_id) why:materialization sched:background#1796860207.68>\n"
        let inventory = try FileProviderBacklogParser.inventory(output: output)
        XCTAssertEqual(inventory.backlog.pendingItemCount, 4)
        XCTAssertEqual(inventory.backlog.logicalBytes, 500)
        XCTAssertEqual(inventory.jobs.map(\.id), ["item-b", "item_a", "itm001"])
        XCTAssertEqual(inventory.jobs.map(\.isRunning), [true, false, false])
    }

    func testInventoryRejectsMalformedRowsWithoutChangingAggregateParsing() throws {
        let output = section() + counter("1", bytes: "20")
        for row in [
            "<FP25f34 ⏯ fetch-content(../item) why:materialization sched:background#1>",
            "<FP25f34 ▶️ (started unknown) fetch-content(item_id) why:materialization sched:background#1>",
            "<FP25f34 ⏯ fetch-content(item_id) why:materialization sched:",
        ] {
            let scoped = output + row + "\n"
            XCTAssertThrowsError(try FileProviderBacklogParser.inventory(output: scoped), row)
            XCTAssertEqual(try FileProviderBacklogParser.parse(output: scoped).pendingItemCount, 1)
        }
        XCTAssertThrowsError(
            try FileProviderBacklogParser.inventory(output: section() + counter("-1", bytes: "20")))
        XCTAssertTrue(try FileProviderBacklogParser.inventory(output: output).jobs.isEmpty)
    }

    func testInventoryRejectsConflictingSchedulerStatesForExactID() {
        let output =
            section() + counter("1", bytes: "20")
            + "<FP25f34 ⏯ fetch-content(item_id) why:materialization sched:background#1>\n"
            + "<FP25f35 ▶️ (started 1796860252 (-1s)) fetch-content(item_id) why:materialization sched:background#1>\n"
        XCTAssertThrowsError(try FileProviderBacklogParser.inventory(output: output))
    }
}
