import XCTest
import SwiftUI
@testable import PaperNote

/// 一直連不上的雲端
private struct BrokenStorage: CloudStorage {
    private var offline: BackupError { .http(500, "斷線") }
    func findFolder(named name: String, in parent: String) async throws -> String? { throw offline }
    func findFile(named name: String, in parent: String) async throws -> CloudFile? { throw offline }
    func createFolder(named name: String, in parent: String) async throws -> String { throw offline }
    func children(of folder: String) async throws -> [CloudFile] { throw offline }
    func upload(_ fileURL: URL, name: String, parent: String, existingID: String?) async throws -> String { throw offline }
    func download(_ fileID: String, to destination: URL) async throws { throw offline }
    func trashFile(_ file: CloudFile) async throws { throw offline }
    func trashFolder(_ folder: CloudFile) async throws { throw offline }
}

/// 兩家雲端一起備份
@MainActor
final class BackupCenterTests: XCTestCase {
    private var device: Device!
    /// 上次備份的時間存在 App 的設定裡：每個測試用自己的名稱，測完刪掉
    private var ids: [String] = []

    override func setUp() async throws {
        device = try Device(drive: FakeDrive())
        ids = ["one-\(UUID().uuidString)", "two-\(UUID().uuidString)"]
    }

    override func tearDown() async throws {
        for id in ids { UserDefaults.standard.removeObject(forKey: BackupManager.recordNames(cloud: id).lastBackup) }
        device.cleanUp()
        device = nil
    }

    /// 一台 iPad 連結兩家；再呼叫一次就是重開 App（紀錄還在）
    private func center(_ one: CloudStorage, _ two: CloudStorage, twoIsConnected: Bool = true) -> BackupCenter {
        let clouds = [TestCloud(one, id: ids[0], name: "Google Drive"), TestCloud(two, id: ids[1], name: "iCloud", isConnected: twoIsConnected)]
        return BackupCenter(clouds.map {
            BackupManager(cloud: $0, library: device.store, global: device.global, stateURL: device.dir.appendingPathComponent($0.id + ".json"))
        })
    }

    private func notebook(_ title: String) -> NotebookMeta {
        device.store.createNotebook(title: title, folder: nil, paper: .blank, landscape: false)
    }

    private var purged: [UUID] { device.store.index.purgedNotebooks.map(\.id) }

    private func finished(_ c: BackupCenter) async throws {
        let deadline = Date().addingTimeInterval(20)
        while c.isBusy, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(c.isBusy)
    }

    /// 永久刪除要等兩家都處理完才能忘掉，中間重開 App 也一樣。
    /// 等的時候，使用者從垃圾桶救回來的備份不能又被丟掉
    func testPermanentDeleteReachesBothClouds() async throws {
        let one = FakeDrive(), two = FakeDrive()
        let gone = notebook("刪掉"), keep = notebook("留著")
        var c = center(one, two)
        for b in c.backups { _ = try await b.syncWithRetry() }

        device.store.deleteNotebook(gone.id)
        _ = try await c.backups[0].syncWithRetry()
        XCTAssertNil(one.papernote(gone.id))
        XCTAssertNotNil(two.papernote(gone.id))
        XCTAssertEqual(purged, [gone.id], "另一家還沒處理")

        let saved = try XCTUnwrap(one.trash.values.first { $0.name == "\(gone.id.uuidString).papernote" })
        one.items[saved.id] = saved
        c = center(one, two)
        _ = try await c.backups[0].syncWithRetry()
        XCTAssertNotNil(one.papernote(gone.id), "救回來的留著")

        _ = try await c.backups[1].syncWithRetry()
        XCTAssertNil(two.papernote(gone.id))
        XCTAssertTrue(two.trash.values.contains { $0.name == "\(gone.id.uuidString).papernote" })
        XCTAssertEqual(purged, [], "都處理完就不用再記")
        XCTAssertNotNil(one.papernote(keep.id))
        XCTAssertNotNil(two.papernote(keep.id))
        XCTAssertEqual(one.violations + two.violations, [])
    }

