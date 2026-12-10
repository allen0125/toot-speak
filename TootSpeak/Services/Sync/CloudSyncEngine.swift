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
        case .audioSaved(let id): save(.audio(id))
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
            record["lessonID"] = lesson.id
            record["collectionID"] = lesson.collectionID
            record["payload"] = CKAsset(fileURL: file)
            return record
        case .audio:
            guard let lesson = library.lessons.first(where: { SyncItem.key($0.id) == key }),
                  library.hasAudio(lesson.id) else { return nil }
            let url = library.audioURL(for: lesson)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let record = metadata.record(for: .audio(lesson.id))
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
        case .didFetchRecordZoneChanges(let fetched):
            if let error = fetched.error, error.code != .zoneNotFound {
                status = .failed(Self.message(for: error))
            }
        case .willFetchChanges, .willSendChanges:
            if status != .noAccount && status != .restricted { status = .syncing }
        case .didFetchChanges, .didSendChanges:
            if case .failed = status { break }
            if status == .noAccount || status == .restricted { break }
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

// MARK: - CKSyncEngineDelegate

extension CloudSyncEngine: CKSyncEngineDelegate {
    nonisolated func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        await handle(event, from: syncEngine)
    }

    nonisolated func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext,
                                               syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let pending = syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
        guard !pending.isEmpty else { return nil }
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { recordID in
            await self.recordToSend(recordID, removingIfGoneFrom: syncEngine)
        }
    }

    private func recordToSend(_ recordID: CKRecord.ID, removingIfGoneFrom syncEngine: CKSyncEngine) -> CKRecord? {
        guard syncEngine === engine else { return nil }
        if let record = recordToSend(recordID) { return record }
        // Nothing left to upload for it (deleted, or audio not downloaded here)
        syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID)])
        return nil
    }
}
