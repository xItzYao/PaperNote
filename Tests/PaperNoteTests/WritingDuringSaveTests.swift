import XCTest
@testable import PaperNote

/// 回報的問題（12/16）：原子筆寫字有時候（大約兩成）會卡一下才出現筆畫。
/// 除錯紀錄：寫字中每次卡住都在上一筆寫完 1.5 秒後，卡 0.27～0.34 秒：自動存檔在主執行緒把整本
/// （自製筆刷的每一個點）編成 JSON 再寫檔。停筆一下、剛好那時候下筆，觸碰要排隊等存檔做完，整筆一起冒出來
/// （47 點的一筆，開始和結束只差 4ms）。切分頁也會先存檔：寫完切分頁卡了 585ms
final class WritingDuringSaveTests: XCTestCase {
    private var window: UIWindow!
    private var ids: [UUID] = []
    private var customInkBefore = false
    private var penBefore: UUID?

    override func setUpWithError() throws {
        customInkBefore = EditorSettings.shared.customInk
        EditorSettings.shared.customInk = true
        penBefore = BrushStore.shared.current(.pen).id
        // 原子筆（自製筆刷）
        if !BrushStore.shared.current(.pen).style.usesCustomInk,
           let ballpoint = BrushStore.shared.presets(.pen).first(where: { $0.style.usesCustomInk }) {
            BrushStore.shared.select(ballpoint.id)
        }
        window = try TestWindow.make()
    }

    override func tearDown() {
        (window.rootViewController as? TabsViewController)?.exitToLibrary()
        window.isHidden = true
        window = nil
        for id in ids {
            TabStore.shared.close(id)
            LibraryStore.shared.deleteNotebook(id)
        }
        if let penBefore { BrushStore.shared.select(penBefore) }
        EditorSettings.shared.customInk = customInkBefore
        super.tearDown()
    }

    private func spin(_ t: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }

    /// 寫了很多頁的一本（只用原子筆）：12 頁，每頁 300 筆、每筆 40 點
    private func fullNotebook(_ title: String) throws -> UUID {
        let meta = LibraryStore.shared.createNotebook(title: title, folder: nil, paper: .ruled, landscape: false)
        ids.append(meta.id)
        let session = try NotebookSession(id: meta.id)
        var pages = [session.document.pages[0]]
        for _ in 1..<12 { pages.append(Page(background: .paper(width: 595, height: 842, style: .ruled))) }
        for k in pages.indices {
            pages[k].ink = (0..<300).map { i in
                let x = CGFloat(30 + (i % 30) * 18), y = CGFloat(40 + (i / 30) * 70)
                return InkStroke(colorHex: "#1A1A1AFF", points: (0..<40).map {
                    InkPoint(CGPoint(x: x + sin(CGFloat($0) / 3) * 6 + CGFloat(k) * 0.01, y: y + CGFloat($0) * 0.9), width: 1.2)
                })
            }
        }
        session.document.pages = pages
        session.save()
        return meta.id
    }

    /// 用原子筆在第一頁下面寫一筆（和 Pencil 一樣經過 inkBegan／inkMoved／inkEnded）
    private func writeOneStroke(_ editor: NotebookViewController) {
        let o = editor.contentOrigin(0)
        let start = CGPoint(x: o.x + 120, y: o.y + 760)
        editor.inkBegan(.init(point: start, force: 0.5))
        editor.inkMoved((1...30).map { i -> InkCaptureRecognizer.Sample in
            .init(point: CGPoint(x: start.x + CGFloat(i) * 3, y: start.y + sin(CGFloat(i) / 4) * 8), force: 0.5)
        })
        editor.inkEnded(cancelled: false)
    }

    /// 主執行緒有空就記一下時間；兩次之間隔最久的那一次就是卡最久的時候
    private final class StallMeter {
        private(set) var longest: TimeInterval = 0
        private var last = CACurrentMediaTime()
        func tick() {
            let now = CACurrentMediaTime()
            longest = max(longest, now - last)
            last = now
        }
    }

