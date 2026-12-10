import CryptoKit
import Foundation
import Observation

/// Downloads, verifies and deletes on-device models.
///
/// Files go through a background `URLSession`, so a multi-gigabyte download keeps going while the
/// learner leaves the app. Each finished file is checked against its pinned size and SHA-256; a
/// model counts as installed once every file has passed and the `.installed` marker is written.
/// The models folder is excluded from iCloud backup.
@MainActor
@Observable
final class LocalModelStore {
    static let shared = LocalModelStore()

    enum State: Equatable {
        case notDownloaded
        case downloading(received: Int64, total: Int64)
        case paused(received: Int64, total: Int64)
        case verifying
        case installed
        case failed(String)
    }

    private(set) var states: [String: State] = [:]

    var source: LocalModelSource {
        didSet { UserDefaults.standard.set(source.rawValue, forKey: Self.sourceKey) }
    }

    /// Set by the app delegate when iOS relaunches the app for finished background transfers
    @ObservationIgnored var backgroundEventsCompletion: (() -> Void)?

    @ObservationIgnored private var session: URLSession!
    /// Used for a file when the background transfer service is unavailable (it refuses unsigned
    /// Simulator builds, for one); such a transfer stops if the app is suspended
    @ObservationIgnored private var foregroundSession: URLSession!
    @ObservationIgnored private var foregroundKeys: Set<String> = []
    @ObservationIgnored private let delegate = DownloadDelegate()
    /// Bytes written per running task, keyed by task description ("modelID|path")
    @ObservationIgnored private var taskBytes: [String: Int64] = [:]
    @ObservationIgnored private var resumeData: [String: Data] = [:]
    @ObservationIgnored private var lastProgressPublish: [String: Date] = [:]

    private static let sourceKey = "tootspeak.localModel.source.v1"
    static let sessionIdentifier = "com.allen0125.tootspeak.model-download"

    private init() {
        source = UserDefaults.standard.string(forKey: Self.sourceKey).flatMap(LocalModelSource.init) ?? .preferred
        for spec in LocalModelCatalog.all {
            if Self.isInstalled(spec) {
                states[spec.id] = .installed
            } else {
                let partial = spec.files.reduce(Int64(0)) { sum, file in
                    let url = Self.directory(for: spec).appending(path: file.path)
                    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
                    return sum + (size == file.size ? file.size : 0)
                }
                states[spec.id] = partial > 0 ? .paused(received: partial, total: spec.downloadSize) : .notDownloaded
            }
        }
        Self.removeRetiredModels()
        delegate.store = self
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.timeoutIntervalForResource = 60 * 60 * 24
        session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        foregroundSession = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        // Pick up transfers that kept running while the app was closed
        session.getAllTasks { tasks in
            let running = tasks.compactMap { task -> (String, Int64)? in
                guard task.state == .running, let key = task.taskDescription else { return nil }
                return (key, task.countOfBytesReceived)
            }
            Task { @MainActor in
                for (key, bytes) in running {
                    guard let spec = Self.spec(forTaskKey: key), !Self.isInstalled(spec) else { continue }
                    self.taskBytes[key] = bytes
                    self.states[spec.id] = .downloading(received: 0, total: spec.downloadSize)
                    self.publishProgress(spec, force: true)
                }
            }
        }
    }

    // MARK: - Locations

