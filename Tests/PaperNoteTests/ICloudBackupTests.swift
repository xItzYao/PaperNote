import XCTest
@testable import PaperNote

/// 假的 iCloud：雲端上的檔案。key 是從 App 的 iCloud 資料夾算起的路徑（使用者看得到的在 Documents/ 裡）
final class FakeICloud {
    var files: [String: Data] = [:]
    /// 移到「最近刪除」的
    var trash: [String: Data] = [:]
    var isFull = false
}

/// 一台 iPad 的 iCloud 雲碟，照真的 iCloud 的行為：
/// - 剛裝好時不知道雲端有什麼，有東西傳上去（和 iCloud 同步過）之後才知道
/// - 沒下載到這台的檔案，在資料夾裡看不到
/// - 不知道雲端有同名的檔案就寫，會直接蓋掉雲端那份，沒有衝突紀錄
/// 系統在背景上傳的時機這裡是「問上傳好了沒」的時候
final class FakeICloudDrive {
    let cloud: FakeICloud
    let container = FileManager.default.temporaryDirectory.appendingPathComponent("FakeICloud-\(UUID().uuidString)", isDirectory: true)
    var documents: URL { container.appendingPathComponent("Documents", isDirectory: true) }
    var account: String? = "帳號 A"
    var isOnline = true
    /// 問不到有哪些檔案
    var cannotList = false
    var cannotTrash = false
    /// 雲端的新版一直下載不下來
    var cannotDownload = false
    /// 好幾台同時改，沒被選上的版本
    var conflicts: [String: [Data]] = [:]
    /// 其中還沒下載到這台的（給了 URL，開始下載才有內容）
    private var remoteVersions: [URL: Data] = [:]
    /// 傳上去過的（一個檔案每傳一次記一次）
    private(set) var uploaded: [String] = []
    private var synced = false
    /// 剛裝好就先看到的檔案（path）。雲端的檔案是陸續出現的，等一下才會全部都有
    var listedFirst: Set<String> = []
    /// 上次和雲端一樣時的內容
    private var base: [String: Data] = [:]
    /// 拿掉了這台的那一份，雲端的還在
    private var evicted: Set<String> = []
    private let lock = NSRecursiveLock()

    init(_ cloud: FakeICloud) { self.cloud = cloud }

    var system: ICloudSystem {
        ICloudSystem(
            account: { self.account.map { $0 as NSString } },
            documents: {
                guard self.account != nil else { return nil }
                try? FileManager.default.createDirectory(at: self.documents, withIntermediateDirectories: true)
                return self.documents
            },
            files: { self.list(settled: $0) },
            startDownload: { self.download($0) },
            state: { self.state($0) },
            evict: { self.evict($0) },
            trash: { try self.trash($0) },
            otherVersions: { self.otherVersions($0) },
            dropOtherVersions: { self.conflicts[self.path($0)] = nil },
            patience: 0.6)
    }

    func cleanUp() {
        for dir in [container, otherVersionsFolder] { try? FileManager.default.removeItem(at: dir) }
    }

    /// 系統把衝突的版本收在別的地方，不會出現在資料夾裡
    private var otherVersionsFolder: URL { container.appendingPathExtension("versions") }

    func isOnThisIPad(_ path: String) -> Bool { local(path) != nil }

    /// 使用者在「檔案」App 裡刪掉
    func deleteInFiles(_ prefix: String) {
        for p in Set(cloud.files.keys).union(localPaths()) where p.hasPrefix(prefix) {
            cloud.files[p] = nil
            base[p] = nil
            evicted.remove(p)
        }
        try? FileManager.default.removeItem(at: container.appendingPathComponent(prefix))
    }

