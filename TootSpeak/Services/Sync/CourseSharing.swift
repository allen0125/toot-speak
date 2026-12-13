import CloudKit
import Foundation
import Observation

/// Shares a collection through an iCloud link, and imports collections shared that way, so learners
/// never have to upload course material to a third-party cloud drive.
///
/// **Sharing.** With iCloud sync on, a collection's records already sit in the private "Library"
/// zone, its lessons and audio pointing at it through `parent` (see `CloudSyncEngine`). A `CKShare`
/// on the collection record therefore shares the whole collection without copying anything. The share
/// is public and read-only: anyone with the link and an iCloud account can join.
///
/// **Importing.** The recipient joins the share, copies the collection into their library the way a
/// course pack is imported (lesson IDs kept, so importing again updates in place), then leaves the
/// share. CloudKit allows 100 participants per share, so leaving frees the place at once. Recipients
/// leave whether the import finished, failed or was cancelled; a share not yet left (app closed,
/// offline) is remembered and left on the next launch.
@MainActor
@Observable
final class CourseShareCenter {
    struct OwnerLink: Equatable {
        var url: URL
        /// People who joined through the link and have not left yet
        var participants: Int
        /// Records of the collection still waiting to upload from this device
        var pendingUploads: Int
    }

    struct IncomingImport: Identifiable {
        enum Phase: Equatable {
            case joining
            case listing
            case downloading(done: Int, total: Int)
            case finished(String)
            case failed(String)
        }

        let id = UUID()
        var title: String
        var phase: Phase

        var isRunning: Bool {
            switch phase {
            case .joining, .listing, .downloading: return true
            case .finished, .failed: return false
            }
        }
    }

    enum ShareError: LocalizedError {
        case unavailable
        case otherApp
        case ownShare
        case notACollection
        case empty
        case joinFailed(String)

        var errorDescription: String? {
            switch self {
            case .unavailable: return String(localized: "这个版本没有开通 iCloud，无法使用 iCloud 链接")
            case .otherApp: return String(localized: "这个链接不是 Toot Speak 的课程分享")
            case .ownShare: return String(localized: "这是你自己分享的合集，它已经在你的课程库里了")
            case .notACollection: return String(localized: "链接里没有可导入的合集")
            case .empty: return String(localized: "分享的合集里还没有可导入的课程")
            case .joinFailed(let reason): return String(localized: "无法加入这个分享：\(reason)。链接名额可能已满，可以请分享者重置链接。")
            }
        }
    }

    /// The import started from a link, shown in a sheet until dismissed
    private(set) var incoming: IncomingImport?

    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private let importer: ImportCoordinator
    @ObservationIgnored private let sync: CloudSyncEngine
    @ObservationIgnored private var importTask: Task<Void, Never>?
    /// The share being imported right now, never left by the cleanup of earlier ones
    @ObservationIgnored private var activeShareID: CKRecord.ID?
    @ObservationIgnored private var queued: [CKShare.Metadata] = []

    private static let toLeaveKey = "nceflow.sharedImports.toLeave.v1"

    init(library: LibraryStore, importer: ImportCoordinator, sync: CloudSyncEngine) {
        self.library = library
        self.importer = importer
        self.sync = sync
    }

    private var container: CKContainer? {
        CloudSyncEngine.containerIdentifier.map { CKContainer(identifier: $0) }
    }

    // MARK: - Sharing a collection

    /// The collection's share link, creating the share the first time. `reset` replaces an existing
    /// link with a new one (the old link stops working and everyone still joined is removed).
    func link(for collectionID: String, reset: Bool = false) async throws -> OwnerLink {
        guard let database = sync.privateDatabase else { throw CloudSyncEngine.SharingError.syncOff }
        let rootID = SyncItem.collection(collectionID).recordID

        var root = try? await database.record(for: rootID)
        if let existing = root?.share {
            if reset {
                try await deleteShare(existing.recordID, in: database)
                root = try? await database.record(for: rootID)
            } else if let share = try await database.record(for: existing.recordID) as? CKShare, let url = share.url {
                return OwnerLink(url: url, participants: Self.joinedCount(share),
                                 pendingUploads: sync.pendingUploads(in: collectionID))
            }
        }

        // First share (or a fresh link): make sure the hierarchy is in iCloud, then attach the share
        let pending = try await sync.prepareCollectionForSharing(collectionID)
        let current = try await database.record(for: rootID)
        let share = CKShare(rootRecord: current)
        share.publicPermission = .readOnly
        let title: String = library.collection(id: collectionID)?.name ?? (current["name"] as? String) ?? ""
        share[CKShare.SystemFieldKey.title] = title as CKRecordValue
        let results = try await database.modifyRecords(saving: [current, share], deleting: [])
        if case .success(let savedRoot)? = results.saveResults[rootID] {
            sync.rememberServerRecord(savedRoot)
        }
        guard case .success(let saved)? = results.saveResults[share.recordID],
              let savedShare = saved as? CKShare, let url = savedShare.url else {
            if case .failure(let error)? = results.saveResults[share.recordID] { throw error }
            throw CloudSyncEngine.SharingError.notUploaded
        }
        return OwnerLink(url: url, participants: 0, pendingUploads: pending)
    }

