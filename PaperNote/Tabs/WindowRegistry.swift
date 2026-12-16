import UIKit
import SwiftUI

/// 一個 PaperNote 視窗。iPad 可以同時開好幾個視窗（都在同一個 App 裡），每個視窗有自己的分頁
final class AppWindow: ObservableObject {
    /// 筆記本畫面（分頁）開著
    @Published var showEditor = false
    /// 這個視窗的分頁（setUp 之前先用第一個視窗的）
    @Published private(set) var tabs = TabStore.shared
    private(set) var id = ""
    weak var scene: UIWindowScene? { didSet { rememberIDInSession() } }
    /// 分頁畫面開著時
    weak var tabsController: TabsViewController?

    static let sessionKey = "windowID"

    var isSetUp: Bool { !id.isEmpty }

    func setUp(id: String) {
        self.id = id
        tabs = TabStore.forWindow(id)
        rememberIDInSession()
    }

    /// 在這個視窗打開這本（分頁畫面沒開就打開）
    func show(_ notebook: UUID, page: UUID?) {
        tabs.open(notebook, page: page)
        showEditor = true
    }

    /// 系統丟掉視窗時只給 session：記在 session 裡，才知道要忘掉哪個視窗的分頁（AppDelegate）
    private func rememberIDInSession() {
        guard let session = scene?.session, !id.isEmpty else { return }
        var info = session.userInfo ?? [:]
        guard info[Self.sessionKey] as? String != id else { return }
        info[Self.sessionKey] = id
        session.userInfo = info
    }
}

/// 開著的視窗。同一本筆記本只能在一個視窗開著：兩個視窗各改一份，存檔時會互相蓋掉
final class WindowRegistry {
    static let shared = WindowRegistry()

    private(set) var windows: [String: AppWindow] = [:]

    private init() {
        // 視窗被系統收掉（關掉，或在背景太久）：不再算它開著。再打開時會重新登記
        NotificationCenter.default.addObserver(forName: UIScene.didDisconnectNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let scene = note.object as? UIScene else { return }
            for (id, w) in self.windows where w.scene === scene { self.windows[id] = nil }
        }
    }

    /// 新視窗的 id：第一個視窗用 main（沿用原本存的分頁），其他的用新的
    func newWindowID() -> String {
        windows[TabStore.mainWindowID] == nil ? TabStore.mainWindowID : UUID().uuidString
    }

    func window(_ id: String) -> AppWindow? { windows[id] }

    func register(_ w: AppWindow) {
        windows[w.id] = w
        // 重新打開的視窗，分頁裡有別的視窗正開著的筆記本：留在那邊，這裡不開
        for tab in w.tabs.state.tabs where window(holding: tab.notebookID, besides: w.id) != nil {
            w.tabs.close(tab.notebookID)
        }
    }

    func unregister(_ id: String) { windows[id] = nil }

    /// 分頁裡有這本的視窗（besides：不算這個視窗）
    func window(holding notebook: UUID, besides id: String? = nil) -> AppWindow? {
        windows.values.first { $0.id != id && $0.tabs.contains(notebook) }
    }

    /// 把視窗叫到前面
    func bringToFront(_ w: AppWindow) {
        guard let session = w.scene?.session else { return }
        UIApplication.shared.requestSceneSessionActivation(session, userActivity: nil, options: nil, errorHandler: nil)
    }

    /// 從資料庫打開：這本已經在別的視窗開著，就跳到那個視窗切到這本（回傳 true），不在這裡再開一份
    func showElsewhere(_ notebook: UUID, page: UUID?, besides id: String) -> Bool {
        guard let w = window(holding: notebook, besides: id) else { return false }
        bringToFront(w)
        w.show(notebook, page: page)
        return true
    }

    /// 這本要在 id 這個視窗打開：其他視窗開著的話先關掉那邊的分頁（會先存檔）
    func takeAway(_ notebook: UUID, besides id: String?) {
        for w in windows.values where w.id != id && w.tabs.contains(notebook) {
            if let tabs = w.tabsController {
                tabs.closeTabMovedAway(notebook)
            } else {
                w.tabs.close(notebook)
            }
        }
    }

