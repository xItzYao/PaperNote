import XCTest
@testable import PaperNote

/// 使用者要求（12/16）：可以開好幾個 PaperNote 視窗（不同科開在不同視窗）。
/// 每個視窗有自己的分頁；同一本只能在一個視窗開著（兩邊各改一份，存檔會互相蓋掉）；
/// 筆記本搬到別的視窗之前先存檔
final class MultiWindowTests: XCTestCase {
    private var screens: [UIWindow] = []
    private var appWindows: [AppWindow] = []
    private var ids: [UUID] = []
    private var addedPresets: [UUID] = []
    private var penBefore: UUID?
    private var openNewWindowBefore: ((UUID, UUID?, String?) -> Void)?

    override func setUp() {
        super.setUp()
        penBefore = BrushStore.shared.current(.pen).id
        openNewWindowBefore = WindowRegistry.shared.openNewWindow
    }

    override func tearDown() {
        if let openNewWindowBefore { WindowRegistry.shared.openNewWindow = openNewWindowBefore }
        for w in appWindows {
            w.tabsController?.exitToLibrary()
            WindowRegistry.shared.unregister(w.id)
            TabStore.forget(windowID: w.id)
        }
        for s in screens { s.isHidden = true }
        screens = []
        appWindows = []
        for id in ids { LibraryStore.shared.deleteNotebook(id) }
        for id in addedPresets { BrushStore.shared.remove(id) }
        if let penBefore { BrushStore.shared.select(penBefore) }
        super.tearDown()
    }

    private func spin(_ t: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }

    private func notebook(_ title: String) -> UUID {
        let id = LibraryStore.shared.createNotebook(title: title, folder: nil, paper: .blank, landscape: false).id
        ids.append(id)
        return id
    }

    /// 一個開著的視窗（和 RootView 一樣登記），還在資料庫畫面
    private func appWindow() -> AppWindow {
        let w = AppWindow()
        w.setUp(id: "test-\(UUID().uuidString)")
        WindowRegistry.shared.register(w)
        appWindows.append(w)
        return w
    }

    /// 這個視窗的分頁畫面打開（和 RootView 的 fullScreenCover 一樣）
    private func showTabs(_ w: AppWindow) throws -> TabsViewController {
        let tabs = TabsViewController(store: w.tabs)
        tabs.onExit = { [weak w] in w?.showEditor = false }
        w.tabsController = tabs
        w.showEditor = true
        let screen = try TestWindow.make()
        screens.append(screen)
        screen.rootViewController = tabs
        screen.makeKeyAndVisible()
        tabs.view.layoutIfNeeded()
        spin(0.5)
        return tabs
    }

    /// 改一下這本（加一個表格），還沒存檔
    private func edit(_ editor: NotebookViewController) {
        editor.updatePage(0) {
            $0.elements.append(PageElement(frame: CGRect(x: 60, y: 120, width: 240, height: 96),
                                           content: .table(TableData.make(rows: 2, cols: 2))))
        }
    }

    private func savedElements(_ id: UUID) throws -> Int {
        try NotebookSession(id: id).document.pages[0].elements.count
    }

    func testEachWindowRemembersItsOwnTabs() {
        let a = notebook("A"), b = notebook("B")
        let w1 = appWindow(), w2 = appWindow()
        w1.tabs.open(a, page: nil)
        w2.tabs.open(b, page: nil)
        // 重開 App：每個視窗從自己的存檔讀回來
        XCTAssertEqual(TabStore(windowID: w1.id).state.tabs.map(\.notebookID), [a])
        XCTAssertEqual(TabStore(windowID: w2.id).state.tabs.map(\.notebookID), [b])
        // 第一個視窗用原本的存檔位置：更新前開著的分頁都還在
        XCTAssertEqual(TabStore.storageKey(TabStore.mainWindowID), "tabs.state.v1")
        XCTAssertTrue(TabStore.forWindow(TabStore.mainWindowID) === TabStore.shared)
        // 使用者關掉視窗：那個視窗的分頁不用再記
        TabStore.forget(windowID: w2.id)
        XCTAssertTrue(TabStore(windowID: w2.id).state.tabs.isEmpty)
    }

    func testOpeningANotebookThatIsOpenInAnotherWindowGoesToThatWindow() {
        let a = notebook("A")
        let w1 = appWindow(), w2 = appWindow()
        w2.show(a, page: nil)
        XCTAssertTrue(WindowRegistry.shared.showElsewhere(a, page: nil, besides: w1.id), "在第二個視窗開著：跳過去")
        XCTAssertFalse(w1.tabs.contains(a), "第一個視窗不再開一份")
        XCTAssertTrue(w2.showEditor)
        XCTAssertFalse(WindowRegistry.shared.showElsewhere(a, page: nil, besides: w2.id), "就在這個視窗：照常打開")
    }