    /// Stops sharing: the link stops working and everyone still joined is removed.
    func stopSharing(_ collectionID: String) async throws {
        guard let database = sync.privateDatabase else { throw CloudSyncEngine.SharingError.syncOff }
        let rootID = SyncItem.collection(collectionID).recordID
        guard let share = try await database.record(for: rootID).share else { return }
        try await deleteShare(share.recordID, in: database)
        if let root = try? await database.record(for: rootID) { sync.rememberServerRecord(root) }
    }

    private func deleteShare(_ shareID: CKRecord.ID, in database: CKDatabase) async throws {
        do {
            _ = try await database.deleteRecord(withID: shareID)
        } catch let error as CKError where error.code == .unknownItem {
            // Already gone
        }
    }

    private static func joinedCount(_ share: CKShare) -> Int {
        share.participants.filter { $0.role != .owner && $0.acceptanceStatus == .accepted }.count
    }

    // MARK: - Importing a shared collection

    /// A share link was opened (the scene delegate hands over its metadata).
    func receive(_ metadata: CKShare.Metadata) {
        if importTask != nil {
            queued.append(metadata)
            return
        }
        let title = metadata.share[CKShare.SystemFieldKey.title] as? String ?? String(localized: "分享的合集")
        guard let id = CloudSyncEngine.containerIdentifier else {
            incoming = IncomingImport(title: title, phase: .failed(ShareError.unavailable.localizedDescription))
            return
        }
        guard metadata.containerIdentifier == id else {
            incoming = IncomingImport(title: title, phase: .failed(ShareError.otherApp.localizedDescription))
            return
        }
        guard metadata.participantRole != .owner else {
            incoming = IncomingImport(title: title, phase: .failed(ShareError.ownShare.localizedDescription))
            return
        }
        incoming = IncomingImport(title: title, phase: .joining)
        let container = CKContainer(identifier: id)
        importTask = Task { [weak self] in
            await self?.runImport(metadata, container: container)
            self?.importTask = nil
            self?.startNextQueued()
        }
    }

    /// A share link pasted into the app, for when tapping it did not open the app (some in-app
    /// browsers, WeChat's among them, keep icloud.com links to themselves).
    func receive(link url: URL) {
        guard importTask == nil, incoming?.isRunning != true else { return }
        let title = String(localized: "分享的合集")
        guard let container else {
            incoming = IncomingImport(title: title, phase: .failed(ShareError.unavailable.localizedDescription))
            return
        }
        incoming = IncomingImport(title: title, phase: .joining)
        importTask = Task { [weak self] in
            do {
                let metadata = try await container.shareMetadata(for: url)
                try Task.checkCancellation()
                self?.importTask = nil
                self?.receive(metadata)
            } catch {
                self?.importTask = nil
                let code = (error as? CKError)?.code
                if error is CancellationError || code == .operationCancelled {
                    self?.setPhase(.finished(String(localized: "已取消导入")))
                } else if code == .invalidArguments || code == .unknownItem {
                    // CloudKit cannot read the link, or no share sits behind it any more
                    self?.setPhase(.failed(String(localized: "链接无效，或分享已停止、链接已重置。请向分享者要一个新链接。")))
                } else {
                    self?.setPhase(.failed(Self.message(for: error)))
                }
            }
        }
    }

    /// The iCloud share link in pasted text (a message may wrap it in other words), if there is one.
    nonisolated static func shareLink(in text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let matches = detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
        // A link copied without its scheme is detected as http
        let urls = matches.compactMap(\.url).compactMap { url -> URL? in
            guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
            if parts.scheme?.lowercased() == "http" { parts.scheme = "https" }
            return parts.url
        }
        return urls.first(where: isShareLink)
    }

    /// iCloud share links: icloud.com, or icloud.com.cn for Apple Accounts in mainland China.
    nonisolated static func isShareLink(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased() else { return false }
        return ["icloud.com", "www.icloud.com", "icloud.com.cn", "www.icloud.com.cn"].contains(host)
            && url.path().hasPrefix("/share/")
    }

    func cancelImport() {
        importTask?.cancel()
    }

    /// Closes the finished (or failed) import's sheet.
    func dismissIncoming() {
        guard incoming?.isRunning != true else { return }
        incoming = nil
        startNextQueued()
    }

