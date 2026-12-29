import UIKit
import Combine

/// 管全部的雲端：什麼時候備份、有哪幾家。每家各有一個 BackupManager，可以只連結一家，也可以一起；
/// 一家失敗不影響另一家
final class BackupCenter: ObservableObject {
    static let shared: BackupCenter = {
        let clouds: [CloudService] = [GoogleDrive(), ICloudDrive()]
        return BackupCenter(clouds.map { BackupManager(cloud: $0, library: .shared, global: .device) })
    }()

    let backups: [BackupManager]
    private var changes: [AnyCancellable] = []
    private var timer: Timer?
    private var pending: DispatchWorkItem?

    init(_ backups: [BackupManager]) {
        self.backups = backups
        for b in backups {
            b.others = { [weak self, weak b] in self?.backups.filter { $0 !== b && $0.isInUse } ?? [] }
            changes.append(b.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() })
        }
    }

    /// 有任何一家正在備份或還原
    var isBusy: Bool { backups.contains(where: \.isRunning) }
    var isRestoring: Bool { backups.contains(where: \.isRestoring) }

    var autoBackup: Bool {
        get { UserDefaults.standard.object(forKey: "backup.auto") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "backup.auto") }
    }

    /// App 啟動時呼叫：每 10 分鐘備份一次；進入背景時也備份
    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 600, repeats: true) { [weak self] _ in self?.autoBackUp() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.autoBackUp()
        }
    }

    /// 關閉筆記本後備份（稍微延遲，讓存檔先完成）
    func notebookClosed() {
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.autoBackUp() }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: w)
    }

    private func autoBackUp() {
        guard autoBackup else { return }
        for b in backups { b.backupNow() }
    }
}
