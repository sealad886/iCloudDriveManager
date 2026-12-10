import Darwin
import DriveCore
import Foundation

/// Requires both the reported path and the resolved path to be within one directory.
struct ScopedLocalDirectory {
    private static let dataVolumePrefix = "/System/Volumes/Data"
    private let lookupRoots: [String]
    private let canonicalRoot: String
    private let canonicalAlias: String?

    init?(_ url: URL) {
        guard let path = Self.localPath(url),
            let directory = Self.directoryMetadata(path),
            let canonical = Self.realPath(path),
            Self.isSameDirectory(canonical, as: directory)
        else { return nil }

        let alias = Self.dataVolumeAlias(for: canonical, directory: directory)
        if PathAccess.suffix(of: canonical, afterDirectoryPrefix: Self.dataVolumePrefix + "/") != nil, let alias {
            canonicalRoot = alias
            canonicalAlias = canonical
        } else {
            canonicalRoot = canonical
            canonicalAlias = alias
        }
        lookupRoots = [path, canonical, alias, Self.dataVolumeAlias(for: path, directory: directory)]
            .compactMap { $0 }
    }

    static func localPath(_ url: URL) -> String? {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else { return nil }
        let path = url.path
        guard path.utf8.first == 0x2F, !path.utf8.contains(0),
            !path.unicodeScalars.split(separator: "/").contains(where: {
                $0.elementsEqual(".".unicodeScalars) || $0.elementsEqual("..".unicodeScalars)
            })
        else { return nil }
        return path
    }

    func canonicalPath(for path: String, includingRoot: Bool = false) -> String? {
        guard lookupRoots.contains(where: { Self.contains(path, in: $0, includingRoot: includingRoot) }),
            let resolved = Self.realPath(path)
        else { return nil }

        if Self.contains(resolved, in: canonicalRoot, includingRoot: includingRoot) {
            return resolved
        }
        guard let canonicalAlias else { return nil }
        if includingRoot && resolved == canonicalAlias { return canonicalRoot }
        guard let suffix = PathAccess.suffix(of: resolved, afterDirectoryPrefix: canonicalAlias + "/") else {
            return nil
        }
        return canonicalRoot + "/" + suffix
    }

    private static func contains(_ path: String, in root: String, includingRoot: Bool) -> Bool {
        (includingRoot && path == root) || PathAccess.suffix(of: path, afterDirectoryPrefix: root + "/") != nil
    }

    private static func dataVolumeAlias(for path: String, directory: stat) -> String? {
        // realpath can preserve the Data-volume spelling of a firmlinked directory.
        let alias =
            PathAccess.suffix(of: path, afterDirectoryPrefix: dataVolumePrefix + "/").map { "/" + $0 }
            ?? dataVolumePrefix + path
        return isSameDirectory(alias, as: directory) ? alias : nil
    }

    private static func isSameDirectory(_ path: String, as directory: stat) -> Bool {
        guard let other = directoryMetadata(path) else { return false }
        return directory.st_dev == other.st_dev && directory.st_ino == other.st_ino
    }

    private static func directoryMetadata(_ path: String) -> stat? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return info
    }

    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(validatingUTF8: resolved)
    }
}
