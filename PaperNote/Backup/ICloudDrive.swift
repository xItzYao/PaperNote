import Foundation

/// 備份到 iCloud 雲碟
final class ICloudDrive: CloudService {
    static let id = "icloud"
    private static let enabledKey = "backup.icloud.enabled"
    /// 連結時登入的 iCloud 帳號
    private static let accountKey = "backup.icloud.account"

    private let system: ICloudSystem
    private let defaults: UserDefaults
    let storage: CloudStorage

    init(system: ICloudSystem = .live, defaults: UserDefaults = .standard) {
        self.system = system
        self.defaults = defaults
        storage = ICloudStorage(system: system)
    }

    var id: String { Self.id }
    let name = "iCloud"
    var note: String? { L("備份先放進這台 iPad 的 iCloud 雲碟，再由系統在背景上傳。在「檔案」App 的「iCloud 雲碟 → PaperNote」看得到。") }

    /// 換了 iCloud 帳號就當作沒連結，不會自己把筆記傳到別人的 iCloud
    var isConnected: Bool { defaults.bool(forKey: Self.enabledKey) && isSameAccount }

    private var isSameAccount: Bool {
        guard let now = system.account(), let data = defaults.data(forKey: Self.accountKey),
              let saved = try? NSKeyedUnarchiver(forReadingFrom: data) else { return false }
        saved.requiresSecureCoding = false
        return now.isEqual(saved.decodeObject(forKey: NSKeyedArchiveRootObjectKey))
    }

    @MainActor func connect() async throws -> Bool {
        let system = self.system
        guard let account = system.account(), await Task.detached(operation: { system.documents() }).value != nil else {
            throw BackupError.iCloudUnavailable
        }
        let same = isSameAccount
        defaults.set(try NSKeyedArchiver.archivedData(withRootObject: account, requiringSecureCoding: false), forKey: Self.accountKey)
        defaults.set(true, forKey: Self.enabledKey)
        return same
    }

    func disconnect() { defaults.set(false, forKey: Self.enabledKey) }
}

