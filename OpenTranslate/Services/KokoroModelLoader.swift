import CryptoKit
import Foundation

@MainActor
final class KokoroModelLoader: ObservableObject {
    static let shared = KokoroModelLoader()

    static let modelFileName = "kokoro-v1_0.safetensors"
    static let installReceiptName = "installed.json"
    static let minimumFileBytes: Int64 = 280_000_000
    static let expectedFileBytes: Int64 = 327_115_152
    static let expectedSHA256 = "4e9ecdf03b8b6cf906070390237feda473dc13327cb8d56a43deaa374c02acd8"
    static let cachedHashKey = "kokoroModelSHA256"
    static let downloadURL = URL(
        string: "https://huggingface.co/mlx-community/Kokoro-82M-bf16/resolve/main/kokoro-v1_0.safetensors"
    )!

    struct InstallReceipt: Codable, Equatable {
        let path: String
        let bytes: Int64
        let installedAt: Date
    }

    struct IntegrityInfo: Equatable {
        let fileBytes: Int64?
        let hashPrefix: String?
        let hashValid: Bool?
        let validationMessage: String?
        let resolvedPath: String?

        var isValid: Bool {
            guard let fileBytes, fileBytes >= KokoroModelLoader.minimumFileBytes else { return false }
            return true
        }
    }

    @Published private(set) var isInstalled = false
    @Published private(set) var installedByteCount: Int64 = 0
    @Published private(set) var resolvedModelPath: String = ""
    @Published private(set) var progress: Double = 0
    @Published private(set) var isDownloading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var downloadStatus = ""

    private init() {
        _ = Self.consolidateExistingInstall()
        refreshInstalledState()
    }

