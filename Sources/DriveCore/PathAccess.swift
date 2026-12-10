import Darwin
import Foundation

public enum DriveAccessError: LocalizedError {
    case invalidRoot, outsideRoot, queryUnavailable

    public var errorDescription: String? {
        switch self {
        case .invalidRoot: return "Choose a local iCloud Drive folder."
        case .outsideRoot: return "This item is outside the selected folder, or resolves outside it."
        case .queryUnavailable:
            return "The metadata query could not start. Select the folder again or check Spotlight settings."
        }
    }
}

public enum PathAccess {
    /// Returns the suffix after a prefix ending in a path separator. A leading
    /// combining mark can share a Swift Character with the preceding slash.
    public static func suffix(of path: String, afterDirectoryPrefix prefix: String) -> String? {
        guard prefix.utf8.last == 0x2F, path.utf8.starts(with: prefix.utf8) else { return nil }
        return String(decoding: path.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
    }

    /// A directory walk sees existing entries. Resolve its root once and reject
    /// redirects inside it before reading metadata in another worker.
    struct ExistingFolder: Sendable {
        private let prefix: String
        private let canonicalPrefix: String

        init?(_ root: URL) {
            let path = root.path
            guard root.isFileURL, let canonical = try? Self.canonicalPath(path) else { return nil }
            prefix = path == "/" ? path : path + "/"
            canonicalPrefix = canonical == "/" ? canonical : canonical + "/"
        }

        func entry(_ url: URL) throws -> (canonicalURL: URL, relativePath: String)? {
            let path = url.path
            guard url.isFileURL,
                let relativePath = PathAccess.suffix(of: path, afterDirectoryPrefix: prefix)
                    ?? PathAccess.suffix(of: path, afterDirectoryPrefix: canonicalPrefix),
                !relativePath.isEmpty
            else { return nil }
            let canonical = try Self.canonicalPath(path)
            guard canonical == canonicalPrefix + relativePath else { return nil }
            return (URL(fileURLWithPath: canonical, isDirectory: url.hasDirectoryPath), relativePath)
        }

        private static func canonicalPath(_ path: String) throws -> String {
            guard let resolved = realpath(path, nil) else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            defer { free(resolved) }
            guard let canonical = String(validatingUTF8: resolved) else { throw POSIXError(.EILSEQ) }
            return canonical
        }
    }

    static func relativePath(of url: URL, within root: URL) -> String? {
        guard url.isFileURL, root.isFileURL else { return nil }
        let rootComponents = root.standardizedFileURL.pathComponents
        let components = url.standardizedFileURL.pathComponents
        guard components.count > rootComponents.count,
            Array(components.prefix(rootComponents.count)) == rootComponents
        else { return nil }
        return components.dropFirst(rootComponents.count).joined(separator: "/")
    }

    /// Component boundaries prevent sibling-prefix escapes. Resolving both sides
    /// prevents a selected subtree's symbolic links from authorizing other files.
    static func validatedURL(_ url: URL, within root: URL) throws -> URL {
        guard root.isFileURL else { throw DriveAccessError.invalidRoot }
        guard relativePath(of: url, within: root) != nil else { throw DriveAccessError.outsideRoot }
        let canonicalRoot = try canonicalizingExistingAncestor(root)
        let canonicalURL = try canonicalizingExistingAncestor(url)
        guard relativePath(of: canonicalURL, within: canonicalRoot) != nil else {
            throw DriveAccessError.outsideRoot
        }
        return canonicalURL
    }

    /// Foundation can leave every symlink unresolved when the final component
    /// does not exist. Resolve the nearest existing ancestor, then append only
    /// its missing descendants. Reject dangling links rather than treating them
    /// as ordinary missing path components.
    private static func canonicalizingExistingAncestor(_ url: URL) throws -> URL {
        var ancestor = url.standardizedFileURL
        var missingComponents: [String] = []
        while !FileManager.default.fileExists(atPath: ancestor.path) {
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: ancestor.path)) != nil {
                throw DriveAccessError.outsideRoot
            }
            guard ancestor.path != "/" else { break }
            missingComponents.append(ancestor.lastPathComponent)
            ancestor.deleteLastPathComponent()
        }
        var canonical = ancestor.resolvingSymlinksInPath()
        for component in missingComponents.reversed() {
            canonical.appendPathComponent(component)
        }
        return canonical.standardizedFileURL
    }
}