    /// 移到垃圾桶的筆記本（資料夾裡的也算）：每個視窗都關掉（會先存檔，垃圾桶裡的檔案還在）
    func closeTrashed() {
        let visible = Set(LibraryStore.shared.visibleNotebooks.map(\.id))
        for w in windows.values {
            for tab in w.tabs.state.tabs where !visible.contains(tab.notebookID) {
                if let tabs = w.tabsController {
                    tabs.closeTabMovedAway(tab.notebookID)
                } else {
                    w.tabs.close(tab.notebookID)
                }
            }
        }
    }

    /// 匯出讀的是存好的檔案：開著這本的視窗先存檔
    func saveIfOpen(_ notebook: UUID) {
        for w in windows.values { w.tabsController?.saveIfLoaded(notebook) }
    }

    /// 複製資料夾、筆記本讀的是存好的檔案：所有視窗開著的筆記本先存檔
    func saveAllOpen() {
        for w in windows.values { w.tabsController?.saveAllLoaded() }
    }

    /// 「在新視窗打開」：已經在別的視窗開著就跳過去；在 from 這個視窗開著就先關掉這裡的分頁，再開新視窗
    func openInNewWindow(_ notebook: UUID, page: UUID?, from id: String?) {
        if let id, let w = window(holding: notebook, besides: id) {
            bringToFront(w)
            w.show(notebook, page: page)
            return
        }
        takeAway(notebook, besides: nil)
        openNewWindow(notebook, page, id)
    }

    // MARK: - 開新視窗

    /// 開新視窗打開這本（筆記本、頁、從哪個視窗開的）。測試換成不開真的視窗
    lazy var openNewWindow: (UUID, UUID?, String?) -> Void = { [unowned self] notebook, page, from in
        self.requestNewWindow(notebook, page: page, from: from)
    }

    private struct PendingWindow {
        let notebook: UUID
        let page: UUID?
        let from: String?
        let at: Date
    }
    /// 要求開新視窗之後、新視窗出現之前：新視窗出現時打開這本
    private var pending: PendingWindow?
    private static let pendingTimeout: TimeInterval = 8

    private func requestNewWindow(_ notebook: UUID, page: UUID?, from: String?) {
        let request = PendingWindow(notebook: notebook, page: page, from: from, at: Date())
        pending = request
        let options = UIScene.ActivationRequestOptions()
        options.requestingScene = from.flatMap { windows[$0]?.scene }
        // 不帶 NSUserActivity：帶了的話 SwiftUI 會先問開著的視窗要不要接（見 RootView 的 handlesExternalEvents），
        // 一定要新視窗。新視窗出現時從 pending 拿要打開哪一本
        UIApplication.shared.requestSceneSessionActivation(nil, userActivity: nil, options: options) { error in
            DispatchQueue.main.async {
                DebugLog.add("new window failed: \(error.localizedDescription)")
                self.giveBack(request)
            }
        }
        // 一直沒有新視窗：放回原本的視窗，筆記本不能就這樣不見
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pendingTimeout) { [weak self] in
            self?.giveBack(request)
        }
    }

    /// 新視窗沒開成：還沒被拿走的話，在原本的視窗打開
    private func giveBack(_ request: PendingWindow) {
        guard let p = pending, p.at == request.at else { return }
        pending = nil
        guard window(holding: p.notebook) == nil else { return }
        if let from = p.from, let w = windows[from] {
            w.show(p.notebook, page: p.page)
        }
    }

    /// 剛出現的新視窗：有沒有要打開的筆記本
    func takePendingNewWindow() -> (notebook: UUID, page: UUID?)? {
        guard let p = pending else { return nil }
        pending = nil
        guard Date().timeIntervalSince(p.at) < Self.pendingTimeout else { return nil }
        return (p.notebook, p.page)
    }
}

/// 把分頁拖到畫面邊緣放開：開新視窗打開這本。Info.plist 的 NSUserActivityTypes 要有這個 type
enum OpenNotebookActivity {
    static let type = "com.papernote.app.openNotebook"