    static var cacheModelDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Kokoro", isDirectory: true)
    }

    static var cacheModelFileURL: URL {
        cacheModelDirectory.appendingPathComponent(modelFileName)
    }

    static var modelDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Kokoro", isDirectory: true)
    }

    static var documentsModelDirectory: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Kokoro", isDirectory: true)
    }

    static var modelFileURL: URL {
        modelDirectory.appendingPathComponent(modelFileName)
    }

    static var documentsModelFileURL: URL {
        documentsModelDirectory.appendingPathComponent(modelFileName)
    }

    static var installReceiptURL: URL {
        modelDirectory.appendingPathComponent(installReceiptName)
    }

    static var legacySearchURLs: [URL] {
        [modelFileURL, documentsModelFileURL]
    }

    func refreshInstalledState() {
        _ = Self.consolidateExistingInstall()
        if let url = Self.resolvedModelURL() {
            installedByteCount = Self.fileByteCount(at: url) ?? 0
            resolvedModelPath = url.path
            isInstalled = installedByteCount >= Self.minimumFileBytes
        } else {
            installedByteCount = 0
            resolvedModelPath = Self.modelFileURL.path
            isInstalled = false
        }
    }

    func downloadModel(force: Bool = false) async {
        guard !isDownloading else { return }

        refreshInstalledState()
        if isInstalled, !force {
            return
        }

        isDownloading = true
        errorMessage = nil
        downloadStatus = ""
        progress = 0

        defer {
            isDownloading = false
            downloadStatus = ""
            refreshInstalledState()
        }

        do {
            try FileManager.default.createDirectory(at: Self.modelDirectory, withIntermediateDirectories: true)

            if force {
                Self.removeInstallArtifacts()
            } else if let existing = Self.resolvedModelURL() {
                try Self.promoteToCanonicalIfNeeded(from: existing)
                progress = 1
                return
            }

            progress = 0.02
            downloadStatus = "Connecting…"
            var request = URLRequest(url: Self.downloadURL)
            request.setValue("OpenTranslate/1.0", forHTTPHeaderField: "User-Agent")
            request.timeoutInterval = 60 * 30

            let partURL = Self.modelDirectory.appendingPathComponent("\(Self.modelFileName).part")
            try? FileManager.default.removeItem(at: partURL)

            downloadStatus = "Downloading…"
            let worker = KokoroDownloadWorker { [weak self] fraction in
                Task { @MainActor in
                    guard let self else { return }
                    self.progress = 0.02 + fraction * 0.84
                    let percent = Int(self.progress * 100)
                    self.downloadStatus = "Downloading… \(percent)%"
                }
            }
            let (tempURL, response) = try await worker.start(request: request)

            guard let http = response as? HTTPURLResponse else {
                try? FileManager.default.removeItem(at: tempURL)
                throw KokoroModelError.badResponse
            }
            guard (200 ... 299).contains(http.statusCode) else {
                try? FileManager.default.removeItem(at: tempURL)
                throw KokoroModelError.httpStatus(http.statusCode)
            }

            if FileManager.default.fileExists(atPath: partURL.path) {
                try? FileManager.default.removeItem(at: partURL)
            }
            try FileManager.default.moveItem(at: tempURL, to: partURL)

            progress = 0.88
            downloadStatus = "Verifying…"

            guard let fileSize = Self.fileByteCount(at: partURL), fileSize >= Self.minimumFileBytes else {
                let receivedSize = Self.fileByteCount(at: partURL) ?? 0
                try? FileManager.default.removeItem(at: partURL)
                throw KokoroModelError.fileTooSmall(received: receivedSize)
            }

            progress = 0.92
            if let hash = try? await Self.sha256(of: partURL) {
                UserDefaults.standard.set(hash, forKey: Self.cachedHashKey)
            }

            progress = 0.96
            downloadStatus = "Installing…"
            try Self.atomicInstall(from: partURL, to: Self.modelFileURL)
            try? FileManager.default.removeItem(at: partURL)
            Self.excludeFromBackup(Self.modelFileURL)
            try Self.writeInstallReceipt(bytes: fileSize)
            try Self.syncInferenceCopy(from: Self.modelFileURL)

            guard Self.resolvedModelURL() != nil else {
                throw KokoroModelError.modelNotInstalled
            }

            progress = 1
            downloadStatus = "Ready"
        } catch {
            if let kokoroError = error as? KokoroModelError {
                errorMessage = kokoroError.localizedDescription
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }

    func forceRedownload() async {
        Self.removeInstallArtifacts()
        KokoroQualityGate.reset()
        refreshInstalledState()
        await downloadModel(force: true)
    }

    func cancelDownload() {
        isDownloading = false
        refreshInstalledState()
    }

    static func resolvedModelURL() -> URL? {
        for url in legacySearchURLs {
            if let size = fileByteCount(at: url), size >= minimumFileBytes {
                return url
            }
        }
        return nil
    }

    static func validModelExists() -> Bool {
        resolvedModelURL() != nil
    }

    /// URL passed to `KokoroTTS` — a Caches copy like KokoroTestApp's bundled model path.
    static func inferenceModelURL() throws -> URL {
        guard let source = resolvedModelURL() else {
            throw KokoroModelError.modelNotInstalled
        }
        try syncInferenceCopy(from: source)
        guard let bytes = fileByteCount(at: cacheModelFileURL), bytes >= minimumFileBytes else {
            throw KokoroModelError.modelNotInstalled
        }
        return cacheModelFileURL
    }

    static func modelPathForInference() -> URL {
        if let url = try? inferenceModelURL() {
            return url
        }
        return resolvedModelURL() ?? modelFileURL
    }

    /// Copies the verified download into Caches so MLX can mmap weights like a bundle resource.
    static func syncInferenceCopy(from source: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: cacheModelDirectory, withIntermediateDirectories: true)

        if let sourceBytes = fileByteCount(at: source),
           let cacheBytes = fileByteCount(at: cacheModelFileURL),
           sourceBytes == cacheBytes,
           cacheBytes >= minimumFileBytes {
            return
        }

        let stagingURL = cacheModelDirectory.appendingPathComponent("\(modelFileName).staging")
        try? fileManager.removeItem(at: stagingURL)
        try fileManager.copyItem(at: source, to: stagingURL)
        try fileManager.setAttributes(
            [.protectionKey: FileProtectionType.none],
            ofItemAtPath: stagingURL.path
        )

        if fileManager.fileExists(atPath: cacheModelFileURL.path) {
            try fileManager.removeItem(at: cacheModelFileURL)
        }
        try fileManager.moveItem(at: stagingURL, to: cacheModelFileURL)
    }

    @discardableResult
    static func consolidateExistingInstall() -> URL? {
        guard let existing = resolvedModelURL() else { return nil }
        try? promoteToCanonicalIfNeeded(from: existing)
        try? syncInferenceCopy(from: modelFileURL)
        return resolvedModelURL()
    }

    static func fileByteCount(at url: URL) -> Int64? {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: url.path) else { return nil }

        if let number = try? fileManager.attributesOfItem(atPath: url.path)[.size] as? NSNumber {
            return number.int64Value
        }

        if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
            return Int64(size)
        }

        return nil
    }

    static func modelIntegrityInfo() -> IntegrityInfo {
        guard let url = resolvedModelURL() else {
            return IntegrityInfo(
                fileBytes: nil,
                hashPrefix: nil,
                hashValid: nil,
                validationMessage: "No model file found. Checked: \(legacySearchURLs.map(\.path).joined(separator: ", "))",
                resolvedPath: nil
            )
        }

        let fileSize = fileByteCount(at: url) ?? 0
        if fileSize < minimumFileBytes {
            return IntegrityInfo(
                fileBytes: fileSize,
                hashPrefix: nil,
                hashValid: false,
                validationMessage: "Model file is too small (\(fileSize) bytes).",
                resolvedPath: url.path
            )
        }

        if let cached = UserDefaults.standard.string(forKey: cachedHashKey) {
            let valid = cached == expectedSHA256
            return IntegrityInfo(
                fileBytes: fileSize,
                hashPrefix: String(cached.prefix(16)),
                hashValid: valid,
                validationMessage: valid ? nil : "Hash differs from reference (size OK).",
                resolvedPath: url.path
            )
        }

        return IntegrityInfo(
            fileBytes: fileSize,
            hashPrefix: nil,
            hashValid: nil,
            validationMessage: nil,
            resolvedPath: url.path
        )
    }

    @MainActor
    static func verifiedIntegrityInfo() async -> IntegrityInfo {
        let base = modelIntegrityInfo()
        guard let url = resolvedModelURL(),
              let fileSize = base.fileBytes,
              fileSize >= minimumFileBytes else { return base }

        if let cached = UserDefaults.standard.string(forKey: cachedHashKey) {
            let valid = cached == expectedSHA256
            return IntegrityInfo(
                fileBytes: fileSize,
                hashPrefix: String(cached.prefix(16)),
                hashValid: valid,
                validationMessage: valid ? nil : "Hash differs from reference (size OK).",
                resolvedPath: url.path
            )
        }

        do {
            let hash = try await sha256(of: url)
            UserDefaults.standard.set(hash, forKey: cachedHashKey)
            let valid = hash == expectedSHA256
            return IntegrityInfo(
                fileBytes: fileSize,
                hashPrefix: String(hash.prefix(16)),
                hashValid: valid,
                validationMessage: valid ? nil : "Hash differs from reference (size OK).",
                resolvedPath: url.path
            )
        } catch {
            return IntegrityInfo(
                fileBytes: fileSize,
                hashPrefix: nil,
                hashValid: nil,
                validationMessage: "Could not verify hash: \(error.localizedDescription)",
                resolvedPath: url.path
            )
        }
    }

    static func sha256(of url: URL) async throws -> String {
        try await Task.detached(priority: .utility) {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }

            var hasher = SHA256()
            while true {
                let chunk = try handle.read(upToCount: 1_048_576) ?? Data()
                if chunk.isEmpty { break }
                hasher.update(data: chunk)
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }

    private static func promoteToCanonicalIfNeeded(from source: URL) throws {
        if source.path == modelFileURL.path {
            excludeFromBackup(modelFileURL)
            if let bytes = fileByteCount(at: modelFileURL) {
                try writeInstallReceipt(bytes: bytes)
            }
            return
        }

        try atomicInstall(from: source, to: modelFileURL)
        excludeFromBackup(modelFileURL)
        if let bytes = fileByteCount(at: modelFileURL) {
            try writeInstallReceipt(bytes: bytes)
        }
    }

    private static func atomicInstall(from source: URL, to destination: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        do {
            try fileManager.moveItem(at: source, to: destination)
        } catch {
            try fileManager.copyItem(at: source, to: destination)
            try? fileManager.removeItem(at: source)
        }
    }

    private static func writeInstallReceipt(bytes: Int64) throws {
        let receipt = InstallReceipt(
            path: modelFileURL.path,
            bytes: bytes,
            installedAt: Date()
        )
        let data = try JSONEncoder().encode(receipt)
        try data.write(to: installReceiptURL, options: .atomic)
        excludeFromBackup(installReceiptURL)
    }

    private static func removeInstallArtifacts() {
        let fileManager = FileManager.default
        for url in legacySearchURLs {
            try? fileManager.removeItem(at: url)
        }
        try? fileManager.removeItem(at: installReceiptURL)
        try? fileManager.removeItem(
            at: modelDirectory.appendingPathComponent("\(modelFileName).part")
        )
        try? fileManager.removeItem(at: cacheModelFileURL)
        try? fileManager.removeItem(
            at: cacheModelDirectory.appendingPathComponent("\(modelFileName).staging")
        )
        UserDefaults.standard.removeObject(forKey: cachedHashKey)
    }

    private static func excludeFromBackup(_ url: URL) {
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableURL = url
        try? mutableURL.setResourceValues(resourceValues)
    }
}

