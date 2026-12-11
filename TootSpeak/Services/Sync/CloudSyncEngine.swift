import CloudKit
import Foundation
import Observation
import UIKit

/// Keeps the library, study records, vocabulary and appearance settings in step across the learner's
/// devices through their private iCloud database (`CKSyncEngine`, record layout in `SyncItem`).
///
/// Conflicts: progress, vocabulary and daily logs are merged (see the models' `merged` / `union`);
/// each device writes only its own daily logs, which are added up for display. For collections,
/// lessons, audio and settings the change waiting on this device wins over what arrives, except that
/// a device uploading for the first time takes the settings and audio already in iCloud.
///
/// Builds without the iCloud entitlement have no container in Info.plist (`TootSpeakCloudContainer`,
/// see Config/Shared.xcconfig): sync is then unavailable and CloudKit is never touched.
@MainActor
@Observable
final class CloudSyncEngine {
    enum Status: Equatable {
        case off
        case checkingAccount
        case noAccount
        case restricted
        case syncing
        /// Uploading in batches; this many changes are still to go
        case uploading(Int)
        /// Changes still waiting to upload (offline, or the last attempt failed)
        case waiting(Int)
        case upToDate
        case failed(String)
    }

    static let containerIdentifier: String? = {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "TootSpeakCloudContainer") as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed.contains("$(") ? nil : trimmed
    }()

    /// This build can use iCloud
    var isAvailable: Bool { Self.containerIdentifier != nil }

    /// The learner's switch in Settings (on by default)
    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            if isEnabled {
                notice = nil
                start()
            } else {
                stop()
            }
        }
    }

    private(set) var status: Status = .off
    private(set) var lastSyncDate: Date?
    /// Something the learner should know about that turned sync off
    private(set) var notice: String?

    private static let enabledKey = "nceflow.iCloudSync.enabled.v1"
    private static let lastSyncKey = "nceflow.iCloudSync.lastSync.v1"

    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private let activity: StudyActivityStore
    @ObservationIgnored private let metadata: SyncMetadata
    @ObservationIgnored private var engine: CKSyncEngine?
    @ObservationIgnored private var container: CKContainer?
    /// Records whose parent was missing in iCloud once (its save is retried after the parent's)
    @ObservationIgnored private var parentRetried: Set<String> = []
    /// Records saved without a parent because the parent kept failing
    @ObservationIgnored private var skipParent: Set<String> = []
    /// Fetches and sends under way (they overlap: a manual sync can run beside a scheduled one)
    @ObservationIgnored private var activeSyncs = 0

    /// Limits for one upload request. Small records go first and audio goes a few files at a time, so
    /// each request is saved as it finishes; a library's audio in one request (hundreds of megabytes)
    /// would start over from nothing whenever the app is suspended.
    private static let batchRecordLimit = 100
    private static let batchByteLimit = 20 * 1024 * 1024

    init(library: LibraryStore, activity: StudyActivityStore) {
        self.library = library
        self.activity = activity
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.metadata = SyncMetadata(directory: support.appendingPathComponent("Sync", isDirectory: true))
        let defaults = UserDefaults.standard
        self.isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        self.lastSyncDate = defaults.object(forKey: Self.lastSyncKey) as? Date

        library.onLocalChange = { [weak self] change in self?.libraryChanged(change) }
        activity.onLocalChange = { [weak self] change in self?.studyChanged(change) }
        if isEnabled { start() }
    }

    // MARK: - Lifecycle

    private func start() {
        guard engine == nil, isEnabled, let id = Self.containerIdentifier else { return }
        let container = CKContainer(identifier: id)
        self.container = container
        let saved = metadata.loadState()
        metadata.clearOutbox()
        let configuration = CKSyncEngine.Configuration(database: container.privateCloudDatabase,
                                                       stateSerialization: saved, delegate: self)
        engine = CKSyncEngine(configuration)
        if saved == nil { queueEverything() }
        UIApplication.shared.registerForRemoteNotifications()
        refreshAccountStatus()
    }

    private func stop() {
        let old = engine
        engine = nil
        container = nil
        Task { await old?.cancelOperations() }
        activeSyncs = 0
        metadata.reset()
        status = .off
    }

    /// Pulls changes now (the app came to the foreground); uploads go out on their own.
    func syncNow() {
        guard let engine else { return }
        refreshAccountStatus()
        Task {
            try? await engine.fetchChanges()
            try? await engine.sendChanges()
        }
    }

    private func refreshAccountStatus() {
        guard let container else { return }
        if status == .off { status = .checkingAccount }
        Task {
            let account = try? await container.accountStatus()
            guard self.container === container else { return }
            switch account {
            case .available:
                if status == .checkingAccount || status == .noAccount || status == .restricted { updateIdleStatus() }
            case .noAccount: status = .noAccount
            case .restricted: status = .restricted
            case .temporarilyUnavailable: status = .failed(String(localized: "iCloud 暂时不可用，请在系统设置中确认 Apple 账户"))
            default: status = .failed(String(localized: "无法确认 iCloud 账户状态"))
            }
        }
    }

    private func updateIdleStatus() {
        guard let engine else { status = .off; return }
        let pending = engine.state.pendingRecordZoneChanges.count
        if pending == 0 {
            status = .upToDate
            lastSyncDate = Date()
            UserDefaults.standard.set(lastSyncDate, forKey: Self.lastSyncKey)
        } else {
            status = .waiting(pending)
        }
    }

    // MARK: - Local changes

    private func libraryChanged(_ change: LibrarySyncChange) {
        switch change {
        case .collectionSaved(let id): save(.collection(id))
        case .collectionDeleted(let id): delete(.collection(id))
        case .lessonSaved(let id): save(.lesson(id))
        case .audioSaved(let id):
            metadata.clearParentOnly(SyncItem.audio(id).recordName)
            save(.audio(id))
        case .lessonDeleted(let id):
            delete(.lesson(id))
            delete(.audio(id))
        }
    }

    private func studyChanged(_ change: StudySyncChange) {
        switch change {
        case .progress(let id): save(.progress(id))
        case .vocabularySaved(let id): save(.vocabulary(id))
        case .vocabularyDeleted(let id): delete(.vocabulary(id))
        case .dayLog(let date): save(.dayLog(device: activity.deviceID, date: date))
        case .settings: save(.settings)
        }
    }

    private func save(_ item: SyncItem) {
        guard let engine else { return }
        engine.state.remove(pendingRecordZoneChanges: [.deleteRecord(item.recordID)])
        engine.state.add(pendingRecordZoneChanges: [.saveRecord(item.recordID)])
    }

    private func delete(_ item: SyncItem) {
        guard let engine else { return }
        engine.state.remove(pendingRecordZoneChanges: [.saveRecord(item.recordID)])
        engine.state.add(pendingRecordZoneChanges: [.deleteRecord(item.recordID)])
    }

    /// First upload from this device (or to a new account): everything, small records before audio.
    private func queueEverything() {
        guard let engine else { return }
        engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: SyncItem.zoneID))])
        var items: [SyncItem] = [.settings]
        items += library.collections.filter { $0.isPlaceholder != true }.map { .collection($0.id) }
        items += library.lessons.map { .lesson($0.id) }
        items += activity.progressByLesson.keys.sorted().map { .progress($0) }
        items += activity.vocabulary.map { .vocabulary($0.id) }
        items += activity.ownDailyLogs.keys.sorted().map { .dayLog(device: activity.deviceID, date: $0) }
        items += library.lessons.filter { library.hasAudio($0.id) }.map { .audio($0.id) }
        engine.state.add(pendingRecordZoneChanges: items.map { .saveRecord($0.recordID) })
    }

    private func isPending(_ recordID: CKRecord.ID) -> Bool {
        guard let pending = engine?.state.pendingRecordZoneChanges else { return false }
        return pending.contains(.saveRecord(recordID)) || pending.contains(.deleteRecord(recordID))
    }

    // MARK: - Building records to upload

    private func recordToSend(_ recordID: CKRecord.ID) -> CKRecord? {
        guard let (kind, key) = SyncItem.parse(recordID.recordName) else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        switch kind {
        case .collection:
            guard let c = library.collections.first(where: { SyncItem.key($0.id) == key }), c.isPlaceholder != true else { return nil }
            let record = metadata.record(for: .collection(c.id))
            record["collectionID"] = c.id
            record["name"] = c.name
            record["createdAt"] = c.createdAt
            return record
        case .lesson:
            guard let lesson = library.lessons.first(where: { SyncItem.key($0.id) == key }),
                  let data = try? encoder.encode(lesson) else { return nil }
            let file = metadata.outboxFile(for: recordID.recordName)
            guard (try? data.write(to: file, options: .atomic)) != nil else { return nil }
            let record = metadata.record(for: .lesson(lesson.id))
            if !skipParent.contains(recordID.recordName) {
                record.parent = collectionReference(lesson.collectionID)
            }
            record["lessonID"] = lesson.id
            record["collectionID"] = lesson.collectionID
            record["payload"] = CKAsset(fileURL: file)
            return record
        case .audio:
            guard let lesson = library.lessons.first(where: { SyncItem.key($0.id) == key }) else { return nil }
            let record = metadata.record(for: .audio(lesson.id))
            if !skipParent.contains(recordID.recordName) {
                record.parent = CKRecord.Reference(recordID: SyncItem.lesson(lesson.id).recordID, action: .none)
            }
            // Already in iCloud and only gaining its parent: leave the audio asset alone
            if metadata.isParentOnly(recordID.recordName) && metadata.hasServerCopy(recordID.recordName) {
                return record
            }
            let url = library.audioURL(for: lesson)
            guard library.hasAudio(lesson.id), FileManager.default.fileExists(atPath: url.path) else { return nil }
            record["lessonID"] = lesson.id
            record["filename"] = lesson.audioFilename
            record["audio"] = CKAsset(fileURL: url)
            return record
        case .progress:
            guard let progress = activity.progressByLesson.values.first(where: { SyncItem.key($0.lessonID) == key }),
                  let data = try? encoder.encode(progress) else { return nil }
            let record = metadata.record(for: .progress(progress.lessonID))
            record["lessonID"] = progress.lessonID
            record["payload"] = data
            return record
        case .vocabulary:
            guard let item = activity.vocabulary.first(where: { SyncItem.key($0.id) == key }),
                  let data = try? encoder.encode(item) else { return nil }
            let record = metadata.record(for: .vocabulary(item.id))
            record["payload"] = data
            return record
        case .dayLog:
            let parts = key.split(separator: ".", maxSplits: 1).map(String.init)
            guard parts.count == 2, parts[0] == SyncItem.key(activity.deviceID),
                  let log = activity.ownDailyLogs[parts[1]], let data = try? encoder.encode(log) else { return nil }
            let record = metadata.record(for: .dayLog(device: activity.deviceID, date: log.dateKey))
            record["deviceID"] = activity.deviceID
            record["date"] = log.dateKey
            record["payload"] = data
            return record
        case .settings:
            let record = metadata.record(for: .settings)
            record["theme"] = activity.selectedTheme.rawValue
            record["glassFrost"] = activity.glassFrostIntensity
            record["dailyGoalMinutes"] = activity.dailyGoalMinutes
            return record
        }
    }

    // MARK: - Events

    private func handle(_ event: CKSyncEngine.Event, from syncEngine: CKSyncEngine) {
        guard syncEngine === engine else { return }
        switch event {
        case .stateUpdate(let update):
            metadata.saveState(update.stateSerialization)
        case .accountChange(let change):
            handleAccountChange(change)
        case .fetchedDatabaseChanges(let changes):
            for deletion in changes.deletions where deletion.zoneID == SyncItem.zoneID {
                zoneWasDeleted(deletion.reason)
            }
        case .fetchedRecordZoneChanges(let changes):
            applyFetched(changes)
        case .sentDatabaseChanges(let sent):
            if let failure = sent.failedZoneSaves.first {
                status = .failed(Self.message(for: failure.error))
            }
        case .sentRecordZoneChanges(let sent):
            handleSent(sent)
            if !status.isBlocking {
                let pending = syncEngine.state.pendingRecordZoneChanges.count
                if pending > 0 { status = .uploading(pending) }
            }
        case .didFetchRecordZoneChanges(let fetched):
            if let error = fetched.error, error.code != .zoneNotFound {
                status = .failed(Self.message(for: error))
            }
        case .willFetchChanges, .willSendChanges:
            activeSyncs += 1
            if status != .noAccount, status != .restricted, !status.isUploading { status = .syncing }
        case .didFetchChanges, .didSendChanges:
            activeSyncs = max(0, activeSyncs - 1)
            // Another fetch or send is still running: its own end settles the status
            guard activeSyncs == 0, !status.isBlocking else { break }
            updateIdleStatus()
        default:
            break
        }
        metadata.flush()
    }

    private func handleAccountChange(_ change: CKSyncEngine.Event.AccountChange) {
        switch change.changeType {
        case .signIn:
            metadata.forgetRecords()
            queueEverything()
            refreshAccountStatus()
        case .switchAccounts:
            // This device's data stays; it is uploaded to the new account
            metadata.forgetRecords()
            queueEverything()
            refreshAccountStatus()
        case .signOut:
            metadata.forgetRecords()
            status = .noAccount
        @unknown default:
            break
        }
    }

    private func zoneWasDeleted(_ reason: CKDatabase.DatabaseChange.Deletion.Reason) {
        metadata.forgetRecords()
        switch reason {
        case .encryptedDataReset:
            // The account's encrypted data was reset: upload this device's copy again
            queueEverything()
        default:
            // The learner removed the app's data from iCloud: keep everything here, stop syncing
            isEnabled = false
            notice = String(localized: "iCloud 中的同步数据已被删除，已关闭 iCloud 同步。本机的课程和记录都还在。")
        }
    }

    // MARK: - Applying fetched changes

    private func applyFetched(_ changes: CKSyncEngine.Event.FetchedRecordZoneChanges) {
        // Collections before their lessons, lessons before their audio
        let order: [SyncItem.Kind] = [.collection, .lesson, .audio, .progress, .vocabulary, .dayLog, .settings]
        let records = changes.modifications.map(\.record).sorted { a, b in
            let ka = SyncItem.parse(a.recordID.recordName).flatMap { order.firstIndex(of: $0.kind) } ?? order.count
            let kb = SyncItem.parse(b.recordID.recordName).flatMap { order.firstIndex(of: $0.kind) } ?? order.count
            return ka < kb
        }
        for record in records {
            metadata.remember(record)
            apply(record, skippingPendingLocalChange: true)
        }
        for deletion in changes.deletions {
            metadata.forget(deletion.recordID.recordName)
            applyDeletion(deletion.recordID)
        }
    }

    /// Applies one record from iCloud. Records that merge (progress, vocabulary, daily logs) are queued
    /// again when this device holds more than the server copy.
    private func apply(_ record: CKRecord, skippingPendingLocalChange: Bool) {
        guard let (kind, _) = SyncItem.parse(record.recordID.recordName) else { return }
        let localWins = skippingPendingLocalChange && isPending(record.recordID)
        let decoder = JSONDecoder()
        switch kind {
        case .collection:
            guard !localWins, let id = record["collectionID"] as? String, let name = record["name"] as? String else { return }
            library.applyRemote(LessonCollection(id: id, name: name, createdAt: record["createdAt"] as? Date ?? Date()))
        case .lesson:
            guard !localWins, let url = (record["payload"] as? CKAsset)?.fileURL,
                  let data = try? Data(contentsOf: url),
                  let lesson = try? decoder.decode(Lesson.self, from: data) else { return }
            library.applyRemote(lesson)
        case .audio:
            guard !localWins, let lessonID = record["lessonID"] as? String, let filename = record["filename"] as? String,
                  let url = (record["audio"] as? CKAsset)?.fileURL else { return }
            library.applyRemoteAudio(lessonID: lessonID, filename: filename, from: url)
        case .progress:
            guard let data = record["payload"] as? Data,
                  let progress = try? decoder.decode(LessonProgress.self, from: data) else { return }
            if activity.applyRemoteProgress(progress) { save(.progress(progress.lessonID)) }
        case .vocabulary:
            guard let data = record["payload"] as? Data,
                  let item = try? decoder.decode(VocabularyItem.self, from: data) else { return }
            // A word removed here and not yet deleted in iCloud stays removed
            if let engine, engine.state.pendingRecordZoneChanges.contains(.deleteRecord(record.recordID)) { return }
            if activity.applyRemoteVocabulary(item) { save(.vocabulary(item.id)) }
        case .dayLog:
            guard let device = record["deviceID"] as? String, let data = record["payload"] as? Data,
                  let log = try? decoder.decode(DailyActivityLog.self, from: data) else { return }
            if activity.applyRemoteDayLog(log, device: device) { save(.dayLog(device: device, date: log.dateKey)) }
        case .settings:
            guard !localWins else { return }
            activity.applyRemoteSettings(theme: record["theme"] as? String,
                                         frost: record["glassFrost"] as? Double,
                                         goal: record["dailyGoalMinutes"] as? Int)
        }
    }

    private func applyDeletion(_ recordID: CKRecord.ID) {
        guard let (kind, key) = SyncItem.parse(recordID.recordName) else { return }
        // Edited here after it was deleted elsewhere: the local copy is uploaded again
        if let engine, engine.state.pendingRecordZoneChanges.contains(.saveRecord(recordID)) { return }
        switch kind {
        case .collection:
            if let c = library.collections.first(where: { SyncItem.key($0.id) == key }) {
                library.applyRemoteCollectionDeletion(c.id)
            }
        case .lesson:
            if let lesson = library.lessons.first(where: { SyncItem.key($0.id) == key }) {
                library.applyRemoteLessonDeletion(lesson.id)
            }
        case .progress:
            if let id = activity.progressByLesson.keys.first(where: { SyncItem.key($0) == key }) {
                activity.applyRemoteProgressDeletion(id)
            }
        case .vocabulary:
            activity.applyRemoteVocabularyDeletion(recordKey: key)
        case .dayLog:
            let parts = key.split(separator: ".", maxSplits: 1).map(String.init)
            if parts.count == 2 { activity.applyRemoteDayLogDeletion(deviceKey: parts[0], dateKey: parts[1]) }
        case .audio, .settings:
            break
        }
    }

    // MARK: - Upload results

    private func handleSent(_ sent: CKSyncEngine.Event.SentRecordZoneChanges) {
        guard let engine else { return }
        for record in sent.savedRecords {
            metadata.remember(record)
            metadata.clearParentOnly(record.recordID.recordName)
            parentRetried.remove(record.recordID.recordName)
            try? FileManager.default.removeItem(at: metadata.outboxFile(for: record.recordID.recordName))
        }
        for recordID in sent.deletedRecordIDs {
            metadata.forget(recordID.recordName)
        }
        var retry: [CKSyncEngine.PendingRecordZoneChange] = []
        for failure in sent.failedRecordSaves {
            let recordID = failure.record.recordID
            try? FileManager.default.removeItem(at: metadata.outboxFile(for: recordID.recordName))
            let kind = SyncItem.parse(recordID.recordName)?.kind
            switch failure.error.code {
            case .serverRecordChanged:
                guard let server = failure.error.serverRecord else { break }
                let firstUpload = failure.record.recordChangeTag == nil
                metadata.remember(server)
                switch kind {
                case .progress, .vocabulary, .dayLog:
                    apply(server, skippingPendingLocalChange: false)
                    retry.append(.saveRecord(recordID))
                case .settings, .audio:
                    // A device joining takes the settings already in iCloud, and never re-uploads audio iCloud already has
                    if firstUpload {
                        if kind == .settings { apply(server, skippingPendingLocalChange: false) }
                    } else {
                        retry.append(.saveRecord(recordID))
                    }
                default:
                    retry.append(.saveRecord(recordID))
                }
            case .zoneNotFound:
                engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: SyncItem.zoneID))])
                metadata.forget(recordID.recordName)
                retry.append(.saveRecord(recordID))
            case .referenceViolation:
                // Its parent is not in iCloud (yet): send the parent first. If that does not help,
                // send this record without a parent rather than never.
                let name = recordID.recordName
                if parentRetried.insert(name).inserted, let parent = parentItem(of: recordID) {
                    retry.append(.saveRecord(parent.recordID))
                } else {
                    skipParent.insert(name)
                }
                retry.append(.saveRecord(recordID))
            case .unknownItem:
                // Deleted in iCloud since this device last saw it
                metadata.forget(recordID.recordName)
                if kind != .collection && kind != .lesson && kind != .audio {
                    retry.append(.saveRecord(recordID))
                }
            case .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable, .requestRateLimited,
                 .notAuthenticated, .accountTemporarilyUnavailable, .operationCancelled:
                break // CKSyncEngine retries these itself
            default:
                status = .failed(Self.message(for: failure.error))
                print("iCloud sync could not save \(recordID.recordName): \(failure.error)")
            }
        }
        for (recordID, error) in sent.failedRecordDeletes where error.code != .unknownItem {
            print("iCloud sync could not delete \(recordID.recordName): \(error)")
        }
        if !retry.isEmpty { engine.state.add(pendingRecordZoneChanges: retry) }
    }

    /// The collection record a lesson belongs under, unless the collection stays on this device.
    private func collectionReference(_ collectionID: String) -> CKRecord.Reference? {
        guard let collection = library.collection(id: collectionID), collection.isPlaceholder != true else { return nil }
        return CKRecord.Reference(recordID: SyncItem.collection(collectionID).recordID, action: .none)
    }

    private func parentItem(of recordID: CKRecord.ID) -> SyncItem? {
        guard let (kind, key) = SyncItem.parse(recordID.recordName),
              let lesson = library.lessons.first(where: { SyncItem.key($0.id) == key }) else { return nil }
        switch kind {
        case .lesson: return collectionReference(lesson.collectionID) == nil ? nil : .collection(lesson.collectionID)
        case .audio: return .lesson(lesson.id)
        default: return nil
        }
    }

    // MARK: - Sharing support (CourseShareCenter)

    enum SharingError: LocalizedError {
        case syncOff
        case noAccount
        case placeholder
        case empty
        case notUploaded

        var errorDescription: String? {
            switch self {
            case .syncOff: return String(localized: "请先在设置中打开 iCloud 同步：链接分享的是已同步到 iCloud 的课程")
            case .noAccount: return String(localized: "请先在系统设置中登录 iCloud")
            case .placeholder: return String(localized: "这个合集还在等待从 iCloud 同步，暂时不能分享")
            case .empty: return String(localized: "合集里还没有课程")
            case .notUploaded: return String(localized: "合集还没有上传到 iCloud，请联网后稍后再试")
            }
        }
    }

    /// The private database, while sync runs.
    var privateDatabase: CKDatabase? {
        engine == nil ? nil : container?.privateCloudDatabase
    }

    /// Readies a collection for its first share: every lesson and audio record gets its parent reference
    /// (audio already in iCloud is not uploaded again), and the collection and lesson records are sent now.
    /// Returns how many of the collection's records are still waiting to upload, such as new audio.
    func prepareCollectionForSharing(_ collectionID: String) async throws -> Int {
        guard let engine else { throw SharingError.syncOff }
        if status == .noAccount || status == .restricted { throw SharingError.noAccount }
        guard let collection = library.collection(id: collectionID) else { throw SharingError.empty }
        guard collection.isPlaceholder != true else { throw SharingError.placeholder }
        let lessons = library.lessons(in: collectionID)
        guard !lessons.isEmpty else { throw SharingError.empty }

        let collectionItem = SyncItem.collection(collectionID)
        var scope: Set<CKRecord.ID> = [collectionItem.recordID]
        if !metadata.hasServerCopy(collectionItem.recordName) { save(collectionItem) }
        for lesson in lessons {
            let lessonItem = SyncItem.lesson(lesson.id)
            save(lessonItem)
            scope.insert(lessonItem.recordID)
            let audio = SyncItem.audio(lesson.id)
            if metadata.hasServerCopy(audio.recordName) && !isPending(audio.recordID) {
                metadata.markParentOnly(audio.recordName)
                save(audio)
                scope.insert(audio.recordID)
            }
        }
        metadata.flush()
        try await engine.sendChanges(CKSyncEngine.SendChangesOptions(scope: .recordIDs(Array(scope))))
        guard metadata.hasServerCopy(collectionItem.recordName) else { throw SharingError.notUploaded }
        return pendingUploads(in: collectionID)
    }

    /// The collection's records not in iCloud yet.
    func pendingUploads(in collectionID: String) -> Int {
        guard let engine else { return 0 }
        var ids: Set<CKRecord.ID> = [SyncItem.collection(collectionID).recordID]
        for lesson in library.lessons(in: collectionID) {
            ids.insert(SyncItem.lesson(lesson.id).recordID)
            ids.insert(SyncItem.audio(lesson.id).recordID)
        }
        return engine.state.pendingRecordZoneChanges.filter {
            if case .saveRecord(let id) = $0 { return ids.contains(id) }
            return false
        }.count
    }

    /// Keeps the change tag of a record saved outside the engine (the collection record a share is attached to).
    func rememberServerRecord(_ record: CKRecord) {
        metadata.remember(record)
        metadata.flush()
    }

    private static func message(for error: CKError) -> String {
        switch error.code {
        case .quotaExceeded: return String(localized: "iCloud 储存空间已满，新的更改暂未上传")
        case .notAuthenticated: return String(localized: "请在系统设置中登录 iCloud")
        case .networkFailure, .networkUnavailable: return String(localized: "网络不可用，恢复后会继续同步")
        case .badContainer, .missingEntitlement: return String(localized: "这个版本没有开通 iCloud 容器")
        default: return error.localizedDescription
        }
    }
}