    /// 沒用過的那家不用等；用過但中斷連結的要等（之後可能再連結，或從那裡還原）
    func testOnlyCloudsInUseHaveToHandleADelete() async throws {
        let one = FakeDrive()
        let first = notebook("一")
        let c = center(one, FakeDrive(), twoIsConnected: false)
        _ = try await c.backups[0].syncWithRetry()
        device.store.deleteNotebook(first.id)
        _ = try await c.backups[0].syncWithRetry()
        XCTAssertEqual(purged, [])

        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: BackupManager.recordNames(cloud: ids[1]).lastBackup)
        let again = center(one, FakeDrive(), twoIsConnected: false)
        let second = notebook("二")
        _ = try await again.backups[0].syncWithRetry()
        device.store.deleteNotebook(second.id)
        _ = try await again.backups[0].syncWithRetry()
        XCTAssertEqual(purged, [second.id])
    }

    /// 關閉筆記本後兩家都備份；一家連不上，另一家照樣備份好
    func testOneCloudFailingDoesNotStopTheOther() async throws {
        let one = FakeDrive()
        let nb = notebook("筆記")
        let c = center(one, BrokenStorage())
        c.notebookClosed()
        let deadline = Date().addingTimeInterval(10)
        while !c.isBusy, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try await finished(c)

        XCTAssertNotNil(one.papernote(nb.id))
        XCTAssertNotNil(c.backups[0].lastBackup)
        XCTAssertNil(c.backups[0].lastError)
        XCTAssertNil(c.backups[1].lastBackup)
        XCTAssertNotNil(c.backups[1].lastError)
    }

    /// 從一家還原到一半，資料庫還在變：另一家先不備份
    func testNoBackupWhileRestoringFromTheOther() async throws {
        let one = FakeDrive(), two = FakeDrive()
        let other = try Device(drive: one)
        defer { other.cleanUp() }
        for i in 1...3 { _ = other.store.createNotebook(title: "\(i)", folder: nil, paper: .blank, landscape: false) }
        _ = try await other.backup.syncWithRetry()

        let c = center(one, two)
        let restoring = Task { try await c.backups[0].restore() }
        for _ in 0..<10_000 where !c.isRestoring { await Task.yield() }
        XCTAssertTrue(c.isRestoring)
        c.backups[1].backupNow()
        XCTAssertFalse(c.backups[1].isRunning)

        let result = try await restoring.value
        XCTAssertEqual(result.notebooks, 3)
        try await finished(c)
        c.backups[1].backupNow()
        XCTAssertTrue(c.backups[1].isRunning, "還原完就可以了")
        try await finished(c)
        XCTAssertEqual(two.uploads.filter { $0.hasSuffix(".papernote") }.count, 3)
    }

    /// 更新 App 後，Google Drive 繼續用原本的紀錄（不然全部要重新比對，「上次備份」也會不見），每家分開記
    func testGoogleDriveKeepsItsRecords() {
        let google = BackupManager.recordNames(cloud: GoogleDrive.id), icloud = BackupManager.recordNames(cloud: ICloudDrive.id)
        XCTAssertEqual(google.state, "backup-state.json")
        XCTAssertEqual(google.lastBackup, "backup.last")
        XCTAssertEqual(icloud.state, "backup-state-icloud.json")
        XCTAssertEqual(icloud.lastBackup, "backup.last.icloud")
        XCTAssertEqual(BackupCenter.shared.backups.map(\.id), ["google", "icloud"])
    }

    /// 設定畫面：只連結一家、兩家都連結（一家有錯誤）。截圖用看的檢查
    func testBackupScreen() async throws {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: BackupManager.recordNames(cloud: ids[0]).lastBackup)
        let previous = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        defer { previous?.makeKeyAndVisible() }
        let both = center(FakeDrive(), BrokenStorage())
        both.backups[1].backupNow()
        try await finished(both)
        for (name, c) in [("one", center(FakeDrive(), FakeDrive(), twoIsConnected: false)), ("both", both)] {
            for width in [600.0, 375.0] {
                let w = try TestWindow.make()
                w.frame.size = CGSize(width: width, height: 1000)
                w.rootViewController = UIHostingController(rootView: BackupView(center: c))
                w.makeKeyAndVisible()
                w.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(400))
                let shot = UIGraphicsImageRenderer(bounds: w.bounds).image { _ in w.drawHierarchy(in: w.bounds, afterScreenUpdates: true) }
                TestShots.save(shot, name: "backup-\(name)-\(Int(width)).png")
                w.isHidden = true
            }
        }
    }
}
