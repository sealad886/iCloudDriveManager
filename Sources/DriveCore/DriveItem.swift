import Darwin
import Foundation

public struct FileIdentity: Hashable, Codable, Sendable {
    public let device: dev_t
    public let inode: ino_t

    init(_ metadata: stat) {
        device = metadata.st_dev
        inode = metadata.st_ino
    }

    /// Reads a regular file's identity from filesystem metadata. Leaf symlinks are rejected.
    public static func read(at url: URL) -> FileIdentity? {
        try? MetadataFields.withoutMaterializingDatalessFiles {
            regularFileMetadata(at: url).map(FileIdentity.init)
        }
    }

    // Call under the thread policy that prevents materialization.
    static func regularFileMetadata(at url: URL) -> stat? {
        guard url.isFileURL else { return nil }
        var metadata = stat()
        guard lstat(url.path, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG else { return nil }
        return metadata
    }

    func matches(_ metadata: stat, comparedWith earlier: stat) -> Bool {
        self == FileIdentity(metadata) && metadata.st_size == earlier.st_size
            && metadata.st_mtimespec.tv_sec == earlier.st_mtimespec.tv_sec
            && metadata.st_mtimespec.tv_nsec == earlier.st_mtimespec.tv_nsec
    }
}

public enum SyncState: String, CaseIterable, Codable, Sendable {
    case current, cloudOnly, downloaded, downloading, uploading, queued, pendingUpload
    case conflict, error, unknown

    public var title: String {
        switch self {
        case .current: return "Up to date"
        case .cloudOnly: return "In iCloud"
        case .downloaded: return "Local copy outdated"
        case .downloading: return "Downloading"
        case .uploading: return "Uploading"
        case .queued: return "Download requested"
        case .pendingUpload: return "Waiting to upload"
        case .conflict: return "Conflict"
        case .error: return "Metadata warning"
        case .unknown: return "Unknown"
        }
    }

    public var isActive: Bool {
        [.downloading, .uploading, .queued, .pendingUpload].contains(self)
    }

    public var needsAttention: Bool { self == .conflict || self == .error }
}

public struct DriveItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let url: URL
    public let name: String
    public let relativePath: String
    public let byteCount: Int64?
    public let modifiedAt: Date?
    public let state: SyncState
    /// Fraction in 0...1. Nil means the provider has not reported progress.
    public let progress: Double?
    public let issue: String?
    public let isDirectory: Bool
    public let fileIdentity: FileIdentity?

    public init(
        url: URL, name: String, relativePath: String, byteCount: Int64? = nil,
        modifiedAt: Date? = nil, state: SyncState, progress: Double? = nil,
        issue: String? = nil, isDirectory: Bool = false, fileIdentity: FileIdentity? = nil
    ) {
        self.url = url.standardizedFileURL
        self.id = self.url.absoluteString
        self.name = name
        self.relativePath = relativePath
        self.byteCount = byteCount.flatMap { $0 >= 0 ? $0 : nil }
        self.modifiedAt = modifiedAt
        self.state = state
        self.progress = progress.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
        self.issue = issue
        self.isDirectory = isDirectory
        self.fileIdentity = fileIdentity
    }
}

public struct MetadataSnapshot: Sendable {
    public let items: [DriveItem]
    public let root: URL
    public let observedAt: Date
    public let isGathering: Bool
    public let isDiscoveryComplete: Bool
    public let warning: String?

    public init(
        items: [DriveItem], root: URL, observedAt: Date = Date(),
        isGathering: Bool = false, isDiscoveryComplete: Bool = false, warning: String? = nil
    ) {
        self.items = items
        self.root = root
        self.observedAt = observedAt
        self.isGathering = isGathering
        self.isDiscoveryComplete = isDiscoveryComplete
        self.warning = warning
    }
}