extension CloudSyncEngine.Status {
    /// A state that keeps its message until the next sync attempt
    var isBlocking: Bool {
        switch self {
        case .noAccount, .restricted, .failed: true
        default: false
        }
    }

    var isUploading: Bool {
        if case .uploading = self { true } else { false }
    }
}

// MARK: - CKSyncEngineDelegate

extension CloudSyncEngine: CKSyncEngineDelegate {
    nonisolated func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        await handle(event, from: syncEngine)
    }

    nonisolated func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext,
                                               syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let pending = syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
        guard !pending.isEmpty else { return nil }
        return await nextBatch(from: pending, for: syncEngine)
    }

    /// Deletions, then small records (collections before their lessons), then audio, within
    /// `batchRecordLimit` records and `batchByteLimit` bytes of assets (at least one record).
    private func nextBatch(from pending: [CKSyncEngine.PendingRecordZoneChange],
                           for syncEngine: CKSyncEngine) -> CKSyncEngine.RecordZoneChangeBatch? {
        guard syncEngine === engine else { return nil }
        var deletions: [CKRecord.ID] = []
        var saves: [CKRecord.ID] = []
        for change in pending {
            switch change {
            case .saveRecord(let id): saves.append(id)
            case .deleteRecord(let id): deletions.append(id)
            @unknown default: break
            }
        }
        deletions = Array(deletions.prefix(Self.batchRecordLimit))
        saves.sort { a, b in
            let (ra, rb) = (Self.uploadRank(a), Self.uploadRank(b))
            return ra != rb ? ra < rb : a.recordName < b.recordName
        }
        var records: [CKRecord] = []
        var bytes = 0
        for recordID in saves where deletions.count + records.count < Self.batchRecordLimit {
            guard let record = recordToSend(recordID) else {
                // Nothing left to upload for it (deleted, or audio not downloaded here)
                syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID)])
                continue
            }
            let size = Self.assetBytes(of: record)
            if !records.isEmpty && bytes + size > Self.batchByteLimit { break }
            records.append(record)
            bytes += size
        }
        guard !records.isEmpty || !deletions.isEmpty else { return nil }
        return CKSyncEngine.RecordZoneChangeBatch(recordsToSave: records, recordIDsToDelete: deletions)
    }

    private static func uploadRank(_ recordID: CKRecord.ID) -> Int {
        switch SyncItem.parse(recordID.recordName)?.kind {
        case .settings: 0
        case .collection: 1
        case .lesson: 2
        case .progress, .vocabulary, .dayLog: 3
        case .audio: 4
        case nil: 5
        }
    }

    private static func assetBytes(of record: CKRecord) -> Int {
        record.allKeys().reduce(0) { total, key in
            guard let url = (record[key] as? CKAsset)?.fileURL,
                  let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return total }
            return total + size
        }
    }
}
