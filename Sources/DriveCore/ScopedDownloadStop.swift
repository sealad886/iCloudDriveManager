import Darwin
import Foundation

@MainActor
public enum ScopedDownloadStop {
    public static let maximumConcurrentChecks = 12

    public enum Outcome: Equatable, Sendable {
        case stopped, unavailable, noPublication, publicationUnavailable, completed, unconfirmed, interrupted
    }

    public struct GroupProgress: Sendable {
        public let total: Int
        public fileprivate(set) var stopped = 0
        public fileprivate(set) var completed = 0
        public fileprivate(set) var unavailable = 0
        public fileprivate(set) var noPublication = 0
        public fileprivate(set) var publicationUnavailable = 0
        public fileprivate(set) var unconfirmed = 0
        public fileprivate(set) var interrupted = 0
        public var remaining: Int { total - stopped - completed - unavailable - unconfirmed - interrupted }
    }

    public nonisolated static func groupCandidates(_ items: [DriveItem], within root: URL) -> [DriveItem] {
        var seen = Set<String>()
        return items.filter {
            !Task.isCancelled && !$0.isDirectory && $0.name != ".DS_Store"
                && ($0.state == .queued || $0.state == .downloading)
                && PathAccess.relativePath(of: $0.url, within: root) != nil && seen.insert($0.id).inserted
        }
    }

    public static func stopGroup(
        _ items: [DriveItem], within root: URL, runningPaths: Set<String> = [],
        stillAllowed: @escaping @MainActor @Sendable () -> Bool,
        onProgress: @MainActor (GroupProgress) -> Void
    ) async -> GroupProgress {
        let largeGroup = items.count > 24
        return await runGroup(
            items, concurrency: maximumConcurrentChecks, stillAllowed: stillAllowed,
            onProgress: onProgress
        ) { item in
            let wait: Duration = .seconds(largeGroup ? (runningPaths.contains(item.url.path) ? 30 : 3) : 120)
            return await stop(
                at: item.url, within: root, expectedFile: item,
                publicationWait: wait,
                stillAllowed: stillAllowed, onDispatched: {}
            )
        }
    }

    static func runGroup(
        _ items: [DriveItem], concurrency: Int,
        stillAllowed: @escaping @MainActor @Sendable () -> Bool,
        onProgress: @MainActor (GroupProgress) -> Void,
        operation: @escaping @MainActor @Sendable (DriveItem) async -> Outcome
    ) async -> GroupProgress {
        await withTaskGroup(of: Outcome.self) { group in
            var report = GroupProgress(total: items.count)
            var nextItem = items.makeIterator()
            @MainActor func addWorker() {
                guard !Task.isCancelled, stillAllowed(), let item = nextItem.next() else { return }
                group.addTask {
                    guard !Task.isCancelled, await stillAllowed() else { return .interrupted }
                    return await operation(item)
                }
            }
            for _ in 0..<concurrency { addWorker() }
            var nextReport = ContinuousClock.now + .seconds(1)
            while let outcome = await group.next() {
                switch outcome {
                case .stopped: report.stopped += 1
                case .completed: report.completed += 1
                case .unavailable: report.unavailable += 1
                case .noPublication:
                    report.unavailable += 1
                    report.noPublication += 1
                case .publicationUnavailable:
                    report.unavailable += 1
                    report.publicationUnavailable += 1
                case .unconfirmed: report.unconfirmed += 1
                case .interrupted: report.interrupted += 1
                }
                if ContinuousClock.now >= nextReport {
                    onProgress(report)
                    nextReport = ContinuousClock.now + .seconds(1)
                }
                addWorker()
            }
            return report
        }
    }

    public static func stop(
        at url: URL, within root: URL,
        stillAllowed: @MainActor () -> Bool,
        onDispatched: @MainActor () -> Void
    ) async -> Outcome {
        let result = await stop(
            at: url, within: root, expectedFile: nil, publicationWait: .seconds(120),
            stillAllowed: stillAllowed, onDispatched: onDispatched
        )
        switch result {
        case .noPublication, .publicationUnavailable: return .unavailable
        default: return result
        }
    }