    /// 這台改過的傳上去，這台刪掉的雲端也刪掉
    func upload() {
        lock.lock()
        defer { lock.unlock() }
        guard isOnline else { return }
        let here = Set(localPaths())
        for p in here where local(p) != base[p] {
            // 空間不足也是連上了才知道的
            synced = true
            guard !cloud.isFull else { continue }
            cloud.files[p] = local(p)
            base[p] = local(p)
            evicted.remove(p)
            uploaded.append(p)
        }
        for p in base.keys where !here.contains(p) && !evicted.contains(p) {
            cloud.files[p] = nil
            base[p] = nil
        }
    }

    private func path(_ url: URL) -> String {
        url.path.range(of: "/\(container.lastPathComponent)/").map { String(url.path[$0.upperBound...]) } ?? ""
    }

    private func local(_ path: String) -> Data? { try? Data(contentsOf: container.appendingPathComponent(path)) }

    private func localPaths() -> [String] {
        let all = (FileManager.default.enumerator(atPath: container.path)?.allObjects as? [String]) ?? []
        return all.filter { local($0) != nil }
    }

    private func list(settled: Bool) -> [URL]? {
        lock.lock()
        defer { lock.unlock() }
        guard !cannotList else { return nil }
        if settled, isOnline, !listedFirst.isEmpty { synced = true }
        let names = [BackupManifest.fileName, GlobalBackup.fileName]
        return Set(localPaths()).union(synced ? Array(cloud.files.keys) : Array(listedFirst))
            .filter { $0.hasSuffix(".papernote") || names.contains(($0 as NSString).lastPathComponent) }
            .map { container.appendingPathComponent($0) }
    }

    private func state(_ url: URL) -> ICloudSystem.FileState {
        lock.lock()
        defer { lock.unlock() }
        upload()
        let p = path(url)
        guard let data = local(p) else { return .init(content: .missing, isUploaded: cloud.files[p] != nil) }
        let changedHere = data != base[p]
        let isOld = !changedHere && isOnline && cloud.files[p] != nil && cloud.files[p] != data
        return .init(content: isOld ? .old : .current, isUploaded: !changedHere, isOutOfSpace: changedHere && cloud.isFull)
    }

    private func download(_ url: URL) {
        lock.lock()
        defer { lock.unlock() }
        if let version = remoteVersions.removeValue(forKey: url) {
            try? FileManager.default.createDirectory(at: otherVersionsFolder, withIntermediateDirectories: true)
            try? version.write(to: url)
            return
        }
        let p = path(url)
        guard isOnline, synced || listedFirst.contains(p), !cannotDownload, let data = cloud.files[p],
              local(p) == nil || local(p) == base[p] else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url)
        base[p] = data
        evicted.remove(p)
    }

    private func evict(_ url: URL) {
        lock.lock()
        defer { lock.unlock() }
        evicted.insert(path(url))
        try? FileManager.default.removeItem(at: url)
    }

    private func trash(_ url: URL) throws {
        lock.lock()
        defer { lock.unlock() }
        if cannotTrash { throw CocoaError(.featureUnsupported) }
        let root = path(url)
        for p in localPaths() where p == root || p.hasPrefix(root + "/") {
            cloud.trash[p] = local(p)
            cloud.files[p] = nil
            base[p] = nil
        }
        try FileManager.default.removeItem(at: url)
    }

    private func otherVersions(_ url: URL) -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return (conflicts[path(url)] ?? []).map { data in
            let copy = otherVersionsFolder.appendingPathComponent(UUID().uuidString)
            remoteVersions[copy] = data
            return copy
        }
    }
}

@MainActor
final class ICloudBackupTests: XCTestCase {
    /// 一台 iPad：資料庫、備份，和它的 iCloud 雲碟
    @MainActor
    private struct IPad {
        let device: Device
        let drive: FakeICloudDrive
        var store: LibraryStore { device.store }
        var backup: BackupManager { device.backup }

        func notebook(_ title: String, folder: UUID? = nil) -> NotebookMeta {
            store.createNotebook(title: title, folder: folder, paper: .blank, landscape: false)
        }

        func write(_ text: String, in nb: NotebookMeta) throws {
            try Data(text.utf8).write(to: store.notebookURL(nb.id).appendingPathComponent("page.drawing"))
        }

