import Foundation

/// 雲端上的一個檔案或資料夾
struct CloudFile: Equatable {
    let id: String
    let name: String
    let isFolder: Bool
    /// 檔案內容的 MD5。列資料夾時不會順便知道的雲端是 nil（用 CloudStorage.md5 問）
    var md5: String?
}

/// 接下來要做什麼
enum CloudWork {
    case restore
    case backup
    /// 這台還沒備份到這個帳號過：接下來要寫的檔案，雲端可能已經有了
    case firstBackup
}

/// 備份用到的雲端檔案操作。備份、還原的流程（BackupManager）只認得這個，不知道是哪一家。
/// 不會真的刪除，只會移到那家雲端自己的垃圾桶：trashFile 只收檔案，trashFolder 只收資料夾（連同裡面全部）。
/// "root" 是最上層。檔案或資料夾已經不在了要丟 BackupError.missing
protocol CloudStorage {
    func findFolder(named name: String, in parent: String) async throws -> String?
    func findFile(named name: String, in parent: String) async throws -> CloudFile?
    func createFolder(named name: String, in parent: String) async throws -> String
    /// 由新到舊（同名的檔案要拿最新的）
    func children(of folder: String) async throws -> [CloudFile]
    /// existingID 有值就覆蓋那個檔案；回傳檔案 ID
    func upload(_ fileURL: URL, name: String, parent: String, existingID: String?) async throws -> String
    func download(_ fileID: String, to destination: URL) async throws
    func trashFile(_ file: CloudFile) async throws
    func trashFolder(_ folder: CloudFile) async throws

    // 下面這些有預設的做法，雲端有需要才自己寫

    /// 每次備份、還原開始前呼叫一次
    func prepare(for work: CloudWork) async throws
    /// 雲端這個檔案的 MD5；要先下載才知道的回傳 nil
    func md5(of file: CloudFile) async throws -> String?
    /// 傳過的檔案裡已經不在雲端的（例如使用者自己刪掉），要重新傳。要多連一次網路才知道的雲端不用做
    func lost(_ ids: [String]) async throws -> Set<String>
    /// 好幾台同時改同一個檔案時，雲端另外留下來的版本
    func otherVersions(of fileID: String) async throws -> [Data]
    /// 每次備份完呼叫一次
    func finish() async throws
}

extension CloudStorage {
    func prepare(for work: CloudWork) async throws {}
    func md5(of file: CloudFile) async throws -> String? { file.md5 }
    func lost(_ ids: [String]) async throws -> Set<String> { [] }
    func otherVersions(of fileID: String) async throws -> [Data] { [] }
    func finish() async throws {}
}

/// 一家雲端：叫什麼、連結了沒、檔案怎麼存取。
/// 要支援新的雲端：寫一個 CloudService，加進 BackupCenter.shared 的清單就好，備份流程和設定畫面都是共用的
protocol CloudService: AnyObject {
    /// 設定和備份紀錄用這個區分，上線後不能改
    var id: String { get }
    var name: String { get }
    var storage: CloudStorage { get }
    var isConnected: Bool { get }
    /// 這家雲端另外要說明的事
    var note: String? { get }
    /// 回傳 true：和上次是同一個帳號，之前「傳過哪些」的紀錄還能用
    @MainActor func connect() async throws -> Bool
    func disconnect()
}

enum BackupError: LocalizedError {
    case noClientID
    case notSignedIn
    case authFailed(String)
    case http(Int, String)
    /// 雲端上已經沒有這個檔案或資料夾
    case missing
    /// 雲端沒有 PaperNoteBackup（cloud：那家雲端的名稱）
    case noBackup(cloud: String)
    case iCloudUnavailable
    /// iCloud 還沒同步好（剛裝好 App、沒有網路）
    case iCloudBusy
    case iCloudFull
    case newerManifest
    case badManifest

    var errorDescription: String? {
        switch self {
        case .noClientID: return L("還沒有設定 Google OAuth 用戶端 ID。")
        case .notSignedIn: return L("還沒有連結 Google Drive。")
        case let .authFailed(msg): return L("Google 登入失敗：\(msg)")
        case let .http(code, body): return L("Google Drive 回應錯誤（\(code)）：\(body.prefix(200))")
        case .missing: return L("雲端上已經沒有這個檔案。")
        case let .noBackup(cloud): return L("\(cloud) 裡找不到「\(BackupManager.rootFolderName)」資料夾。")
        case .iCloudUnavailable: return L("現在不能用 iCloud 雲碟。請到「設定」最上面點你的名字 →「iCloud」，打開「iCloud 雲碟」。不是從 App Store 或 TestFlight 安裝的 PaperNote 不支援 iCloud。")
        case .iCloudBusy: return L("iCloud 雲碟還沒同步好。請確認網路，等一下再試。")
        case .iCloudFull: return L("iCloud 儲存空間不足，有些備份還沒上傳。清出空間後會自動繼續。")
        case .newerManifest: return L("雲端備份是比較新的 PaperNote 建立的，請先更新 App。")
        case .badManifest: return L("雲端的備份清單無法讀取，這次沒有備份，雲端的資料也沒有變動。")
        }
    }
}