    /// 跑 run loop seconds 秒，回傳這段時間主執行緒最長卡住多久（每 5ms 的計時器兩次觸發之間最長隔多久）
    private func longestStall(running seconds: TimeInterval) -> TimeInterval {
        let meter = StallMeter()
        let timer = Timer(timeInterval: 0.005, repeats: true) { _ in meter.tick() }
        RunLoop.main.add(timer, forMode: .common)
        spin(seconds)
        timer.invalidate()
        meter.tick()
        return meter.longest
    }

    /// 寫一筆、停筆：1.5 秒後的自動存檔不能卡住主執行緒（卡住的那段時間下筆，筆畫要等存檔做完才出現）
    func testAutosaveAfterAPauseDoesNotHoldUpThePen() throws {
        let id = try fullNotebook("Autosave")
        let editor = NotebookViewController(session: try NotebookSession(id: id), initialPageID: nil, onClose: {})
        window.rootViewController = editor
        window.makeKeyAndVisible()
        editor.view.layoutIfNeeded()
        spin(1)
        editor.setTool(.pen)
        XCTAssertTrue(editor.customInkActive, "原子筆用自製筆刷寫")

        writeOneStroke(editor)
        let count = editor.pages[0].ink.count
        XCTAssertGreaterThan(count, 300, "寫進第一頁")
        // 寫完那一筆的畫面更新先過去，再量涵蓋自動存檔（寫完 1.5 秒後）的這一段
        spin(0.8)
        let stall = longestStall(running: 1.6)
        print("AUTOSAVE longest stall=\(Int(stall * 1000))ms")
        XCTAssertLessThan(stall, 0.15, "停筆後自動存檔，主執行緒卡了 \(Int(stall * 1000))ms：這時候下筆，筆畫要等存檔做完才出現")

        // 自動存檔真的有存：從磁碟重新打開，剛寫的那一筆在
        XCTAssertEqual(try NotebookSession(id: id).document.pages[0].ink.count, count, "自動存檔有存到剛寫的那一筆")
    }

    /// 切到 id 那一本（和點分頁一樣），回傳到畫面畫好為止花的時間
    private func switchTab(to id: UUID, _ tabs: TabsViewController) -> TimeInterval {
        let t = CACurrentMediaTime()
        TabStore.shared.open(id, page: nil)
        tabs.view.layoutIfNeeded()
        CATransaction.flush()
        return CACurrentMediaTime() - t
    }

    /// 寫完馬上切到別的分頁：切走的那一本要存檔，但切換不能等整本編碼完
    func testSwitchingTabsRightAfterWritingIsQuick() throws {
        let a = try fullNotebook("A")
        let b = LibraryStore.shared.createNotebook(title: "B", folder: nil, paper: .blank, landscape: false).id
        ids.append(b)
        TabStore.shared.open(b, page: nil)
        TabStore.shared.open(a, page: nil)
        let tabs = TabsViewController()
        window.rootViewController = tabs
        window.makeKeyAndVisible()
        tabs.view.layoutIfNeeded()
        spin(0.5)
        // 兩本都打開過（第一次打開要從磁碟讀，不算在切換裡）
        _ = switchTab(to: b, tabs)
        _ = switchTab(to: a, tabs)
        spin(0.5)
        let editor = try XCTUnwrap(tabs.shownEditor)
        XCTAssertEqual(editor.session.id, a)
        editor.setTool(.pen)
        XCTAssertTrue(editor.customInkActive)

        writeOneStroke(editor)
        let count = editor.pages[0].ink.count
        let t = switchTab(to: b, tabs)
        print("AUTOSAVE tab switch after writing=\(Int(t * 1000))ms")
        XCTAssertEqual(tabs.shownNotebookID, b)
        XCTAssertLessThan(t, 0.15, "寫完馬上切分頁花了 \(Int(t * 1000))ms")

        XCTAssertEqual(try NotebookSession(id: a).document.pages[0].ink.count, count, "切走的那一本有存到剛寫的那一筆")
    }
}