    /// 重開 App 時兩個視窗的分頁都有同一本（例如上次存分頁之前就被關掉）：後登記的視窗不開
    func testAWindowComingBackDoesNotOpenANotebookAnotherWindowHas() {
        let a = notebook("A"), b = notebook("B")
        let w1 = appWindow()
        w1.tabs.open(a, page: nil)
        let id = "test-\(UUID().uuidString)"
        let saved = TabStore(windowID: id)
        saved.open(b, page: nil)
        saved.open(a, page: nil)
        let w2 = AppWindow()
        w2.setUp(id: id)
        WindowRegistry.shared.register(w2)
        appWindows.append(w2)
        XCTAssertEqual(w2.tabs.state.tabs.map(\.notebookID), [b])
        XCTAssertTrue(w1.tabs.contains(a))
    }

    func testOpenInNewWindowSavesAndHandsTheNotebookOver() throws {
        let a = notebook("A"), b = notebook("B")
        let w1 = appWindow()
        w1.tabs.open(b, page: nil)
        w1.tabs.open(a, page: nil)
        let tabs = try showTabs(w1)
        let editor = try XCTUnwrap(tabs.shownEditor)
        XCTAssertEqual(editor.session.id, a)
        edit(editor)

        var handedOver: (notebook: UUID, page: UUID?, from: String?)?
        WindowRegistry.shared.openNewWindow = { handedOver = ($0, $1, $2) }
        WindowRegistry.shared.openInNewWindow(a, page: nil, from: w1.id)
        XCTAssertEqual(handedOver?.notebook, a, "開新視窗打開這本")
        XCTAssertEqual(handedOver?.from, w1.id)
        XCTAssertFalse(w1.tabs.contains(a), "原本的視窗關掉這本（同一本只在一個視窗開著）")
        XCTAssertEqual(tabs.shownNotebookID, b, "原本的視窗切到剩下的分頁")
        XCTAssertEqual(try savedElements(a), 1, "交給新視窗之前先存好")

        // 新視窗出現（RootView.claimAndOpen）
        let w2 = appWindow()
        WindowRegistry.shared.takeAway(a, besides: w2.id)
        w2.show(a, page: nil)
        XCTAssertTrue(w2.tabs.contains(a))
        XCTAssertTrue(w2.showEditor)
    }

    /// 最後一個分頁移到新視窗：原本的視窗回到資料庫
    func testMovingTheLastTabAwayGoesBackToTheLibrary() throws {
        let a = notebook("A")
        let w1 = appWindow()
        w1.tabs.open(a, page: nil)
        _ = try showTabs(w1)
        WindowRegistry.shared.openNewWindow = { _, _, _ in }
        WindowRegistry.shared.openInNewWindow(a, page: nil, from: w1.id)
        XCTAssertTrue(w1.tabs.state.tabs.isEmpty)
        XCTAssertFalse(w1.showEditor, "回到資料庫")
    }

    func testTabDraggedFromAnotherWindowMovesHere() throws {
        let a = notebook("A"), b = notebook("B"), c = notebook("C")
        let w1 = appWindow(), w2 = appWindow()
        w1.tabs.open(b, page: nil)
        w1.tabs.open(a, page: nil)
        w2.tabs.open(c, page: nil)
        let tabs1 = try showTabs(w1), tabs2 = try showTabs(w2)
        edit(try XCTUnwrap(tabs1.shownEditor))

        tabs2.adoptTab(a)
        XCTAssertFalse(w1.tabs.contains(a), "從原本的視窗拿走")
        XCTAssertEqual(tabs1.shownNotebookID, b)
        XCTAssertEqual(w2.tabs.state.tabs.map(\.notebookID), [c, a])
        XCTAssertEqual(tabs2.shownNotebookID, a, "搬過來就切到這本")
        XCTAssertEqual(try savedElements(a), 1, "搬走之前先存好")
        XCTAssertEqual(tabs2.shownEditor?.pages[0].elements.count, 1, "這裡打開的是存好的內容")
    }

