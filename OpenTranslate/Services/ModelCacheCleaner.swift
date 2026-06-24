import Foundation

enum ModelCacheCleaner {
    private static let cacheFolderNames = [
        "com.apple.e5rt.e5bundlecache",
        "com.apple.CoreML",
        "coreml",
    ]

    /// Total bytes in Core ML / Neural Engine compiler caches (grows during first compile).
    static func compilationCacheByteCount() -> Int64 {
        let fileManager = FileManager.default
        guard let cachesRoot = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return 0
        }

        var total: Int64 = 0
        for url in compilationCacheURLs(root: cachesRoot) {
            total += directoryByteCount(at: url, fileManager: fileManager)
        }
        return total
    }

    /// Returns true when Core ML / Neural Engine compiler caches appear populated.
    static func hasCompilationCache(minimumBytes: Int64 = 1_000_000) -> Bool {
        let fileManager = FileManager.default
        guard let cachesRoot = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return false
        }

        var total: Int64 = 0
        for url in compilationCacheURLs(root: cachesRoot) {
            total += directoryByteCount(at: url, fileManager: fileManager)
            if total >= minimumBytes {
                return true
            }
        }
        return false
    }

    /// Removes Core ML / Neural Engine compiler caches that can fill the app sandbox.
    @discardableResult
    static func clearCompilationCaches() -> Int64 {
        let fileManager = FileManager.default
        var freedBytes: Int64 = 0

        guard let cachesRoot = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return 0
        }

        let targets = compilationCacheURLs(root: cachesRoot)
        for url in targets {
            freedBytes += removeItem(at: url, fileManager: fileManager)
        }

        removeStaleTemporaryBundles(in: cachesRoot, fileManager: fileManager)
        return freedBytes
    }

    /// Drops incomplete compile artifacts without removing finished e5 bundles.
    static func reclaimTransientCompileArtifacts() {
        let fileManager = FileManager.default
        guard let cachesRoot = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return
        }
        removeStaleTemporaryBundles(in: cachesRoot, fileManager: fileManager)
    }

    static func availableImportantStorageBytes() -> Int64? {
        guard let cachesRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let values = try? cachesRoot.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    static func formattedByteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private static func compilationCacheURLs(root: URL) -> [URL] {
        var urls: [URL] = []
        let fileManager = FileManager.default

        if let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let url as URL in enumerator {
                let name = url.lastPathComponent
                if cacheFolderNames.contains(name) {
                    urls.append(url)
                }
            }
        }

        for name in cacheFolderNames {
            let direct = root.appending(path: name)
            if fileManager.fileExists(atPath: direct.path) {
                urls.append(direct)
            }
        }

        if let bundleID = Bundle.main.bundleIdentifier {
            let bundleCaches = root.appending(path: bundleID)
            if fileManager.fileExists(atPath: bundleCaches.path) {
                urls.append(bundleCaches)
            }
        }

        return Array(Set(urls.map(\.path))).map { URL(fileURLWithPath: $0) }
    }

    private static func removeStaleTemporaryBundles(in root: URL, fileManager: FileManager) {
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            if name.hasSuffix(".tmp") || name.contains(".bundle.tmp.") {
                _ = removeItem(at: url, fileManager: fileManager)
            }
        }
    }

    @discardableResult
    private static func removeItem(at url: URL, fileManager: FileManager) -> Int64 {
        let size = directoryByteCount(at: url, fileManager: fileManager)
        do {
            try fileManager.removeItem(at: url)
            return size
        } catch {
            return 0
        }
    }

    private static func directoryByteCount(at url: URL, fileManager: FileManager) -> Int64 {
        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey],
            options: []
        ) else {
            return 0
        }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            total += Int64(size)
        }
        return total
    }
}