/// Reports real byte progress from `URLSession` during large file downloads.
private final class KokoroDownloadWorker: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private var session: URLSession!
    private var finishedFileURL: URL?
    private var finishedResponse: URLResponse?
    private let onProgress: (@Sendable (Double) -> Void)?

    init(onProgress: (@Sendable (Double) -> Void)?) {
        self.onProgress = onProgress
        super.init()
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60 * 30
        config.timeoutIntervalForResource = 60 * 60
        config.waitsForConnectivity = true
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    func start(request: URLRequest) async throws -> (URL, URLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            session.downloadTask(with: request).resume()
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let expected = totalBytesExpectedToWrite > 0
            ? Double(totalBytesExpectedToWrite)
            : Double(KokoroModelLoader.expectedFileBytes)
        guard expected > 0 else { return }
        onProgress?(min(1.0, Double(totalBytesWritten) / expected))
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("kokoro-\(UUID().uuidString).part")
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: location, to: dest)
            finishedFileURL = dest
            finishedResponse = downloadTask.response
        } catch {
            continuation?.resume(throwing: error)
            continuation = nil
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer { session.finishTasksAndInvalidate() }
        if let error {
            continuation?.resume(throwing: error)
        } else if let finishedFileURL, let finishedResponse {
            continuation?.resume(returning: (finishedFileURL, finishedResponse))
        } else {
            continuation?.resume(throwing: KokoroModelError.badResponse)
        }
        continuation = nil
    }
}