    static func make(_ notebook: UUID, page: UUID?) -> NSUserActivity {
        let a = NSUserActivity(activityType: type)
        a.title = LibraryStore.shared.notebook(notebook)?.title
        var info: [String: Any] = ["notebook": notebook.uuidString]
        if let page { info["page"] = page.uuidString }
        a.userInfo = info
        // 開著的視窗只接 file:// 開頭的事件（分享進來的檔案）：這個不會被開著的視窗接走，一定開新視窗
        a.targetContentIdentifier = "papernote-notebook:\(notebook.uuidString)"
        return a
    }

    static func parse(_ a: NSUserActivity) -> (notebook: UUID, page: UUID?)? {
        guard a.activityType == type,
              let s = a.userInfo?["notebook"] as? String, let id = UUID(uuidString: s) else { return nil }
        return (id, (a.userInfo?["page"] as? String).flatMap(UUID.init(uuidString:)))
    }
}

/// 所有視窗加起來最多留幾本筆記本在記憶體裡（每本都是整個編輯畫面）。正在看的那本不會被釋放
final class LoadedEditors {
    static let shared = LoadedEditors()

    var limit = 4

    private struct Entry {
        let notebook: UUID
        weak var owner: TabsViewController?
    }
    /// 最近看的在前面
    private var recent: [Entry] = []

    /// 現在留在記憶體裡的（測試用）
    var loaded: [(notebook: UUID, owner: TabsViewController)] {
        recent.compactMap { e in e.owner.map { (notebook: e.notebook, owner: $0) } }
    }

    /// 剛顯示這本：排到最前面。超過上限就釋放最久沒看的（每個視窗正在看的那本不算）
    func touch(_ notebook: UUID, owner: TabsViewController) {
        remove(notebook, owner: owner)
        recent.insert(Entry(notebook: notebook, owner: owner), at: 0)
        var count = recent.count
        for e in recent.reversed() where count > limit {
            guard let o = e.owner, o.shownNotebookID != e.notebook else { continue }
            remove(e.notebook, owner: o)
            o.unload(e.notebook)
            count -= 1
        }
    }

    func remove(_ notebook: UUID, owner: TabsViewController) {
        recent.removeAll { $0.owner == nil || ($0.notebook == notebook && $0.owner === owner) }
    }

    func removeAll(owner: TabsViewController) {
        recent.removeAll { $0.owner == nil || $0.owner === owner }
    }
}

// MARK: - SwiftUI

private struct AppWindowKey: EnvironmentKey {
    static let defaultValue: AppWindow? = nil
}

extension EnvironmentValues {
    /// 這個畫面所在的視窗
    var appWindow: AppWindow? {
        get { self[AppWindowKey.self] }
        set { self[AppWindowKey.self] = newValue }
    }
}

/// 拿到這個 SwiftUI 畫面所在的 UIWindowScene
struct WindowSceneReader: UIViewRepresentable {
    let onScene: (UIWindowScene) -> Void

    func makeUIView(context: Context) -> SceneReaderView {
        let v = SceneReaderView()
        v.isUserInteractionEnabled = false
        v.onScene = onScene
        return v
    }

    func updateUIView(_ v: SceneReaderView, context: Context) {
        v.onScene = onScene
    }

    final class SceneReaderView: UIView {
        var onScene: ((UIWindowScene) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let s = window?.windowScene { onScene?(s) }
        }
    }
}

/// App 層級的事：整個 App 到背景時等存檔寫完、使用者關掉視窗時忘掉它的分頁
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // 所有視窗都不在前景了：背景還沒寫完的筆記本現在寫完，App 可能接著被暫停
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            NotebookSession.finishPendingWrites()
        }
        return true
    }

    /// 使用者關掉視窗（從多工畫面滑掉、按關閉）：那個視窗的分頁不用再記
    func application(_ application: UIApplication, didDiscardSceneSessions sceneSessions: Set<UISceneSession>) {
        for s in sceneSessions {
            if let id = s.userInfo?[AppWindow.sessionKey] as? String { TabStore.forget(windowID: id) }
        }
    }
}
