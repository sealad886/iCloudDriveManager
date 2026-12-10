import DriveCore
import Foundation

struct FileListQuery: Equatable, Sendable {
    let root: URL?
    let section: DriveSection
    let search: String
    let ascending: Bool

    enum DownloadCategory: String, CaseIterable, Sendable {
        case all = "All in this view"
        case queued = "Queued"
        case active = "Active"

        nonisolated func select(_ files: [DriveItem], membership: SystemDownloadMembership?) -> [DriveItem] {
            guard let membership else { return self == .all ? files : [] }
            var running: [DriveItem] = []
            var waiting: [DriveItem] = []
            for file in files {
                if Task.isCancelled { return [] }
                if let identity = file.fileIdentity, membership.running.contains(identity) {
                    if self != .queued { running.append(file) }
                } else if self == .all {
                    waiting.append(file)
                } else if self == .queued, let identity = file.fileIdentity, membership.queued.contains(identity) {
                    waiting.append(file)
                }
            }
            running.append(contentsOf: waiting)
            return running
        }
    }

    struct Result: Sendable {
        let revision = UUID()
        let rowOrderRevision: UUID
        let items: [DriveItem]
        let downloadCandidates: [DriveItem]
        fileprivate let indexByID: [String: Int]

        fileprivate init(
            items: [DriveItem], indexByID: [String: Int], rowOrderRevision: UUID = UUID(),
            downloadCandidates: [DriveItem] = []
        ) {
            self.items = items
            self.indexByID = indexByID
            self.rowOrderRevision = rowOrderRevision
            self.downloadCandidates = downloadCandidates
        }

        init() {
            self.init(items: [], indexByID: [:])
        }

        func index(of id: String) -> Int? { indexByID[id] }

        func files(for ids: Set<String>) -> [DriveItem] {
            ids.compactMap { indexByID[$0] }.sorted().map { items[$0] }
        }

    }

    nonisolated func execute(items: [DriveItem], previous: Result = Result()) throws -> Result {
        var matches: [DriveItem] = []
        var priorRanks: [Int] = []
        var retained = Array(repeating: -1, count: previous.items.count)
        var additions: [Int] = []
        for (index, item) in items.enumerated() {
            if index & 255 == 0 { try Task.checkCancellation() }
            guard section.includes(item) else { continue }
            guard
                search.isEmpty || item.name.localizedStandardContains(search)
                    || item.relativePath.localizedStandardContains(search)
            else { continue }

            if let rank = previous.indexByID[item.id],
                item.name == previous.items[rank].name, item.relativePath == previous.items[rank].relativePath
            {
                retained[rank] = matches.count
                priorRanks.append(rank)
            } else {
                additions.append(matches.count)
                priorRanks.append(-1)
            }
            matches.append(item)
        }

        // Feed Swift's adaptive sort the surviving rows as an already ordered run.
        var order = retained.filter { $0 >= 0 }
        if !additions.isEmpty {
            order.append(contentsOf: additions)
            let names = matches.map { $0.name as NSString }
            var comparisons = 0
            try order.sort { lhs, rhs in
                comparisons &+= 1
                if comparisons & 1023 == 0 { try Task.checkCancellation() }
                if priorRanks[lhs] >= 0, priorRanks[rhs] >= 0 {
                    return priorRanks[lhs] < priorRanks[rhs]
                }
                let comparison = names[lhs].localizedStandardCompare(matches[rhs].name)
                if comparison == .orderedSame {
                    return ascending
                        ? matches[lhs].relativePath < matches[rhs].relativePath
                        : matches[lhs].relativePath > matches[rhs].relativePath
                }
                return ascending ? comparison == .orderedAscending : comparison == .orderedDescending
            }
        }

        var ordered: [DriveItem] = []
        var downloadCandidates: [DriveItem] = []
        ordered.reserveCapacity(order.count)
        var indexByID: [String: Int] = [:]
        let sameRows = additions.isEmpty && order.count == previous.items.count
        if !sameRows { indexByID.reserveCapacity(order.count) }
        for (index, position) in order.enumerated() {
            if index & 255 == 0 { try Task.checkCancellation() }
            let item = matches[position]
            if !sameRows { indexByID[item.id] = index }
            ordered.append(item)
            if !item.isDirectory && (item.state == .queued || item.state == .downloading) {
                downloadCandidates.append(item)
            }
        }
        try Task.checkCancellation()
        return Result(
            items: ordered,
            indexByID: sameRows ? previous.indexByID : indexByID,
            rowOrderRevision: sameRows ? previous.rowOrderRevision : UUID(),
            downloadCandidates: downloadCandidates
        )
    }
}