    private func startNextQueued() {
        guard importTask == nil, incoming?.isRunning != true, !queued.isEmpty, incoming == nil else { return }
        receive(queued.removeFirst())
    }

    private func setPhase(_ phase: IncomingImport.Phase) {
        incoming?.phase = phase
    }

    private func runImport(_ metadata: CKShare.Metadata, container: CKContainer) async {
        let shareID = metadata.share.recordID
        activeShareID = shareID
        defer { activeShareID = nil }
        rememberToLeave(shareID)
        var added = 0, updated = 0, collectionName = incoming?.title ?? ""
        do {
            if metadata.participantStatus != .accepted {
                do {
                    _ = try await container.accept(metadata)
                } catch let error as CKError where [.notAuthenticated, .networkFailure, .networkUnavailable].contains(error.code) {
                    throw error
                } catch {
                    // Most likely the share is full (100 participants) or was reset
                    throw ShareError.joinFailed(Self.message(for: error))
                }
            }
            guard let rootID = metadata.hierarchicalRootRecordID else { throw ShareError.notACollection }
            let database = container.sharedCloudDatabase
            setPhase(.listing)

            // Everything under the collection, without the audio itself
            let records = try await listRecords(in: rootID.zoneID, database: database)
            guard let root = records[rootID], root.recordType == SyncItem.Kind.collection.rawValue,
                  let collectionID = root["collectionID"] as? String,
                  let name = root["name"] as? String else { throw ShareError.notACollection }
            collectionName = name
            incoming?.title = name

            let lessons = decodeLessons(in: records.values, under: rootID)
            guard !lessons.isEmpty else { throw ShareError.empty }
            var audioByLesson: [CKRecord.ID: CKRecord] = [:]
            for record in records.values where record.recordType == SyncItem.Kind.audio.rawValue {
                if let parent = record.parent?.recordID { audioByLesson[parent] = record }
            }

            let grantID = importer.automaticAnalysisGrantID
            let target = library.ensureCollection(id: collectionID, name: name)
            let work = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: work) }