    func testTrashingANotebookClosesItInEveryWindow() throws {
        let a = notebook("A"), b = notebook("B")
        let w1 = appWindow(), w2 = appWindow()
        w1.tabs.open(b, page: nil)
        w1.tabs.open(a, page: nil)
        let tabs = try showTabs(w1)
        let folder = LibraryStore.shared.createFolder(name: "Folder", parent: nil)
        addTeardownBlock { LibraryStore.shared.deleteFolder(folder.id) }
        let c = notebook("C")
        LibraryStore.shared.moveNotebook(c, to: folder.id)
        w2.tabs.open(c, page: nil)

        LibraryStore.shared.trashNotebook(a)
        LibraryStore.shared.trashFolder(folder.id)
        WindowRegistry.shared.closeTrashed()
        XCTAssertFalse(w1.tabs.contains(a), "移到垃圾桶的筆記本在開著它的視窗也關掉")
        XCTAssertEqual(tabs.shownNotebookID, b)
        XCTAssertFalse(w2.tabs.contains(c), "資料夾移到垃圾桶：裡面的筆記本也關掉")
    }

    /// 在一個視窗的資料庫改名稱：另一個視窗開著的這本，編輯畫面和分頁上的名稱都跟著改
    func testRenamingInTheLibraryRenamesTheOpenNotebook() throws {
        let a = notebook("Before")
        let w1 = appWindow()
        w1.tabs.open(a, page: nil)
        let tabs = try showTabs(w1)
        let editor = try XCTUnwrap(tabs.shownEditor)
        LibraryStore.shared.renameNotebook(a, to: "After")
        XCTAssertEqual(editor.notebookTitleLabel?.text, "After", "編輯畫面上的名稱")
        func all(_ v: UIView) -> [UIView] { v.subviews + v.subviews.flatMap(all) }
        let chip = try XCTUnwrap(all(tabs.view).compactMap { $0 as? TabChip }.first { $0.notebookID == a }, "有這本的分頁")
        XCTAssertTrue(chip.arrangedSubviews.contains { ($0 as? UIButton)?.configuration?.title == "After" }, "分頁上的名稱")
    }

    /// 每一本都是整個編輯畫面：所有視窗加起來只留最近看過的 4 本在記憶體裡，每個視窗正在看的那本不釋放
    func testAllWindowsTogetherKeepAtMostFourNotebooksLoaded() throws {
        let w1 = appWindow(), w2 = appWindow()
        let firstIDs = (0..<3).map { notebook("W1-\($0)") }
        let secondIDs = (0..<3).map { notebook("W2-\($0)") }
        w1.tabs.open(firstIDs[0], page: nil)
        let tabs1 = try showTabs(w1)
        for id in firstIDs.dropFirst() { w1.tabs.open(id, page: nil); spin(0.1) }
        w2.tabs.open(secondIDs[0], page: nil)
        let tabs2 = try showTabs(w2)
        for id in secondIDs.dropFirst() { w2.tabs.open(id, page: nil); spin(0.1) }

        let loaded = LoadedEditors.shared.loaded.filter { $0.owner === tabs1 || $0.owner === tabs2 }
        XCTAssertLessThanOrEqual(loaded.count, LoadedEditors.shared.limit, "兩個視窗加起來最多 4 本")
        XCTAssertEqual(tabs1.shownNotebookID, firstIDs[2])
        XCTAssertTrue(loaded.contains { $0.owner === tabs1 && $0.notebook == firstIDs[2] }, "第一個視窗正在看的那本留著")
        XCTAssertTrue(loaded.contains { $0.owner === tabs2 && $0.notebook == secondIDs[2] }, "第二個視窗正在看的那本留著")
    }

    /// 在一個視窗新增常用筆刷：另一個視窗的常用筆刷那排也多了這支
    func testAddingABrushInOneWindowShowsUpInTheOther() throws {
        let w1 = appWindow(), w2 = appWindow()
        w1.tabs.open(notebook("A"), page: nil)
        w2.tabs.open(notebook("B"), page: nil)
        let here = try XCTUnwrap(try showTabs(w1).shownEditor)
        let there = try XCTUnwrap(try showTabs(w2).shownEditor)
        here.setTool(.pen)
        there.setTool(.pen)

        let added = BrushStore.shared.add(basedOn: BrushStore.shared.current(.pen))
        addedPresets.append(added.id)
        here.applyTool() // 在這個視窗按「＋」：自己重排
        spin(0.8)
        XCTAssertEqual(there.shownPresetIDs, BrushStore.shared.presets(.pen).map(\.id), "另一個視窗的常用筆刷也多了這支")
        XCTAssertEqual(there.appliedToolInputs, there.toolInputs)
    }
}
