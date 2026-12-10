import Darwin
import Foundation

struct MetadataCandidate: Sendable {
    let id: String
    let url: URL
    let name: String
    let relativePath: String
    let fields: MetadataFields
    let fileIdentity: FileIdentity?
    let resourceReadSucceeded: Bool

    init(
        url: URL, name: String, relativePath: String, fields: MetadataFields, fileIdentity: FileIdentity? = nil,
        resourceReadSucceeded: Bool = true
    ) {
        self.url = url.standardizedFileURL
        self.id = self.url.absoluteString
        self.name = name
        self.relativePath = relativePath
        self.fields = fields
        self.fileIdentity = fileIdentity
        self.resourceReadSucceeded = resourceReadSucceeded
    }
}

struct MetadataDiscoveryBatch: Sendable {
    let candidates: [MetadataCandidate]
    var excludedIDs: Set<String> = []
    let inspected: Int
    let unreadable: Int
}

struct MetadataDiscoveryResult: Sendable {
    let seenIDs: Set<String>
    var excludedIDs: Set<String> = []
    let inspected: Int
    let unreadable: Int
    let completed: Bool
}

/// Reads directory entries and resource metadata only. It never opens document contents.
enum MetadataDiscovery {
    static func scan(
        root: URL,
        parallelism: Int = 4,
        readFields: @escaping @Sendable (URL, UInt64) throws -> MetadataFields = {
            try MetadataFields.readResources(at: $0, expectedInode: $1)
        },
        progress: @Sendable (MetadataDiscoveryBatch) async -> Void
    ) async throws -> MetadataDiscoveryResult {
        var traversalErrors = 0
        let checkedRoot = try MetadataFields.withoutMaterializingDatalessFiles {
            var rootMetadata = stat()
            guard root.isFileURL, stat(root.path, &rootMetadata) == 0,
                rootMetadata.st_mode & S_IFMT == S_IFDIR, let scope = PathAccess.ExistingFolder(root)
            else { return nil as (PathAccess.ExistingFolder, FileIdentity)? }
            return (scope, FileIdentity(rootMetadata))
        }
        guard let (scope, rootIdentity) = checkedRoot else {
            return MetadataDiscoveryResult(seenIDs: [], inspected: 0, unreadable: 1, completed: false)
        }
        let enumerator = try MetadataFields.withoutMaterializingDatalessFiles {
            FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: [], options: [.skipsPackageDescendants],
                errorHandler: { _, _ in
                    traversalErrors += 1
                    return !Task.isCancelled
                }
            )
        }
        guard let enumerator else {
            return MetadataDiscoveryResult(seenIDs: [], inspected: 0, unreadable: 1, completed: false)
        }

        func nextBatch(limit: Int) throws -> [URL] {
            try MetadataFields.withoutMaterializingDatalessFiles {
                var urls: [URL] = []
                urls.reserveCapacity(limit)
                while urls.count < limit {
                    try Task.checkCancellation()
                    guard let url = enumerator.nextObject() as? URL else { break }
                    urls.append(url)
                }
                return urls
            }
        }

