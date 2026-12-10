import Darwin
import DriveCore
import Foundation
import ObjectiveC

enum ProviderDownloadResolver {
    private static let provider = "com.apple.CloudDocs.iCloudDriveFileProvider"
    private static let batchSize = 128

    struct ResolvedFile: Sendable {
        let path: String
        let identity: FileIdentity
    }

    static func resolve(_ identifiers: [String], parallelism: Int = 4) async -> [String: ResolvedFile] {
        guard !identifiers.isEmpty, !Task.isCancelled else { return [:] }
        var seen = Set<String>()
        let ids = identifiers.filter { !$0.isEmpty && seen.insert($0).inserted }
        guard !ids.isEmpty else { return [:] }

        let worker = Task.detached(priority: .utility) { () -> [String: ResolvedFile] in
            // The provider can reply on a different thread, so a thread-local policy is insufficient.
            guard
                getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS)
                    == IOPOL_MATERIALIZE_DATALESS_FILES_OFF,
                let lookup = Lookup()
            else { return [:] }

            let batches = stride(from: 0, to: ids.count, by: batchSize).map {
                Array(ids[$0..<min($0 + batchSize, ids.count)])
            }
            let workerCount = min(max(parallelism, 1), 8, batches.count)
            return await withTaskGroup(of: [String: ResolvedFile].self) { group in
                for worker in 0..<workerCount {
                    group.addTask {
                        var resolved: [String: ResolvedFile] = [:]
                        for index in stride(from: worker, to: batches.count, by: workerCount) {
                            guard !Task.isCancelled else { break }
                            resolved.merge(await lookup.resolve(batches[index])) { existing, _ in existing }
                        }
                        return resolved
                    }
                }

                var resolved: [String: ResolvedFile] = [:]
                for await result in group {
                    resolved.merge(result) { existing, _ in existing }
                }
                return resolved
            }
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private final class Lookup: @unchecked Sendable {
        private typealias ManagerFactory = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>?
        private typealias ItemLookup =
            @convention(c) (
                AnyObject, Selector, NSURL, UnsafeMutableRawPointer?
            ) -> Unmanaged<AnyObject>?
        private typealias Reply = @convention(block) (NSDictionary?, NSError?) -> Void
        private typealias Fetch =
            @convention(c) (
                AnyObject, Selector, NSArray, NSString, NSString, Bool, @escaping Reply
            ) -> Void

        private let manager: AnyObject
        private let domain: String
        private let roots: [String]
        private let lookupRoots: [String]
        private let fetch: Fetch
        private static let frameworkIsLoaded =
            dlopen("/System/Library/Frameworks/FileProvider.framework/FileProvider", RTLD_LAZY) != nil
        private static let dataPrefix = "/System/Volumes/Data"
        private static let fetchSelector = NSSelectorFromString(
            "fetchFSItemsForItemIdentifiers:providerIdentifier:domainIdentifier:materializingIfNeeded:completionHandler:"
        )

        init?() {
            // This read-only SPI is optional because File Provider can change it between macOS versions.
            guard Self.frameworkIsLoaded,
                let managerClass: AnyClass = NSClassFromString("FPItemManager")
            else { return nil }

            let managerSelector = NSSelectorFromString("defaultManager")
            let itemSelector = NSSelectorFromString("itemForURL:error:")
            guard let factory = class_getClassMethod(managerClass, managerSelector),
                let itemMethod = class_getInstanceMethod(managerClass, itemSelector),
                let fetchMethod = class_getInstanceMethod(managerClass, Self.fetchSelector),
                method_getNumberOfArguments(factory) == 2,
                method_getNumberOfArguments(itemMethod) == 4,
                method_getNumberOfArguments(fetchMethod) == 7,
                let materializationArgument = Self.argumentType(fetchMethod, at: 5),
                materializationArgument == "B" || materializationArgument == "c",
                Self.argumentType(fetchMethod, at: 6) == "@?",
                let manager = unsafeBitCast(method_getImplementation(factory), to: ManagerFactory.self)(
                    managerClass, managerSelector
                )?.takeUnretainedValue()
            else { return nil }

            let itemForURL = unsafeBitCast(method_getImplementation(itemMethod), to: ItemLookup.self)
            let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            let candidates = ["Library/Mobile Documents/com~apple~CloudDocs", "Documents", "Desktop"]
            var domains = Set<String>()
            var scopedRoots = Set<String>()
            var lookupRoots = Set<String>()
            for candidate in candidates {
                let root = home.appendingPathComponent(candidate, isDirectory: true)
                var info = stat()
                guard lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                    let path = Self.canonicalPath(root.path),
                    let item = itemForURL(manager, itemSelector, root as NSURL, nil)?.takeUnretainedValue()
                        as? NSObject,
                    Self.string("providerIdentifier", on: item) == provider,
                    let domain = Self.string("domainIdentifier", on: item), !domain.isEmpty
                else { continue }
                scopedRoots.insert(path)
                lookupRoots.insert(root.path)
                lookupRoots.insert(path)
                domains.insert(domain)
            }
            guard domains.count == 1, let domain = domains.first else { return nil }

            self.manager = manager
            self.domain = domain
            self.roots = Array(scopedRoots)
            self.lookupRoots = Array(lookupRoots)
            self.fetch = unsafeBitCast(method_getImplementation(fetchMethod), to: Fetch.self)
        }

        func resolve(_ ids: [String]) async -> [String: ResolvedFile] {
            await withCheckedContinuation { continuation in
                fetch(manager, Self.fetchSelector, ids as NSArray, provider as NSString, domain as NSString, false) {
                    [self] items, error in
                    guard error == nil, let items, items.count <= ids.count,
                        let keys = items.allKeys as? [String], Set(keys).isSubset(of: Set(ids))
                    else {
                        continuation.resume(returning: [:])
                        return
                    }

                    var paths: [String: ResolvedFile] = [:]
                    for id in ids {
                        guard let item = items[id] as? NSObject,
                            Self.string("itemIdentifier", on: item) == id,
                            Self.string("providerIdentifier", on: item) == provider,
                            Self.string("domainIdentifier", on: item) == domain,
                            let fileURL = Self.property("fileURL", on: item) as? NSURL,
                            fileURL.isFileURL,
                            let path = fileURL.filePathURL?.standardizedFileURL.path,
                            lookupRoots.contains(where: {
                                path.hasPrefix($0 + "/") || path.hasPrefix(Self.dataPrefix + $0 + "/")
                            }),
                            let canonical = Self.canonicalPath(path),
                            roots.contains(where: { canonical.hasPrefix($0 + "/") })
                        else { continue }

                        guard let original = FileIdentity.read(at: URL(fileURLWithPath: path)),
                            let identity = FileIdentity.read(at: URL(fileURLWithPath: canonical)),
                            original == identity
                        else { continue }
                        paths[id] = ResolvedFile(path: canonical, identity: identity)
                    }
                    continuation.resume(returning: paths)
                }
            }
        }

        private static func property(_ name: String, on item: NSObject) -> AnyObject? {
            let selector = NSSelectorFromString(name)
            guard item.responds(to: selector) else { return nil }
            return item.perform(selector)?.takeUnretainedValue()
        }

        private static func argumentType(_ method: Method, at index: UInt32) -> String? {
            guard let type = method_copyArgumentType(method, index) else { return nil }
            defer { free(type) }
            return String(cString: type)
        }

        private static func string(_ name: String, on item: NSObject) -> String? {
            property(name, on: item) as? String
        }

        private static func canonicalPath(_ path: String) -> String? {
            guard path.hasPrefix("/"), let resolved = realpath(path, nil) else { return nil }
            defer { free(resolved) }
            return String(validatingUTF8: resolved)
        }
    }
}