/// 檔案放在 App 自己的 iCloud 資料夾，裡面的樣子和 Google Drive 的備份一樣（PaperNoteBackup/…）。
/// 放進去之後由系統在背景上傳；上傳好的筆記本不在這台多留一份（本來就在 App 裡了），還原時再下載。
/// 檔案的 id 是從那個資料夾算起的路徑
actor ICloudStorage: CloudStorage {
    private static let manifestID = BackupManager.rootFolderName + "/" + BackupManifest.fileName

    private let system: ICloudSystem
    private var documents: URL?
    /// iCloud 上有的備份檔案（id）
    private var known: Set<String> = []

    init(system: ICloudSystem) { self.system = system }

    func prepare(for work: CloudWork) async throws {
        let system = self.system
        guard let dir = try await Self.blocking({ system.documents() }) else { throw BackupError.iCloudUnavailable }
        documents = dir
        if work != .firstBackup {
            // 換 iPad 時，雲端的檔案是陸續出現的：還原要等列完，不然只會還原到一部分
            try await list(settled: work == .restore)
            if try fileExists(Self.manifestID) { return }
        }
        // 第一次，或找不到備份清單：可能是真的沒有，也可能是這台還不知道雲端有什麼
        do {
            try await waitForFirstSync()
        } catch BackupError.iCloudFull where work == .restore {
            // 空間不足是 iCloud 回報的，代表已經連上了。還原只讀不寫，滿了也要能還原
        }
        try await list(settled: true)
    }

    private func list(settled: Bool) async throws {
        // 問不到的時候不能當成雲端沒有東西
        guard let files = await system.files(settled) else { throw BackupError.iCloudBusy }
        known = Set(files.compactMap(Self.id))
    }

    /// 確定這台已經和 iCloud 同步過。剛裝好 App 時還不知道雲端有哪些檔案，這時候寫同名的檔案會直接蓋掉雲端那份。
    /// 做法：放一個小檔案，它傳上去了就代表連上了，雲端有什麼也都知道了。放在 Documents 外面，使用者不會看到
    private func waitForFirstSync() async throws {
        let probe = try url("root").deletingLastPathComponent().appendingPathComponent("sync-check-\(UUID().uuidString)")
        try await Self.blocking { try Self.write(probe) { try Data("PaperNote".utf8).write(to: $0) } }
        var failure: Error?
        do { try await waitUntilUploaded(probe) } catch { failure = error }
        try? await Self.blocking { try Self.write(probe, .forDeleting) { try FileManager.default.removeItem(at: $0) } }
        if let failure { throw failure }
    }

    private func waitUntilUploaded(_ url: URL) async throws {
        let system = self.system
        let deadline = Date().addingTimeInterval(system.patience)
        while true {
            let state = try await Self.blocking { system.state(url) }
            if state.isUploaded { return }
            if state.isOutOfSpace { throw BackupError.iCloudFull }
            guard Date() < deadline else { throw BackupError.iCloudBusy }
            try await Task.sleep(for: .milliseconds(500))
        }
    }

    /// 只認 PaperNoteBackup 裡的檔案
    private static func id(of url: URL) -> String? {
        url.path.range(of: "/Documents/\(BackupManager.rootFolderName)/").map { r in
            BackupManager.rootFolderName + "/" + url.path[r.upperBound...]
        }
    }

    private func url(_ id: String) throws -> URL {
        guard let documents else { throw BackupError.iCloudUnavailable }
        return id == "root" ? documents : documents.appendingPathComponent(id)
    }

    private func child(_ name: String, of parent: String) -> String { parent == "root" ? name : parent + "/" + name }

    private static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func fileExists(_ id: String) throws -> Bool { try known.contains(id) || Self.exists(url(id)) }

    private func folderExists(_ id: String) throws -> Bool {
        try id == "root" || Self.exists(url(id)) || known.contains { $0.hasPrefix(id + "/") }
    }

    // MARK: 找檔案

    func findFolder(named name: String, in parent: String) async throws -> String? {
        guard try folderExists(parent) else { throw BackupError.missing }
        let id = child(name, of: parent)
        return try folderExists(id) ? id : nil
    }

    func findFile(named name: String, in parent: String) async throws -> CloudFile? {
        guard try folderExists(parent) else { throw BackupError.missing }
        let id = child(name, of: parent)
        return try fileExists(id) ? CloudFile(id: id, name: name, isFolder: false) : nil
    }

    func children(of folder: String) async throws -> [CloudFile] {
        guard try folderExists(folder) else { throw BackupError.missing }
        var found: [String: Bool] = [:]  // 名稱：是不是資料夾
        for id in known where id.hasPrefix(folder + "/") {
            let rest = id.dropFirst(folder.count + 1)
            let name = String(rest.prefix { $0 != "/" })
            found[name] = name.count < rest.count
        }
        // 剛放進去的，系統可能還沒列出來
        let local = (try? FileManager.default.contentsOfDirectory(at: url(folder), includingPropertiesForKeys: [.isDirectoryKey],
                                                                  options: .skipsHiddenFiles)) ?? []
        for u in local { found[u.lastPathComponent] = (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false }
        return found.sorted { $0.key < $1.key }.map { CloudFile(id: child($0.key, of: folder), name: $0.key, isFolder: $0.value) }
    }

    func md5(of file: CloudFile) async throws -> String? {
        let url = try self.url(file.id), system = self.system
        return try await Self.blocking { () -> String? in
            // 只在 iCloud 上的不為了比對下載回來
            guard Self.exists(url), system.state(url).content == .current else { return nil }
            return try BackupManager.md5(of: url)
        }
    }

    func lost(_ ids: [String]) async throws -> Set<String> { Set(try ids.filter { try !fileExists($0) }) }

    // MARK: 讀寫

    func createFolder(named name: String, in parent: String) async throws -> String {
        let id = child(name, of: parent)
        let url = try self.url(id)
        try await Self.blocking {
            try Self.write(url) { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }
        }
        return id
    }

    func upload(_ fileURL: URL, name: String, parent: String, existingID: String?) async throws -> String {
        guard try folderExists(parent) else { throw BackupError.missing }
        let id = child(name, of: parent)
        let target = try self.url(id), system = self.system
        try await Self.blocking {
            let fm = FileManager.default
            // 先複製好再換上去：中途被系統停掉，iCloud 裡還是完整的舊版
            let copy = fm.temporaryDirectory.appendingPathComponent("icloud-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: copy) }
            try fm.copyItem(at: fileURL, to: copy)
            try Self.write(target, .forReplacing) { url in
                if Self.exists(url) {
                    _ = try fm.replaceItemAt(url, withItemAt: copy)
                } else {
                    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.moveItem(at: copy, to: url)
                }
            }
            system.dropOtherVersions(target)
        }
        known.insert(id)
        return id
    }

    func download(_ fileID: String, to destination: URL) async throws {
        guard try fileExists(fileID) else { throw BackupError.missing }
        let source = try self.url(fileID), system = self.system
        try await Self.blocking {
            let fm = FileManager.default
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Self.read(source, system) { url in
                try? fm.removeItem(at: destination)
                try fm.copyItem(at: url, to: destination)
            }
        }
    }

    func otherVersions(of fileID: String) async throws -> [Data] {
        let url = try self.url(fileID), system = self.system
        return try await Self.blocking {
            // 不一定已經在這台：和一般的檔案一樣，要和系統講好再讀，才會下載
            try system.otherVersions(url).map { version -> Data in
                system.startDownload(version)
                var data = Data()
                try Self.coordinatedRead(version) { data = try Data(contentsOf: $0) }
                return data
            }
        }
    }

    // MARK: 垃圾桶

    func trashFile(_ file: CloudFile) async throws {
        guard !file.isFolder else { throw BackupError.missing }
        try await trash(file)
    }

    func trashFolder(_ folder: CloudFile) async throws {
        guard folder.isFolder else { throw BackupError.missing }
        try await trash(folder)
    }

    /// 移到「檔案」App 的「最近刪除」。iCloud 上直接刪除是救不回來的，所以移不過去就留著、回報錯誤，不會改成刪除
    private func trash(_ file: CloudFile) async throws {
        let url = try self.url(file.id), system = self.system
        // 已經不在了就算丟好了
        guard try file.isFolder ? folderExists(file.id) : fileExists(file.id) else { return }
        try await Self.blocking {
            // 還沒下載到這台的要先下載，才有東西可以移
            if !Self.exists(url) { try Self.read(url, system) { _ in } }
            try Self.write(url, .forMoving) { u in
                // 說是檔案、其實是資料夾的不能丟：會連裡面的一起
                guard try u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == file.isFolder else { throw BackupError.missing }
                try system.trash(u)
            }
        }
        known = known.filter { $0 != file.id && !$0.hasPrefix(file.id + "/") }
    }

    // MARK: 備份完

    func finish() async throws {
        let dir = try url(BackupManager.rootFolderName), system = self.system
        let outOfSpace = try await Self.blocking { () -> Bool in
            var full = false
            let files = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            while let url = files?.nextObject() as? URL {
                let state = system.state(url)
                if state.isOutOfSpace { full = true }
                if url.pathExtension == BackupManager.fileExtension, state.isUploaded, state.content == .current { system.evict(url) }
            }
            return full
        }
        // 檔案放進去了，但系統傳不上去：不說的話使用者會以為已經備份好了
        if outOfSpace { throw BackupError.iCloudFull }
    }

    // MARK: 工具

    /// 讀寫檔案、等系統下載會卡住執行緒，放到一般的背景佇列做
    private static func blocking<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .utility).async { done.resume(with: Result(catching: work)) }
        }
    }

    /// iCloud 的檔案系統也會動，讀寫都要先和它講好。這台沒有內容的，會等到下載完
    private static func read(_ url: URL, _ system: ICloudSystem, _ work: (URL) throws -> Void) throws {
        system.startDownload(url)
        // 這台的是舊的（別台 iPad 改過）：等新的下載好，不能讀到舊的
        let deadline = Date().addingTimeInterval(system.patience)
        while system.state(url).content == .old {
            guard Date() < deadline else { throw BackupError.iCloudBusy }
            Thread.sleep(forTimeInterval: 0.25)
        }
        try coordinatedRead(url, work)
    }

    private static func coordinatedRead(_ url: URL, _ work: (URL) throws -> Void) throws {
        var failure: NSError?
        var result = Result<Void, Error>.success(())
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &failure) { u in result = Result { try work(u) } }
        if let failure { throw failure }
        try result.get()
    }

    private static func write(_ url: URL, _ options: NSFileCoordinator.WritingOptions = [], _ work: (URL) throws -> Void) throws {
        var failure: NSError?
        var result = Result<Void, Error>.success(())
        NSFileCoordinator().coordinate(writingItemAt: url, options: options, error: &failure) { u in result = Result { try work(u) } }
        if let failure { throw failure }
        try result.get()
    }
}