    private static func stop(
        at url: URL, within root: URL, expectedFile: DriveItem?, publicationWait: Duration,
        stillAllowed: @MainActor () -> Bool,
        onDispatched: @MainActor () -> Void
    ) async -> Outcome {
        guard !Task.isCancelled, stillAllowed() else { return .interrupted }
        let initial = await read(url, within: root)
        guard !Task.isCancelled, stillAllowed() else { return .interrupted }
        guard let initial, initial.hasSafeCloudCopy else {
            return .unavailable
        }
        if let expectedFile {
            guard expectedFile.modifiedAt == initial.fields.modifiedAt,
                expectedFile.byteCount == initial.fields.byteCount
            else { return .unavailable }
            if initial.isMaterialized && initial.downloadIsIdle { return .completed }
        }
        guard initial.activeDownload else { return .unavailable }
        let clock = ContinuousClock()
        let publicationDeadline = clock.now + publicationWait

        // Foundation delivers both publication callbacks on the main thread.
        var publications: [UUID: Progress] = [:]
        var ambiguousPublication = false
        var sawPublication = false
        let subscriber = Progress.addSubscriber(forFileURL: initial.url) { progress in
            let id = UUID()
            MainActor.assumeIsolated {
                sawPublication = true
                ambiguousPublication = ambiguousPublication || !publications.isEmpty
                publications[id] = progress
            }
            return {
                MainActor.assumeIsolated { _ = publications.removeValue(forKey: id) }
            }
        }
        defer { Progress.removeSubscriber(subscriber) }

        while clock.now < publicationDeadline {
            guard !Task.isCancelled, stillAllowed() else { return .interrupted }
            guard !ambiguousPublication else { return .publicationUnavailable }
            let publication = publications.keys.first
            let current = await read(url, within: root)
            guard !Task.isCancelled, stillAllowed() else { return .interrupted }
            guard let current, current.sameFile(as: initial), current.hasSafeCloudCopy else {
                return .unavailable
            }
            if current.isMaterialized { return current.downloadIsIdle ? .completed : .unavailable }
            guard current.activeDownload else { return .unavailable }
            guard !ambiguousPublication else { return .publicationUnavailable }

            if let publication {
                guard let progress = publications[publication], clock.now < publicationDeadline,
                    isEligible(progress, for: current)
                else { return .publicationUnavailable }
                guard !Task.isCancelled, stillAllowed() else { return .interrupted }
                progress.cancel()
                onDispatched()
                return await confirm(url, within: root, initial: initial, stillAllowed: stillAllowed)
            }
            try? await Task.sleep(for: .seconds(1))
        }
        guard !Task.isCancelled, stillAllowed() else { return .interrupted }
        return sawPublication ? .publicationUnavailable : .noPublication
    }

    private static func isEligible(_ progress: Progress, for snapshot: Snapshot) -> Bool {
        if let url = progress.fileURL {
            guard url.isFileURL, url.standardizedFileURL.path == snapshot.url.path else { return false }
        }
        if let kind = progress.fileOperationKind, kind != .downloading { return false }
        if let kind = progress.kind, kind != .file { return false }
        let total = progress.totalUnitCount
        let completed = progress.completedUnitCount
        return progress.isCancellable && !progress.isCancelled && total > 0
            && total == snapshot.fields.byteCount && completed >= 0 && completed < total
    }

    private static func confirm(
        _ url: URL, within root: URL, initial: Snapshot, stillAllowed: @MainActor () -> Bool
    ) async -> Outcome {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(300)
        while clock.now < deadline {
            guard !Task.isCancelled, stillAllowed() else { return .unconfirmed }
            let current = await read(url, within: root)
            guard !Task.isCancelled, stillAllowed(), clock.now < deadline,
                let current, current.sameFile(as: initial), current.hasSafeCloudCopy
            else { return .unconfirmed }
            if current.downloadIsIdle {
                if current.isMaterialized { return .completed }
                if current.fields.downloadingStatus == NSMetadataUbiquitousItemDownloadingStatusNotDownloaded {
                    return .stopped
                }
            }
            try? await Task.sleep(for: .seconds(1))
        }
        return .unconfirmed
    }

    private struct Snapshot: Sendable {
        let url: URL
        let device: dev_t
        let inode: ino_t
        let fields: MetadataFields

        var hasSafeCloudCopy: Bool {
            fields.isUbiquitous == true && fields.isUploaded == true && fields.isUploading == false
                && fields.hasConflicts == false && fields.downloadingError == nil && fields.uploadingError == nil
        }

        var activeDownload: Bool {
            fields.downloadingStatus == NSMetadataUbiquitousItemDownloadingStatusNotDownloaded
                && (fields.isDownloading == true
                    || (fields.isDownloading == false && fields.downloadRequested == true))
        }

        var isMaterialized: Bool {
            fields.downloadingStatus == NSMetadataUbiquitousItemDownloadingStatusCurrent
        }

        var downloadIsIdle: Bool {
            fields.isDownloading == false && fields.downloadRequested == false
        }

        func sameFile(as other: Snapshot) -> Bool {
            url == other.url && device == other.device && inode == other.inode
                && fields.modifiedAt == other.fields.modifiedAt && fields.byteCount == other.fields.byteCount
        }
    }

    private nonisolated static func read(_ url: URL, within root: URL) async -> Snapshot? {
        // File-provider metadata reads can block. Keep them off the main actor.
        let task = Task.detached(priority: .utility) { () -> Snapshot? in
            try? MetadataFields.withoutMaterializingDatalessFiles {
                guard !Task.isCancelled, let relativePath = PathAccess.relativePath(of: url, within: root),
                    let canonical = try? PathAccess.validatedURL(url, within: root),
                    canonical.path
                        == root.resolvingSymlinksInPath().standardizedFileURL
                        .appendingPathComponent(relativePath).path
                else { return nil }

                var before = stat()
                var after = stat()
                guard lstat(canonical.path, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
                    let fields = try? MetadataFields.readResources(at: canonical),
                    fields.modifiedAt != nil, let byteCount = fields.byteCount, byteCount == before.st_size,
                    byteCount > 0,
                    lstat(canonical.path, &after) == 0, after.st_mode & S_IFMT == S_IFREG,
                    before.st_dev == after.st_dev, before.st_ino == after.st_ino,
                    before.st_size == after.st_size, before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
                    before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec
                else { return nil }
                return Snapshot(url: canonical, device: after.st_dev, inode: after.st_ino, fields: fields)
            }
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }
}