enum KokoroModelError: LocalizedError {
    case fileTooSmall(received: Int64)
    case incorrectFileSize(received: Int64, expected: Int64)
    case unexpectedContentLength(received: Int64)
    case hashMismatch
    case badResponse
    case httpStatus(Int)
    case voiceAssetMissing
    case voicePackUnreadable
    case modelNotInstalled

    var errorDescription: String? {
        switch self {
        case .fileTooSmall(let received):
            let got = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
            return "Downloaded neural voice file is too small (\(got)). Check your connection and try again."
        case .incorrectFileSize(let received, let expected):
            let got = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
            let want = ByteCountFormatter.string(fromByteCount: expected, countStyle: .file)
            return "Downloaded file size (\(got)) does not match expected (\(want))."
        case .unexpectedContentLength(let received):
            let got = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
            return "Server reported unexpected file size (\(got))."
        case .hashMismatch:
            return "Downloaded model failed integrity check (SHA256 mismatch)."
        case .badResponse:
            return "Neural voice download failed — invalid server response."
        case .httpStatus(let code):
            if code == 404 {
                return "Neural voice model file was not found on the server."
            }
            return "Neural voice download failed (HTTP \(code))."
        case .voiceAssetMissing:
            return "Neural voice assets are missing. Download the voice pack in Settings or switch to a supported language."
        case .voicePackUnreadable:
            return "The downloaded voice pack could not be read. Delete the app cache or reinstall, then download again."
        case .modelNotInstalled:
            return "Neural voice model file could not be saved. Check available storage and try again."
        }
    }
}