/// 要問系統的 iCloud 的部分。只有登入 iCloud 的 iPad、有 iCloud 權限的簽章才有作用，測試時換成假的
struct ICloudSystem {
    struct FileState {
        enum Content { case current, old, missing }
        /// 這台有沒有這個檔案的內容
        var content = Content.current
        var isUploaded = false
        /// iCloud 空間不足，傳不上去
        var isOutOfSpace = false
    }

    /// 現在登入的帳號（只能拿來比是不是同一個）；沒登入、iCloud 雲碟關著是 nil
    var account: () -> (NSCoding & NSObjectProtocol)?
    /// App 的 iCloud 資料夾裡的 Documents（「檔案」App 看得到的那一層）；不能用是 nil。會等系統，不能在主執行緒呼叫
    var documents: () -> URL?
    /// iCloud 上有哪些備份檔案。還沒下載到這台的，看資料夾不一定看得到，所以要問；問不到是 nil。
    /// settled：剛和 iCloud 同步上，等到不再變多才算數
    var files: (_ settled: Bool) async -> [URL]?
    var startDownload: (URL) -> Void
    var state: (URL) -> FileState
    /// 拿掉這台的那一份，iCloud 上的還在
    var evict: (URL) -> Void
    /// 移到「檔案」App 的「最近刪除」
    var trash: (URL) throws -> Void
    /// 好幾台同時改同一個檔案時，沒被選上的版本
    var otherVersions: (URL) -> [URL]
    var dropOtherVersions: (URL) -> Void
    /// 等 iCloud 同步最多等幾秒
    var patience: TimeInterval = 60
}