    nonisolated static var rootDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "Models", directoryHint: .isDirectory)
    }

    nonisolated static func directory(for spec: LocalModelSpec) -> URL {
        rootDirectory.appending(path: spec.id, directoryHint: .isDirectory)
    }

    nonisolated private static func marker(for spec: LocalModelSpec) -> URL {
        directory(for: spec).appending(path: ".installed")
    }

    nonisolated static func isInstalled(_ spec: LocalModelSpec) -> Bool {
        FileManager.default.fileExists(atPath: marker(for: spec).path)
    }

    func isInstalled(_ id: String) -> Bool {
        states[id] == .installed
    }

    func state(_ spec: LocalModelSpec) -> State {
        states[spec.id] ?? .notDownloaded
    }

    // MARK: - Actions

    func download(_ spec: LocalModelSpec) {
        switch state(spec) {
        case .downloading, .verifying, .installed: return
        default: break
        }
        do {
            try prepareDirectory(for: spec)
        } catch {
            states[spec.id] = .failed(error.localizedDescription)
            return
        }
        let pending = spec.files.filter { !verifiedFiles.contains(Self.taskKey(spec, $0)) && taskBytes[Self.taskKey(spec, $0)] == nil }
        let needed = pending.filter { !fileOnDisk($0, of: spec) }.reduce(Int64(0)) { $0 + $1.size }
        if let free = Self.freeDiskSpace, free < needed + 300_000_000 {
            let size = ByteCountFormatter.string(fromByteCount: needed + 300_000_000, countStyle: .file)
            states[spec.id] = .failed(String(localized: "存储空间不足，需要约 \(size)"))
            return
        }
        states[spec.id] = .downloading(received: 0, total: spec.downloadSize)
        for file in pending {
            if fileOnDisk(file, of: spec) {
                // Left by an earlier run: hash it before trusting it
                verifyExisting(file, of: spec)
            } else {
                startTransfer(file, of: spec)
            }
        }
        finishIfComplete(spec)
    }

    func pause(_ spec: LocalModelSpec) {
        pause(spec, in: foregroundSession)
        pause(spec, in: session)
    }

    private func pause(_ spec: LocalModelSpec, in session: URLSession) {
        session.getAllTasks { tasks in
            for task in tasks {
                guard let key = task.taskDescription, Self.spec(forTaskKey: key)?.id == spec.id,
                      let download = task as? URLSessionDownloadTask else { continue }
                download.cancel { data in
                    Task { @MainActor in
                        if let data { self.resumeData[key] = data }
                    }
                }
            }
            Task { @MainActor in
                if case .downloading(let received, let total) = self.states[spec.id] {
                    self.states[spec.id] = .paused(received: received, total: total)
                }
            }
        }
    }

    func delete(_ spec: LocalModelSpec) {
        pause(spec)
        let belongs: (String) -> Bool = { Self.spec(forTaskKey: $0)?.id == spec.id }
        resumeData = resumeData.filter { !belongs($0.key) }
        taskBytes = taskBytes.filter { !belongs($0.key) }
        verifiedFiles = verifiedFiles.filter { !belongs($0) }
        try? FileManager.default.removeItem(at: Self.directory(for: spec))
        states[spec.id] = .notDownloaded
        Task { await LocalLLMEngine.shared.unload() }
    }

    // MARK: - Delegate callbacks

    fileprivate func didWrite(key: String, totalBytes: Int64) {
        guard let spec = Self.spec(forTaskKey: key), taskBytes[key] != nil else { return }
        taskBytes[key] = totalBytes
        publishProgress(spec, force: false)
    }

    /// The file has been moved into the model folder (or the move failed with `error`).
    fileprivate func didFinish(key: String, error: String?) {
        guard let spec = Self.spec(forTaskKey: key), let file = Self.file(forTaskKey: key) else { return }
        taskBytes[key] = nil
        let url = Self.directory(for: spec).appending(path: file.path)
        if states[spec.id] == .notDownloaded {
            // Deleted while the transfer was finishing
            try? FileManager.default.removeItem(at: url)
            return
        }
        if let error {
            fail(spec, error)
            return
        }
        hashing.insert(key)
        finishIfComplete(spec)
        Task {
            let ok = await Self.verify(file, at: url)
            self.hashing.remove(key)
            if ok {
                self.verifiedFiles.insert(key)
                self.finishIfComplete(spec)
            } else {
                try? FileManager.default.removeItem(at: url)
                self.fail(spec, String(localized: "\(file.path) 校验失败，请重新下载"))
            }
        }
    }

    fileprivate func didFail(key: String, error: Error, resumeData data: Data?) {
        guard let spec = Self.spec(forTaskKey: key) else { return }
        taskBytes[key] = nil
        if let data { resumeData[key] = data }
        let code = (error as? URLError)?.code
        if code == .cancelled { return }   // paused or deleted
        if (code == .unknown || code == .backgroundSessionWasDisconnected), !foregroundKeys.contains(key),
           let file = Self.file(forTaskKey: key), case .downloading = states[spec.id] {
            // The background transfer service is unavailable: fetch this file in the app instead
            foregroundKeys.insert(key)
            startTransfer(file, of: spec)
            return
        }
        fail(spec, error.localizedDescription)
    }

    fileprivate func finishBackgroundEvents() {
        backgroundEventsCompletion?()
        backgroundEventsCompletion = nil
    }

    // MARK: - Internals

    /// Files that passed the hash check this session ("modelID|path")
    @ObservationIgnored private var verifiedFiles: Set<String> = []
    /// Files being hashed
    @ObservationIgnored private var hashing: Set<String> = []

    private func startTransfer(_ file: LocalModelSpec.File, of spec: LocalModelSpec) {
        let key = Self.taskKey(spec, file)
        let task: URLSessionDownloadTask
        let session: URLSession = foregroundKeys.contains(key) ? foregroundSession : self.session
        if let data = resumeData.removeValue(forKey: key) {
            task = session.downloadTask(withResumeData: data)
        } else {
            task = session.downloadTask(with: source.url(for: spec, file: file))
        }
        task.taskDescription = key
        task.countOfBytesClientExpectsToReceive = file.size
        taskBytes[key] = 0
        task.resume()
    }

    private func verifyExisting(_ file: LocalModelSpec.File, of spec: LocalModelSpec) {
        let key = Self.taskKey(spec, file)
        let url = Self.directory(for: spec).appending(path: file.path)
        hashing.insert(key)
        Task {
            let ok = await Self.verify(file, at: url)
            self.hashing.remove(key)
            if ok {
                self.verifiedFiles.insert(key)
            } else {
                try? FileManager.default.removeItem(at: url)
                if case .downloading = self.states[spec.id] { self.startTransfer(file, of: spec) }
            }
            self.finishIfComplete(spec)
        }
    }

    private func finishIfComplete(_ spec: LocalModelSpec) {
        let keys = spec.files.map { Self.taskKey(spec, $0) }
        if keys.allSatisfy(verifiedFiles.contains) {
            FileManager.default.createFile(atPath: Self.marker(for: spec).path, contents: Data())
            states[spec.id] = .installed
            return
        }
        guard case .downloading = states[spec.id] else {
            if states[spec.id] == .verifying && !keys.contains(where: hashing.contains) {
                publishProgress(spec, force: true)
            }
            return
        }
        let transferring = keys.contains { taskBytes[$0] != nil }
        if !transferring && keys.contains(where: hashing.contains) {
            states[spec.id] = .verifying
        } else {
            publishProgress(spec, force: true)
        }
    }

    private func fail(_ spec: LocalModelSpec, _ message: String) {
        // Stop the model's other transfers; finished files stay for the next attempt
        pause(spec)
        states[spec.id] = .failed(message)
    }

    private func publishProgress(_ spec: LocalModelSpec, force: Bool) {
        let now = Date()
        if !force, let last = lastProgressPublish[spec.id], now.timeIntervalSince(last) < 0.25 { return }
        lastProgressPublish[spec.id] = now
        let done = spec.files.reduce(Int64(0)) { sum, file in
            let key = Self.taskKey(spec, file)
            if let bytes = taskBytes[key] { return sum + bytes }
            return sum + (verifiedFiles.contains(key) || fileOnDisk(file, of: spec) ? file.size : 0)
        }
        switch states[spec.id] {
        case .downloading, .verifying, .none:
            states[spec.id] = .downloading(received: done, total: spec.downloadSize)
        default:
            break
        }
    }

    private func fileOnDisk(_ file: LocalModelSpec.File, of spec: LocalModelSpec) -> Bool {
        let url = Self.directory(for: spec).appending(path: file.path)
        return (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) == file.size
    }

    private func prepareDirectory(for spec: LocalModelSpec) throws {
        var root = Self.rootDirectory
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Gigabytes of downloadable weights do not belong in the learner's iCloud backup
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        try FileManager.default.createDirectory(at: Self.directory(for: spec), withIntermediateDirectories: true)
    }

    /// Deletes folders of models an app update dropped from the catalog: they hold gigabytes.
    nonisolated private static func removeRetiredModels() {
        let known = Set(LocalModelCatalog.all.map(\.id))
        let folders = (try? FileManager.default.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: nil)) ?? []
        for folder in folders where !known.contains(folder.lastPathComponent) {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    nonisolated private static var freeDiskSpace: Int64? {
        let values = try? URL.applicationSupportDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    nonisolated static func taskKey(_ spec: LocalModelSpec, _ file: LocalModelSpec.File) -> String {
        "\(spec.id)|\(file.path)"
    }

    nonisolated static func spec(forTaskKey key: String) -> LocalModelSpec? {
        LocalModelCatalog.spec(id: String(key.split(separator: "|").first ?? ""))
    }

    nonisolated static func file(forTaskKey key: String) -> LocalModelSpec.File? {
        let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        return spec(forTaskKey: key)?.files.first { $0.path == parts[1] }
    }

    /// Streams the file through SHA-256 off the main thread.
    nonisolated static func verify(_ file: LocalModelSpec.File, at url: URL) async -> Bool {
        await Task.detached(priority: .utility) {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
            defer { try? handle.close() }
            var hasher = SHA256()
            var total: Int64 = 0
            while true {
                let chunk: Data? = autoreleasepool { try? handle.read(upToCount: 8 << 20) }
                guard let chunk, !chunk.isEmpty else { break }
                total += Int64(chunk.count)
                hasher.update(data: chunk)
            }
            guard total == file.size else { return false }
            let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            return digest == file.sha256
        }.value
    }
}

/// URLSession delegate for the background download session. Finished files must be moved before
/// the callback returns, so that happens here; everything else hops to the main actor.
private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    weak var store: LocalModelStore?

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let key = downloadTask.taskDescription else { return }
        Task { @MainActor in self.store?.didWrite(key: key, totalBytes: totalBytesWritten) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let key = downloadTask.taskDescription,
              let spec = LocalModelStore.spec(forTaskKey: key),
              let file = LocalModelStore.file(forTaskKey: key) else { return }
        var error: String?
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            error = String(localized: "下载失败（HTTP \(http.statusCode)）")
        } else {
            let target = LocalModelStore.directory(for: spec).appending(path: file.path)
            do {
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.moveItem(at: location, to: target)
            } catch let moveError {
                error = moveError.localizedDescription
            }
        }
        Task { @MainActor in self.store?.didFinish(key: key, error: error) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let key = task.taskDescription else { return }
        let data = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        Task { @MainActor in self.store?.didFail(key: key, error: error, resumeData: data) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in self.store?.finishBackgroundEvents() }
    }
}