        /// 重開 App
        func relaunched() -> BackupManager {
            BackupManager(cloud: TestCloud(ICloudStorage(system: drive.system)), library: store, global: device.global,
                          stateURL: device.dir.appendingPathComponent("state.json"))
        }
    }

    private let manifestPath = "Documents/PaperNoteBackup/backup-manifest.json"
    private let globalPath = "Documents/PaperNoteBackup/global.zip"
    private var cloud: FakeICloud!
    private var iPads: [IPad] = []

    override func setUp() async throws { cloud = FakeICloud() }

    override func tearDown() async throws {
        for i in iPads {
            i.device.cleanUp()
            i.drive.cleanUp()
        }
        iPads = []
    }

    private func iPad() throws -> IPad {
        let drive = FakeICloudDrive(cloud)
        let i = IPad(device: try Device(drive: ICloudStorage(system: drive.system)), drive: drive)
        iPads.append(i)
        return i
    }

    private func path(_ nb: NotebookMeta) -> String { "Documents/PaperNoteBackup/Notebooks/\(nb.id.uuidString).papernote" }

    private func manifest() throws -> BackupManifest { try BackupManifest.decode(XCTUnwrap(cloud.files[manifestPath])) }

    private func circuits(_ i: IPad) throws -> [String] {
        try JSONDecoder().decode([CustomCircuit].self, from: XCTUnwrap(i.device.defaults.data(forKey: "customCircuits"))).map(\.name)
    }

    // MARK: 備份、還原

    /// 雲端裡的樣子和 Google Drive 一樣，確認同步用的檔案不會留在那裡
    func testLayoutIsTheSameAsOnGoogleDrive() async throws {
        let a = try iPad()
        let nb = a.notebook("微積分")
        a.device.defaults.set(["#123456FF"], forKey: "favoriteColors")

        _ = try await a.backup.syncWithRetry()

        a.drive.upload()
        XCTAssertEqual(Set(cloud.files.keys), [manifestPath, globalPath, path(nb)])
        XCTAssertEqual(try manifest().notebooks.map(\.id), [nb.id])
    }

    /// 換 iPad：備份都還在 iCloud 上、沒有下載到這台，也要全部回來
    func testRestoreOnANewIPad() async throws {
        let a = try iPad()
        let folder = a.store.createFolder(name: "大二", parent: nil)
        let nb = a.notebook("電子學", folder: folder.id)
        try a.write("筆跡", in: nb)
        let trashed = a.notebook("丟掉的")
        a.store.trashNotebook(trashed.id)
        _ = try await a.backup.syncWithRetry()

        let b = try iPad()
        let result = try await b.backup.restore()

        XCTAssertEqual(result, RestoreResult(notebooks: 2, trashed: 1))
        XCTAssertEqual(b.store.notebook(nb.id)?.title, "電子學")
        XCTAssertEqual(b.store.notebook(nb.id)?.folderId, folder.id)
        XCTAssertEqual(try Data(contentsOf: b.store.notebookURL(nb.id).appendingPathComponent("page.drawing")), Data("筆跡".utf8))
    }

    /// 換 iPad，雲端的檔案陸續出現：清單先看到、筆記本還沒列完。要等列完，不能只還原一部分
    func testRestoreWaitsUntilEverythingIsListed() async throws {
        let a = try iPad()
        _ = a.notebook("微積分")
        _ = a.notebook("電子學")
        _ = try await a.backup.syncWithRetry()

        let b = try iPad()
        b.drive.listedFirst = [manifestPath]
        let result = try await b.backup.restore()
        XCTAssertEqual(result, RestoreResult(notebooks: 2, trashed: 0))
    }

