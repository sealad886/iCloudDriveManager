import Foundation

public enum FileProviderBacklogParseError: LocalizedError {
    case unavailable

    public var errorDescription: String? {
        "The iCloud backlog is unavailable because macOS returned unrecognized or ambiguous provider diagnostics."
    }
}

public struct FileProviderDownloadJob: Identifiable, Sendable {
    public let id: String
    public let isRunning: Bool
}

public struct FileProviderDownloadInventory: Sendable {
    public let backlog: SystemBacklogSnapshot
    public let jobs: [FileProviderDownloadJob]
}

/// Extracts one explicitly scoped materialization counter from complete output of
/// `fileproviderctl dump -l`. This diagnostic format is version-sensitive; unknown
/// provider scope, malformed counters, or multiple counter sources fail closed.
public enum FileProviderBacklogParser {
    public static let iCloudProviderIdentifier = "com.apple.CloudDocs.iCloudDriveFileProvider"

    public static func parse(output: String) throws -> SystemBacklogSnapshot {
        try scan(output: output, includeJobs: false).backlog
    }

    public static func inventory(output: String) throws -> FileProviderDownloadInventory {
        try scan(output: output, includeJobs: true)
    }

    private static func scan(output: String, includeJobs: Bool) throws -> FileProviderDownloadInventory {
        let provider = try NSRegularExpression(pattern: #"^[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)+$"#)
        let counter = try NSRegularExpression(
            pattern: #"^\s*\+\s+Materialize counters\s*:\s*(\d+)\s+items\s+with\s+size\s+(\d+)\s*$"#
        )
        let ansi = try NSRegularExpression(pattern: "\\u001B\\[[0-?]*[ -/]*[@-~]")
        let scheduler = includeJobs ? try SchedulerRows() : nil
        var previousWasSeparator = false
        var pendingProvider: String?
        var currentProvider: String?
        var knownProviderSections = 0
        var observation: (count: Int, bytes: Int64)?
        var jobs: [FileProviderDownloadJob] = []
        var runningByID: [String: Bool] = [:]
        var invalid = false
        output.enumerateLines { rawLine, stop in
            let line = ansi.stringByReplacingMatches(
                in: rawLine, range: NSRange(rawLine.startIndex..., in: rawLine), withTemplate: ""
            )
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let isSeparator = trimmed.count >= 8 && trimmed.allSatisfy { $0 == "=" }
            if let candidate = pendingProvider {
                guard isSeparator else {
                    invalid = true
                    stop = true
                    return
                }
                currentProvider = candidate
                if candidate == iCloudProviderIdentifier { knownProviderSections += 1 }
                pendingProvider = nil
            } else if previousWasSeparator,
                provider.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) != nil
            {
                pendingProvider = trimmed
            }
            previousWasSeparator = isSeparator
            if trimmed.hasPrefix("+ Materialize counters") {
                guard let currentProvider else {
                    invalid = true
                    stop = true
                    return
                }
                guard currentProvider == iCloudProviderIdentifier else { return }
                guard observation == nil,
                    let match = counter.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                    let countRange = Range(match.range(at: 1), in: line),
                    let bytesRange = Range(match.range(at: 2), in: line),
                    let count = Int(line[countRange]), let bytes = Int64(line[bytesRange])
                else {
                    invalid = true
                    stop = true
                    return
                }
                observation = (count, bytes)
            } else if let scheduler, currentProvider == iCloudProviderIdentifier {
                do {
                    guard let job = try scheduler.job(in: trimmed) else { return }
                    if let running = runningByID[job.id] {
                        guard running == job.isRunning else { throw FileProviderBacklogParseError.unavailable }
                    } else {
                        runningByID[job.id] = job.isRunning
                        jobs.append(job)
                    }
                } catch {
                    invalid = true
                    stop = true
                }
            }
        }
        guard !invalid, pendingProvider == nil, knownProviderSections == 1, let observation else {
            throw FileProviderBacklogParseError.unavailable
        }
        let backlog = SystemBacklogSnapshot(
            pendingItemCount: observation.count, logicalBytes: observation.bytes,
            scopeDescription: "iCloud Drive provider"
        )
        return FileProviderDownloadInventory(backlog: backlog, jobs: jobs)
    }

    private struct SchedulerRows {
        let operation: NSRegularExpression
        let history: NSRegularExpression
        let job: NSRegularExpression

        init() throws {
            operation = try NSRegularExpression(pattern: #"(?<![A-Za-z0-9_-])fetch-content(?=\s|\(|$)"#)
            history = try NSRegularExpression(
                pattern: #"^<FP[0-9A-Fa-f]+\s+(?:[✅✔✖❌]\uFE0F?|\((?:completed|finished|cancelled|canceled)\b)"#
            )
            job = try NSRegularExpression(
                pattern:
                    #"^<FP[0-9A-Fa-f]+\s+(?:⏯\uFE0F?|▶\uFE0F?(?:\s+(\(started\s+[0-9]+(?:\.[0-9]+)?\s+\([^()]+\)\)))?)\s+fetch-content\(([A-Za-z0-9_-]{3,48})\)\s+why:([A-Za-z]+(?:\|[A-Za-z]+)*)\s+sched:[^\s<>]+>$"#
            )
        }

        func job(in line: String) throws -> FileProviderDownloadJob? {
            guard line.hasPrefix("<FP"), line.contains("fetch-content") else { return nil }
            let range = NSRange(line.startIndex..., in: line)
            let operations = operation.numberOfMatches(in: line, range: range)
            guard operations > 0, history.firstMatch(in: line, range: range) == nil else { return nil }
            guard operations == 1, let match = job.firstMatch(in: line, range: range),
                let id = Range(match.range(at: 2), in: line),
                let reason = Range(match.range(at: 3), in: line)
            else { throw FileProviderBacklogParseError.unavailable }
            guard line[reason].split(separator: "|").contains("materialization") else { return nil }
            return FileProviderDownloadJob(id: String(line[id]), isRunning: match.range(at: 1).location != NSNotFound)
        }
    }
}