            setPhase(.downloading(done: 0, total: lessons.count))
            for (index, (lesson, lessonRecordID)) in lessons.enumerated() {
                try Task.checkCancellation()
                if let existing = library.lesson(id: lesson.id), existing.audioFilename == lesson.audioFilename,
                   library.hasAudio(lesson.id) {
                    // Imported before (an earlier attempt, or an update): only the lesson text changes
                    if try importer.installImported(lesson, audio: nil, sourceCollectionID: collectionID,
                                                    into: target, grantID: grantID) { added += 1 } else { updated += 1 }
                } else if let audioRecord = audioByLesson[lessonRecordID],
                          audioRecord["filename"] as? String == lesson.audioFilename {
                    let full = try await database.record(for: audioRecord.recordID)
                    guard let asset = (full["audio"] as? CKAsset)?.fileURL else { continue }
                    let staged = work.appendingPathComponent(lesson.audioFilename)
                    try? FileManager.default.removeItem(at: staged)
                    try FileManager.default.copyItem(at: asset, to: staged)
                    if try importer.installImported(lesson, audio: staged, sourceCollectionID: collectionID,
                                                    into: target, grantID: grantID) { added += 1 } else { updated += 1 }
                }
                // A lesson whose audio has not reached iCloud yet is skipped; importing again picks it up
                setPhase(.downloading(done: index + 1, total: lessons.count))
            }
            let skipped = lessons.count - added - updated
            var summary = ImportCoordinator.importSummary(collectionName, added: added, updated: updated)
            if skipped > 0 {
                summary += String(localized: "。另有 \(skipped) 课的音频还没上传完，稍后再打开链接即可补上")
            }
            importer.notice = summary
            setPhase(.finished(summary))
        } catch is CancellationError {
            let summary = added + updated > 0
                ? ImportCoordinator.importSummary(collectionName, added: added, updated: updated)
                : String(localized: "已取消导入")
            setPhase(.finished(summary))
        } catch let error as CKError where error.code == .operationCancelled {
            setPhase(.finished(String(localized: "已取消导入")))
        } catch {
            setPhase(.failed(Self.message(for: error)))
        }
        await leave(shareID, container: container)
    }

    private func listRecords(in zoneID: CKRecordZone.ID, database: CKDatabase) async throws -> [CKRecord.ID: CKRecord] {
        var records: [CKRecord.ID: CKRecord] = [:]
        var token: CKServerChangeToken?
        var more = true
        while more {
            try Task.checkCancellation()
            let page = try await database.recordZoneChanges(inZoneWith: zoneID, since: token,
                                                            desiredKeys: ["collectionID", "name", "lessonID", "payload", "filename"])
            for (id, result) in page.modificationResultsByID {
                if case .success(let modification) = result { records[id] = modification.record }
            }
            token = page.changeToken
            more = page.moreComing
        }
        return records
    }

    /// The collection's lessons in study order, each with its record ID. A lesson is taken only if it
    /// passes the same checks as one from a course pack, since it comes from someone else.
    private func decodeLessons(in records: some Sequence<CKRecord>, under rootID: CKRecord.ID) -> [(Lesson, CKRecord.ID)] {
        var lessons: [(Lesson, CKRecord.ID)] = []
        for record in records where record.recordType == SyncItem.Kind.lesson.rawValue && record.parent?.recordID == rootID {
            guard let url = (record["payload"] as? CKAsset)?.fileURL,
                  let data = try? Data(contentsOf: url),
                  let lesson = try? JSONDecoder().decode(Lesson.self, from: data),
                  lesson.id == record["lessonID"] as? String,
                  CoursePack.isSafeComponent(lesson.id),
                  CoursePack.isAudioName(lesson.audioFilename) else { continue }
            lessons.append((lesson, record.recordID))
        }
        return lessons.sorted { $0.0.order < $1.0.order }
    }

    #if DEBUG
    /// Shows the import sheet in one phase, for layout checks in the simulator (no CloudKit involved).
    func previewIncoming(_ phase: String) {
        let summary = ImportCoordinator.importSummary("New Concept English 2", added: 12, updated: 0)
        let value: IncomingImport.Phase = switch phase {
        case "joining": .joining
        case "listing": .listing
        case "finished": .finished(summary)
        case "failed": .failed(ShareError.joinFailed(String(localized: "分享已停止或链接已重置")).localizedDescription)
        default: .downloading(done: 5, total: 12)
        }
        incoming = IncomingImport(title: "New Concept English 2", phase: value)
    }
    #endif

    // MARK: - Leaving shares

    /// Leaves shares an earlier import could not leave (closed mid-import, or offline).
    func leaveRemainingShares() async {
        guard let container else { return }
        for shareID in sharesToLeave() where shareID != activeShareID {
            await leave(shareID, container: container)
        }
    }

    private func leave(_ shareID: CKRecord.ID, container: CKContainer) async {
        do {
            // A participant deleting the share leaves it; the share stays for everyone else
            _ = try await container.sharedCloudDatabase.deleteRecord(withID: shareID)
            forgetToLeave(shareID)
        } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
            forgetToLeave(shareID)
        } catch {
            // Kept; tried again on the next launch
        }
    }

    private func sharesToLeave() -> [CKRecord.ID] {
        let stored = UserDefaults.standard.array(forKey: Self.toLeaveKey) as? [[String]] ?? []
        return stored.compactMap { parts in
            guard parts.count == 3 else { return nil }
            return CKRecord.ID(recordName: parts[0], zoneID: CKRecordZone.ID(zoneName: parts[1], ownerName: parts[2]))
        }
    }

    private func storeSharesToLeave(_ ids: [CKRecord.ID]) {
        UserDefaults.standard.set(ids.map { [$0.recordName, $0.zoneID.zoneName, $0.zoneID.ownerName] }, forKey: Self.toLeaveKey)
    }

    private func rememberToLeave(_ shareID: CKRecord.ID) {
        var ids = sharesToLeave()
        guard !ids.contains(shareID) else { return }
        ids.append(shareID)
        storeSharesToLeave(ids)
    }

    private func forgetToLeave(_ shareID: CKRecord.ID) {
        storeSharesToLeave(sharesToLeave().filter { $0 != shareID })
    }

    static func message(for error: Error) -> String {
        guard let error = error as? CKError else { return error.localizedDescription }
        switch error.code {
        case .notAuthenticated: return String(localized: "请先在系统设置中登录 iCloud")
        case .networkFailure, .networkUnavailable: return String(localized: "网络不可用，请联网后再试")
        case .quotaExceeded: return String(localized: "iCloud 储存空间已满")
        case .unknownItem, .zoneNotFound: return String(localized: "分享已停止或链接已重置")
        default: return error.localizedDescription
        }
    }
}

/// Hands share links the system opened over to the app. The scene delegate may receive one before
/// the SwiftUI app has wired up its handler, so early links wait here.
@MainActor
final class ShareInvitationInbox {
    static let shared = ShareInvitationInbox()

    private var waiting: [CKShare.Metadata] = []

    var handler: ((CKShare.Metadata) -> Void)? {
        didSet {
            guard let handler else { return }
            let pending = waiting
            waiting = []
            pending.forEach(handler)
        }
    }

    func receive(_ metadata: CKShare.Metadata) {
        if let handler { handler(metadata) } else { waiting.append(metadata) }
    }
}