    /// 傳好的不在這台多留一份（筆記本就在 App 裡，不用佔兩倍空間）；沒變的不重傳，改了哪本就傳哪本
    func testUploadedNotebooksLeaveTheIPadAndAreNotSentAgain() async throws {
        let a = try iPad()
        let nb = a.notebook("改這本"), other = a.notebook("不動這本")
        _ = try await a.backup.syncWithRetry()
        XCTAssertFalse(a.drive.isOnThisIPad(path(nb)))
        XCTAssertTrue(a.drive.isOnThisIPad(manifestPath))

        var count = try await a.relaunched().syncWithRetry()
        XCTAssertEqual(count, 0)
        XCTAssertEqual(a.drive.uploaded.filter { $0.hasSuffix(".papernote") }.count, 2)

        try a.write("新的", in: nb)
        count = try await a.relaunched().syncWithRetry()
        XCTAssertEqual(count, 1)
        XCTAssertEqual(a.drive.uploaded.filter { $0 == path(nb) }.count, 2)
        XCTAssertEqual(a.drive.uploaded.filter { $0 == path(other) }.count, 1)
    }

    // MARK: 不能蓋掉還不知道的東西

    /// 剛裝好、還不知道雲端有什麼就連結：以前的清單、貼紙、筆記本都要留著
    func testFreshInstallKeepsWhatIsInTheCloud() async throws {
        let a = try iPad()
        let old = a.notebook("以前的")
        a.device.defaults.set(try JSONEncoder().encode([CustomCircuit(name: "OTA", data: CircuitData())]), forKey: "customCircuits")
        _ = try await a.backup.syncWithRetry()

        let b = try iPad()
        let new = b.notebook("新的")
        b.device.defaults.set(["#ABCDEFFF"], forKey: "favoriteColors")
        _ = try await b.backup.syncWithRetry()
        XCTAssertEqual(Set(try manifest().notebooks.map(\.id)), [old.id, new.id])

        let c = try iPad()
        let result = try await c.backup.restore()
        XCTAssertEqual(result, RestoreResult(notebooks: 2, trashed: 0))
        XCTAssertEqual(c.store.notebook(old.id)?.title, "以前的")
        XCTAssertEqual(try circuits(c), ["OTA"])
    }

    /// 第一次備份時連不上：不知道雲端有沒有東西，先什麼都不寫，連上了再開始
    func testFirstBackupWaitsForTheConnection() async throws {
        let a = try iPad()
        let old = a.notebook("以前的")
        _ = try await a.backup.syncWithRetry()

        let b = try iPad()
        let new = b.notebook("新的")
        b.drive.isOnline = false
        do {
            _ = try await b.backup.syncWithRetry()
            XCTFail("要等連上")
        } catch BackupError.iCloudBusy {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: b.drive.documents.appendingPathComponent("PaperNoteBackup").path))