        return try await withThrowingTaskGroup(of: MetadataDiscoveryBatch.self) { group in
            func addBatch(_ urls: [URL], to group: inout ThrowingTaskGroup<MetadataDiscoveryBatch, any Error>) {
                group.addTask {
                    try readBatch(urls, in: scope, root: root, rootIdentity: rootIdentity, readFields: readFields)
                }
            }
            for worker in 0..<max(1, parallelism) {
                let urls = try nextBatch(limit: worker == 0 ? 64 : 256)
                guard !urls.isEmpty else { break }
                addBatch(urls, to: &group)
            }
            let clock = ContinuousClock()
            var nextPublication = clock.now
            var pending: [MetadataCandidate] = []
            var seenIDs = Set<String>()
            var excludedIDs = Set<String>()
            var inspected = 0
            var readErrors = 0
            while let batch = try await group.next() {
                try Task.checkCancellation()
                inspected += batch.inspected
                readErrors += batch.unreadable
                seenIDs.formUnion(batch.candidates.lazy.map(\.id))
                excludedIDs.formUnion(batch.excludedIDs)
                pending.append(contentsOf: batch.candidates)
                if clock.now >= nextPublication {
                    await progress(
                        MetadataDiscoveryBatch(
                            candidates: pending, inspected: inspected, unreadable: traversalErrors + readErrors))
                    pending.removeAll(keepingCapacity: true)
                    nextPublication = clock.now + .seconds(1)
                }
                let urls = try nextBatch(limit: 256)
                if !urls.isEmpty { addBatch(urls, to: &group) }
            }
            let unreadable = traversalErrors + readErrors
            try Task.checkCancellation()
            if !pending.isEmpty {
                await progress(
                    MetadataDiscoveryBatch(candidates: pending, inspected: inspected, unreadable: unreadable))
            }
            return MetadataDiscoveryResult(
                seenIDs: seenIDs, excludedIDs: excludedIDs, inspected: inspected, unreadable: unreadable,
                completed: true)
        }
    }

    private static func readBatch(
        _ urls: [URL], in scope: PathAccess.ExistingFolder, root: URL, rootIdentity: FileIdentity,
        readFields: (URL, UInt64) throws -> MetadataFields
    ) throws -> MetadataDiscoveryBatch {
        func rootIsUnchanged() -> Bool {
            var metadata = stat()
            return stat(root.path, &metadata) == 0 && FileIdentity(metadata) == rootIdentity
        }
        return try MetadataFields.withoutMaterializingDatalessFiles {
            var candidates: [MetadataCandidate] = []
            var excludedIDs = Set<String>()
            var unreadable = 0
            candidates.reserveCapacity(urls.count)
            for url in urls {
                try Task.checkCancellation()
                let name = url.lastPathComponent
                guard name != ".DS_Store" else { continue }
                let entry: (canonicalURL: URL, relativePath: String)
                do {
                    guard let checked = try scope.entry(url) else { continue }
                    entry = checked
                } catch let error as POSIXError where error.code == .ENOENT || error.code == .ENOTDIR {
                    continue
                } catch let error as POSIXError where error.code == .ELOOP {
                    var leaf = stat()
                    if lstat(url.path, &leaf) != 0 || leaf.st_mode & S_IFMT != S_IFLNK {
                        unreadable += 1
                    }
                    continue
                } catch {
                    unreadable += 1
                    continue
                }
                var before = stat()
                guard lstat(entry.canonicalURL.path, &before) == 0, before.st_mode & S_IFMT != S_IFLNK,
                    (try? scope.entry(url)?.canonicalURL) == entry.canonicalURL, rootIsUnchanged()
                else {
                    unreadable += 1
                    continue
                }
                let result = Result { try readFields(entry.canonicalURL, UInt64(before.st_ino)) }
                var after = stat()
                // Foundation reads these keys by pathname. Discard the result
                // if the selected root, resolved path, or leaf changed during the read.
                guard rootIsUnchanged(), (try? scope.entry(url)?.canonicalURL) == entry.canonicalURL,
                    lstat(entry.canonicalURL.path, &after) == 0,
                    FileIdentity(before) == FileIdentity(after), before.st_mode & S_IFMT == after.st_mode & S_IFMT
                else {
                    unreadable += 1
                    continue
                }
                let resourceFields = try? result.get()
                guard resourceFields?.isUbiquitous != false else {
                    excludedIDs.insert(url.standardizedFileURL.absoluteString)
                    continue
                }
                if resourceFields == nil { unreadable += 1 }
                var fields = resourceFields ?? MetadataFields()
                fields.isDirectory = fields.isDirectory ?? (after.st_mode & S_IFMT == S_IFDIR)
                // Keep the observed identity across a failed resource read so
                // replacement still invalidates the previous file's query fields.
                let fileIdentity =
                    fields.isDirectory == false && after.st_mode & S_IFMT == S_IFREG
                        && FileIdentity(before).matches(after, comparedWith: before) ? FileIdentity(after) : nil
                candidates.append(
                    MetadataCandidate(
                        url: url, name: name, relativePath: entry.relativePath, fields: fields,
                        fileIdentity: fileIdentity, resourceReadSucceeded: resourceFields != nil))
            }
            return MetadataDiscoveryBatch(
                candidates: candidates, excludedIDs: excludedIDs, inspected: urls.count, unreadable: unreadable)
        }
    }
}