extension ICloudSystem {
    static let live = ICloudSystem(
        account: { FileManager.default.ubiquityIdentityToken },
        documents: {
            guard let container = FileManager.default.url(forUbiquityContainerIdentifier: nil) else { return nil }
            let dir = container.appendingPathComponent("Documents", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        },
        files: { await ICloudSystem.query(settled: $0) },
        startDownload: { try? FileManager.default.startDownloadingUbiquitousItem(at: $0) },
        state: { url in
            // 同一個 URL 會記住上次讀到的值：不清掉的話，等上傳時會一直看到舊的
            var url = url
            url.removeAllCachedResourceValues()
            guard let v = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsUploadedKey,
                                                            .ubiquitousItemUploadingErrorKey]) else { return FileState(content: .missing) }
            let status = v.ubiquitousItemDownloadingStatus, error = v.ubiquitousItemUploadingError
            return FileState(content: status == .notDownloaded ? .missing : status == .downloaded ? .old : .current,
                             isUploaded: v.ubiquitousItemIsUploaded ?? false,
                             isOutOfSpace: error?.domain == NSCocoaErrorDomain
                                 && error?.code == CocoaError.ubiquitousFileNotUploadedDueToQuota.rawValue)
        },
        evict: { try? FileManager.default.evictUbiquitousItem(at: $0) },
        trash: { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
        otherVersions: { (NSFileVersion.unresolvedConflictVersionsOfItem(at: $0) ?? []).map(\.url) },
        dropOtherVersions: { url in
            guard let versions = NSFileVersion.unresolvedConflictVersionsOfItem(at: url), !versions.isEmpty else { return }
            for v in versions { v.isResolved = true }
            try? NSFileVersion.removeOtherVersionsOfItem(at: url)
        })

    /// 只找備份用的檔名：結果裡就不會有資料夾
    @MainActor private static func query(settled: Bool) async -> [URL]? {
        final class Flag { var on = false }
        let q = NSMetadataQuery(), name = NSMetadataItemFSNameKey, gathered = Flag()
        q.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        q.predicate = NSPredicate(format: "%K LIKE %@ OR %K == %@ OR %K == %@", name, "*.\(BackupManager.fileExtension)",
                                  name, BackupManifest.fileName, name, GlobalBackup.fileName)
        let token = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: q, queue: .main) { _ in
            gathered.on = true
        }
        defer {
            q.stop()
            NotificationCenter.default.removeObserver(token)
        }
        guard q.start() else { return nil }
        // 每 0.25 秒看一次，最多 20 秒。平常列完就好；剛同步上的要 2 秒沒有再變多
        var count = -1, unchanged = 0
        for _ in 0..<80 {
            try? await Task.sleep(for: .milliseconds(250))
            guard gathered.on else { continue }
            if !settled { break }
            unchanged = q.resultCount == count ? unchanged + 1 : 0
            count = q.resultCount
            if unchanged >= 8 { break }
        }
        guard gathered.on else { return nil }
        q.disableUpdates()
        return (0..<q.resultCount).compactMap { (q.result(at: $0) as? NSMetadataItem)?.value(forAttribute: NSMetadataItemURLKey) as? URL }
    }
}