        b.drive.isOnline = true
        _ = try await b.backup.syncWithRetry()
        XCTAssertEqual(Set(try manifest().notebooks.map(\.id)), [old.id, new.id])
    }

    /// 問不到 iCloud 上有哪些檔案：不能當成都不見了（會全部重傳，清單也會被蓋掉）
    func testBackupStopsWhenTheFilesCannotBeListed() async throws {
        let a = try iPad()
        _ = a.notebook("一")
        _ = try await a.backup.syncWithRetry()
        let before = cloud.files, sent = a.drive.uploaded

        _ = a.notebook("二")
        a.drive.cannotList = true
        do {
            _ = try await a.backup.syncWithRetry()
            XCTFail("要停手")
        } catch BackupError.iCloudBusy {}
        a.drive.upload()
        XCTAssertEqual(cloud.files, before)
        XCTAssertEqual(a.drive.uploaded, sent)
    }

    /// 別台 iPad 剛改過清單：等新的下載好再合併，不能拿這台的舊清單蓋回去
    func testWaitsForTheNewestManifest() async throws {
        let a = try iPad()
        let first = a.notebook("一")
        _ = try await a.backup.syncWithRetry()
        let b = try iPad()
        _ = try await b.backup.restore()
        let second = b.notebook("二")
        _ = try await b.backup.syncWithRetry()
        let newest = cloud.files[manifestPath]

        let third = a.notebook("三")
        a.drive.cannotDownload = true
        do {
            _ = try await a.backup.syncWithRetry()
            XCTFail("讀不到新的清單要停手")
        } catch BackupError.iCloudBusy {}
        a.drive.upload()
        XCTAssertEqual(cloud.files[manifestPath], newest)

        a.drive.cannotDownload = false
        _ = try await a.backup.syncWithRetry()
        XCTAssertEqual(Set(try manifest().notebooks.map(\.id)), [first.id, second.id, third.id])
    }

    /// 兩台同時備份，iCloud 留下兩份清單：合起來，兩邊的筆記本都在
    func testConflictingManifestsAreMerged() async throws {
        let a = try iPad(), b = try iPad()
        let mine = a.notebook("這台的"), theirs = b.notebook("另一台的")
        _ = try await a.backup.syncWithRetry()
        a.drive.conflicts[manifestPath] = [try BackupManifest.merged(remote: nil, index: b.store.index).encoded()]

        _ = try await a.backup.syncWithRetry()

        XCTAssertEqual(Set(try manifest().notebooks.map(\.id)), [mine.id, theirs.id])
        XCTAssertNil(a.drive.conflicts[manifestPath], "合併好的就不用再留著")
    }

    // MARK: 刪除

    /// 永久刪除：移到「最近刪除」，還救得回來。已經不在這台的要先下載才移得過去
    func testPermanentDeleteMovesToRecentlyDeleted() async throws {
        let a = try iPad()
        let gone = a.notebook("刪掉"), keep = a.notebook("留著")
        _ = try await a.backup.syncWithRetry()
        let content = cloud.files[path(gone)]
        XCTAssertFalse(a.drive.isOnThisIPad(path(gone)))

        a.store.deleteNotebook(gone.id)
        _ = try await a.backup.syncWithRetry()

        XCTAssertNil(cloud.files[path(gone)])
        XCTAssertEqual(cloud.trash, [path(gone): try XCTUnwrap(content)])
        XCTAssertNotNil(cloud.files[path(keep)])
        XCTAssertTrue(a.store.index.purgedNotebooks.isEmpty)
        XCTAssertEqual(try manifest().notebooks.first { $0.id == gone.id }?.status, .deleted)
    }

    /// 移不到「最近刪除」：留著、回報，不能改成直接刪除（iCloud 上刪了就救不回來）
    func testFileStaysWhenItCannotBeTrashed() async throws {
        let a = try iPad()
        let gone = a.notebook("刪掉")
        _ = try await a.backup.syncWithRetry()
        a.store.deleteNotebook(gone.id)
        a.drive.cannotTrash = true
        do {
            _ = try await a.backup.syncWithRetry()
            XCTFail("要回報")
        } catch {}
        a.drive.upload()
        XCTAssertNotNil(cloud.files[path(gone)])
        XCTAssertEqual(a.store.index.purgedNotebooks.map(\.id), [gone.id], "下次再試")

        a.drive.cannotTrash = false
        _ = try await a.backup.syncWithRetry()
        XCTAssertNotNil(cloud.trash[path(gone)])
        XCTAssertTrue(a.store.index.purgedNotebooks.isEmpty)
    }

    /// 使用者自己放在 PaperNote 資料夾裡的東西都不動
    func testOtherFilesStay() async throws {
        let others = ["我的報告.pdf", "PaperNoteBackup/照片.jpg", "PaperNoteBackup/Notebooks/讀書計畫.txt", "PaperNoteBackup/Notebooks/課本.papernote"]
            .map { "Documents/" + $0 }
        for p in others { cloud.files[p] = Data("使用者的".utf8) }
        let a = try iPad()
        let gone = a.notebook("刪掉")
        _ = try await a.backup.syncWithRetry()
        a.store.deleteNotebook(gone.id)
        _ = try await a.backup.syncWithRetry()
        a.drive.upload()

        for p in others { XCTAssertEqual(cloud.files[p], Data("使用者的".utf8), p) }
        XCTAssertEqual(Array(cloud.trash.keys), [path(gone)])
    }

    /// 在「檔案」App 裡把備份刪掉：重新備份，不會當成要刪筆記
    func testBackupDeletedInTheFilesAppComesBack() async throws {
        let a = try iPad()
        let one = a.notebook("一"), two = a.notebook("二")
        _ = try await a.backup.syncWithRetry()

        a.drive.deleteInFiles(path(one))
        _ = try await a.backup.syncWithRetry()
        XCTAssertNotNil(cloud.files[path(one)])

        a.drive.deleteInFiles("Documents/PaperNoteBackup")
        XCTAssertTrue(cloud.files.isEmpty)
        _ = try await a.relaunched().syncWithRetry()
        XCTAssertNotNil(cloud.files[path(one)])
        XCTAssertNotNil(cloud.files[path(two)])
        XCTAssertEqual(try manifest().notebooks.count, 2)
        XCTAssertEqual(a.store.visibleNotebooks.count, 2)
    }

    // MARK: 空間、帳號

    /// iCloud 滿了：檔案放進去也傳不上去，要說出來；清出空間就會補傳
    func testFullICloudIsReported() async throws {
        let a = try iPad()
        let nb = a.notebook("一")
        _ = try await a.backup.syncWithRetry()
        let before = cloud.files[path(nb)]
        cloud.isFull = true
        try a.write("新的", in: nb)
        do {
            _ = try await a.backup.syncWithRetry()
            XCTFail("沒傳上去不能說備份好了")
        } catch BackupError.iCloudFull {}
        XCTAssertEqual(cloud.files[path(nb)], before)

        cloud.isFull = false
        _ = try await a.backup.syncWithRetry()
        XCTAssertNotEqual(cloud.files[path(nb)], before)
    }

    func testFullICloudOnTheFirstBackup() async throws {
        let a = try iPad()
        _ = a.notebook("一")
        cloud.isFull = true
        do {
            _ = try await a.backup.syncWithRetry()
            XCTFail("要回報")
        } catch BackupError.iCloudFull {}
    }

    /// iCloud 滿了放不進新東西，但以前的備份都還在：換 iPad 還是要能還原
    func testRestoreWorksWhenICloudIsFull() async throws {
        let a = try iPad()
        let nb = a.notebook("以前的")
        _ = try await a.backup.syncWithRetry()
        cloud.isFull = true

        let b = try iPad()
        let result = try await b.backup.restore()
        XCTAssertEqual(result, RestoreResult(notebooks: 1, trashed: 0))
        XCTAssertEqual(b.store.notebook(nb.id)?.title, "以前的")
    }

    /// 重新連結同一個帳號，之前的紀錄還能用；換了帳號就要重新連結，不會自己把筆記傳到另一個帳號
    func testAccount() async throws {
        let suite = "ICloudBackupTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let drive = FakeICloudDrive(cloud)
        defer { drive.cleanUp() }
        let icloud = ICloudDrive(system: drive.system, defaults: defaults)
        XCTAssertFalse(icloud.isConnected)

        var same = try await icloud.connect()
        XCTAssertFalse(same)
        XCTAssertTrue(icloud.isConnected)
        XCTAssertTrue(ICloudDrive(system: drive.system, defaults: defaults).isConnected, "重開 App 還連結著")

        icloud.disconnect()
        XCTAssertFalse(icloud.isConnected)
        same = try await icloud.connect()
        XCTAssertTrue(same)

        drive.account = "帳號 B"
        XCTAssertFalse(icloud.isConnected)
        same = try await icloud.connect()
        XCTAssertFalse(same)
        XCTAssertTrue(icloud.isConnected)

        drive.account = nil
        XCTAssertFalse(icloud.isConnected)
        do {
            _ = try await icloud.connect()
            XCTFail("沒有登入 iCloud 要說明")
        } catch BackupError.iCloudUnavailable {}
    }
}