@MainActor
public final class MetadataMonitor {
    public var onSnapshot: ((MetadataSnapshot) -> Void)?
    public var onLongDiscovery: (() -> Void)?
    private var query: NSMetadataQuery?
    private var queryIngestionTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var selectedRoot: URL?
    private var generation = UUID()
    private var discoveryGeneration = UUID()
    private var monitoringTask: Task<Void, Never>?
    private var longDiscoveryNoticeTask: Task<Void, Never>?
    private var providerRecords: [String: MetadataCandidate] = [:]
    private var cloudFields: [String: MetadataFields] = [:]
    private var items: [String: DriveItem] = [:]
    private var publishedItems: [DriveItem] = []
    private var itemsNeedPublishing = false
    public private(set) var itemsRevision: UInt64 = 0
    public private(set) var stateCounts: [SyncState: Int] = [:]
    private var inspected = 0
    private var unreadable = 0
    private var isDiscovering = false
    private var isDiscoveryComplete = false
    private var discoveryCancelled = false
    private var queryAvailable = false

    public init() {}

    public func item(withID id: String) -> DriveItem? { items[id] }

    public func start(root: URL) throws {
        guard root.isFileURL else { throw DriveAccessError.invalidRoot }
        stop()
        let root = root.standardizedFileURL
        selectedRoot = root
        startCloudQuery(root: root)
        startDiscovery(root: root)
    }

    private func startDiscovery(root: URL) {
        let previousTask = monitoringTask
        previousTask?.cancel()
        longDiscoveryNoticeTask?.cancel()
        self.discoveryGeneration = UUID()
        let generation = self.generation
        let discoveryGeneration = self.discoveryGeneration
        isDiscovering = true
        isDiscoveryComplete = false
        discoveryCancelled = false
        publish(root: root)
        longDiscoveryNoticeTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { return }
            guard let self, !Task.isCancelled, self.generation == generation,
                self.discoveryGeneration == discoveryGeneration, self.selectedRoot == root, self.isDiscovering
            else { return }
            // Notification only: the same discovery pass keeps running until
            // completion or an explicit user cancellation.
            self.onLongDiscovery?()
        }
        monitoringTask = Task { [weak self] in
            await previousTask?.value
            let clock = ContinuousClock()
            while !Task.isCancelled {
                guard let self, self.generation == generation,
                    self.discoveryGeneration == discoveryGeneration
                else { return }
                let startedAt = clock.now
                self.isDiscovering = true
                self.isDiscoveryComplete = false
                self.publish(root: root)
                let worker = Task.detached(priority: .utility) {
                    try await MetadataDiscovery.scan(root: root) { batch in
                        await MainActor.run {
                            guard self.generation == generation,
                                self.discoveryGeneration == discoveryGeneration
                            else { return }
                            self.apply(batch)
                            self.publish(root: root)
                        }
                    }
                }
                do {
                    let result = try await withTaskCancellationHandler {
                        try await worker.value
                    } onCancel: {
                        worker.cancel()
                    }
                    guard !Task.isCancelled, self.generation == generation,
                        self.discoveryGeneration == discoveryGeneration
                    else { return }
                    self.longDiscoveryNoticeTask?.cancel()
                    self.longDiscoveryNoticeTask = nil
                    self.inspected = result.inspected
                    self.unreadable = result.unreadable
                    self.isDiscoveryComplete = result.completed && result.unreadable == 0
                    var removedIDs = result.excludedIDs
                    // An unreadable branch cannot establish that earlier rows vanished.
                    if self.isDiscoveryComplete {
                        removedIDs.formUnion(self.providerRecords.keys.lazy.filter { !result.seenIDs.contains($0) })
                    }
                    for id in removedIDs {
                        self.cloudFields[id] = nil
                        self.providerRecords[id] = nil
                        self.setItem(nil, for: id)
                    }
                    self.isDiscovering = false
                    self.publish(root: root)
                } catch is CancellationError {
                    return
                } catch {
                    guard self.generation == generation, self.discoveryGeneration == discoveryGeneration else {
                        return
                    }
                    self.longDiscoveryNoticeTask?.cancel()
                    self.longDiscoveryNoticeTask = nil
                    self.isDiscovering = false
                    self.unreadable += 1
                    self.publish(root: root)
                }
                // Leave a proportionately longer gap on large or slow folders.
                let rest = max(.seconds(60), startedAt.duration(to: clock.now) * 2)
                do { try await Task.sleep(for: rest) } catch { return }
            }
        }
    }

    public func refresh() {
        guard let root = selectedRoot else { return }
        startDiscovery(root: root)
    }

    /// Stops this app's metadata discovery, preserving its partial observations
    /// and optional metadata query. It does not affect iCloud synchronization.
    public func cancelDiscovery() {
        guard let root = selectedRoot, monitoringTask != nil, !discoveryCancelled else { return }
        discoveryGeneration = UUID()
        monitoringTask?.cancel()
        longDiscoveryNoticeTask?.cancel()
        longDiscoveryNoticeTask = nil
        isDiscovering = false
        isDiscoveryComplete = false
        discoveryCancelled = true
        publish(root: root)
    }

    public func stop() {
        generation = UUID()
        discoveryGeneration = UUID()
        monitoringTask?.cancel()
        monitoringTask = nil
        longDiscoveryNoticeTask?.cancel()
        longDiscoveryNoticeTask = nil
        queryIngestionTask?.cancel()
        queryIngestionTask = nil
        query?.stop()
        query = nil
        queryAvailable = false
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        selectedRoot = nil
        providerRecords.removeAll()
        cloudFields.removeAll()
        items.removeAll()
        publishedItems.removeAll()
        stateCounts.removeAll()
        itemsNeedPublishing = true
        inspected = 0
        unreadable = 0
        isDiscoveryComplete = false
    }

    private func startCloudQuery(root: URL) {
        let query = NSMetadataQuery()
        // iCloud metadata searches are distinct from filesystem Spotlight
        // searches. Folder discovery must never depend on either query's results.
        query.searchScopes = [NSMetadataQueryAccessibleUbiquitousExternalDocumentsScope]
        let pathPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        query.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "%K LIKE '*'", NSMetadataItemFSNameKey),
            NSPredicate(format: "%K BEGINSWITH %@", NSMetadataItemPathKey, pathPrefix),
        ])
        query.notificationBatchingInterval = 1
        query.operationQueue = .main
        self.query = query
        let generation = self.generation
        for name in [NSNotification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            observers.append(
                NotificationCenter.default.addObserver(forName: name, object: query, queue: .main) {
                    [weak self] notification in
                    MainActor.assumeIsolated {
                        guard let self, self.generation == generation else { return }
                        let preceding = self.queryIngestionTask
                        self.queryIngestionTask = Task(priority: .utility) { [weak self] in
                            await preceding?.value
                            guard let self, self.generation == generation, let query = self.query else { return }
                            await self.ingest(query: query, notification: notification, root: root)
                        }
                    }
                })
        }
        queryAvailable = query.start()
    }

    private func apply(_ batch: MetadataDiscoveryBatch) {
        inspected = batch.inspected
        unreadable = batch.unreadable
        for record in batch.candidates {
            let previous = providerRecords[record.id]
            if let previousIdentity = previous?.fileIdentity, previousIdentity != record.fileIdentity {
                cloudFields[record.id] = nil
            }
            guard
                previous?.fields != record.fields || previous?.fileIdentity != record.fileIdentity
                    || previous?.resourceReadSucceeded != record.resourceReadSucceeded
            else { continue }
            providerRecords[record.id] = record
            updateItem(record)
        }
    }

    private func updateItem(_ record: MetadataCandidate) {
        // Fresh resource values are authoritative. The iCloud query supplements
        // fields the provider omits, including optional percentages.
        let queryFields = record.resourceReadSucceeded ? cloudFields[record.id] : nil
        let fields = queryFields.map { record.fields.fallingBack(to: $0) } ?? record.fields
        let facts = fields.syncFacts
        let item = DriveItem(
            url: record.url, name: record.name, relativePath: record.relativePath,
            byteCount: fields.byteCount, modifiedAt: fields.modifiedAt,
            state: facts.state, progress: facts.progress, issue: facts.issue,
            isDirectory: fields.isDirectory ?? false,
            fileIdentity: record.resourceReadSucceeded ? record.fileIdentity : nil
        )
        setItem(item, for: record.id)
    }

    private func setItem(_ item: DriveItem?, for id: String) {
        let previous = items[id]
        guard previous != item else { return }
        if previous?.state != item?.state {
            if let previous {
                let count = stateCounts[previous.state, default: 0] - 1
                stateCounts[previous.state] = count > 0 ? count : nil
            }
            if let item { stateCounts[item.state, default: 0] += 1 }
        }
        items[id] = item
        itemsNeedPublishing = true
    }

    private func publish(root: URL) {
        if itemsNeedPublishing {
            publishedItems = Array(items.values)
            itemsRevision &+= 1
            itemsNeedPublishing = false
        }
        let unknown = stateCounts[.unknown, default: 0]
        var coverage =
            "Read \(inspected.formatted()) entries directly; showing \(items.count.formatted()) iCloud or unclassified items."
        if isDiscovering { coverage += " Discovering this folder…" }
        if discoveryCancelled {
            coverage +=
                " Discovery canceled; these results are partial. Refresh or choose another folder to scan again."
        }
        if unknown > 0 {
            coverage +=
                " Sync activity metadata is unavailable for \(unknown.formatted()) items; zero reported activity does not mean no transfers."
        }
        if unreadable > 0 { coverage += " \(unreadable.formatted()) metadata locations could not be read." }
        if !queryAvailable { coverage += " The optional iCloud metadata query is unavailable." }
        coverage += " This is not Apple's complete system transfer queue."
        onSnapshot?(
            MetadataSnapshot(
                items: publishedItems, root: root, isGathering: isDiscovering,
                isDiscoveryComplete: isDiscoveryComplete && unknown == 0, warning: coverage
            ))
    }

    private func ingest(query: NSMetadataQuery, notification: Notification, root: URL) async {
        if notification.name == .NSMetadataQueryDidFinishGathering {
            query.disableUpdates()
            defer { if self.query === query { query.enableUpdates() } }
            cloudFields.removeAll()
            await ingestQuerySlice(count: query.resultCount, query: query) { index in
                if let metadata = query.result(at: index) as? NSMetadataItem { ingest(metadata, root: root) }
            }
        } else {
            for key in [NSMetadataQueryUpdateAddedItemsKey, NSMetadataQueryUpdateChangedItemsKey] {
                let changed = notification.userInfo?[key] as? [NSMetadataItem] ?? []
                await ingestQuerySlice(count: changed.count, query: query) { index in
                    ingest(changed[index], root: root)
                }
            }
            let removed = notification.userInfo?[NSMetadataQueryUpdateRemovedItemsKey] as? [NSMetadataItem] ?? []
            await ingestQuerySlice(count: removed.count, query: query) { index in
                guard let candidate = makeCandidate(removed[index], root: root) else { return }
                cloudFields[candidate.id] = nil
                if let record = providerRecords[candidate.id] { updateItem(record) }
            }
        }
        if self.query === query, !Task.isCancelled { publish(root: root) }
    }

    private func ingestQuerySlice(count: Int, query: NSMetadataQuery, ingest: (Int) -> Void) async {
        let batchSize = 128
        for start in stride(from: 0, to: count, by: batchSize) {
            guard self.query === query, !Task.isCancelled else { return }
            let end = min(start + batchSize, count)
            autoreleasepool {
                for index in start..<end { ingest(index) }
            }
            // Suspend between slices so the main run loop can service input.
            if end < count {
                do { try await Task.sleep(for: .milliseconds(1)) } catch { return }
            }
        }
    }

    private func ingest(_ metadata: NSMetadataItem, root: URL) {
        guard let candidate = makeCandidate(metadata, root: root) else { return }
        guard cloudFields[candidate.id] != candidate.fields else { return }
        cloudFields[candidate.id] = candidate.fields
        if let record = providerRecords[candidate.id] { updateItem(record) }
    }

    private func makeCandidate(_ item: NSMetadataItem, root: URL) -> MetadataCandidate? {
        let url: URL?
        if let itemURL = item.value(forAttribute: NSMetadataItemURLKey) as? URL {
            url = itemURL.standardizedFileURL
        } else if let path = item.value(forAttribute: NSMetadataItemPathKey) as? String {
            url = URL(fileURLWithPath: path).standardizedFileURL
        } else {
            url = nil
        }
        guard let url, let relativePath = PathAccess.relativePath(of: url, within: root) else { return nil }
        func boolean(_ key: String) -> Bool? { (item.value(forAttribute: key) as? NSNumber)?.boolValue }
        func number(_ key: String) -> Double? { (item.value(forAttribute: key) as? NSNumber)?.doubleValue }
        func issue(_ key: String) -> String? { (item.value(forAttribute: key) as? NSError)?.localizedDescription }
        let types = item.value(forAttribute: NSMetadataItemContentTypeTreeKey) as? [String]
        let fields = MetadataFields(
            isUbiquitous: boolean(NSMetadataItemIsUbiquitousKey),
            isDirectory: types.map { $0.contains("public.folder") || $0.contains("public.directory") },
            byteCount: (item.value(forAttribute: NSMetadataItemFSSizeKey) as? NSNumber)?.int64Value,
            modifiedAt: item.value(forAttribute: NSMetadataItemFSContentChangeDateKey) as? Date,
            downloadingStatus: item.value(forAttribute: NSMetadataUbiquitousItemDownloadingStatusKey) as? String,
            isUploaded: boolean(NSMetadataUbiquitousItemIsUploadedKey),
            isUploading: boolean(NSMetadataUbiquitousItemIsUploadingKey),
            isDownloading: boolean(NSMetadataUbiquitousItemIsDownloadingKey),
            downloadRequested: boolean(NSMetadataUbiquitousItemDownloadRequestedKey),
            hasConflicts: boolean(NSMetadataUbiquitousItemHasUnresolvedConflictsKey),
            downloadingError: issue(NSMetadataUbiquitousItemDownloadingErrorKey),
            uploadingError: issue(NSMetadataUbiquitousItemUploadingErrorKey),
            percentDownloaded: number(NSMetadataUbiquitousItemPercentDownloadedKey),
            percentUploaded: number(NSMetadataUbiquitousItemPercentUploadedKey)
        )
        return MetadataCandidate(
            url: url, name: item.value(forAttribute: NSMetadataItemFSNameKey) as? String ?? url.lastPathComponent,
            relativePath: relativePath, fields: fields
        )
    }
}
