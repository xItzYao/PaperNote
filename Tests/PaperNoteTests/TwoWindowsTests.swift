import XCTest
@testable import PaperNote

/// 使用者要求（12/16）：可以開好幾個 PaperNote 視窗，不同科開在不同視窗。
/// 兩個視窗同時開著時，各自的筆記本不能互相影響（測試裡兩個視窗接在同一個 window scene 上）
final class TwoWindowsTests: XCTestCase {
    private var first: UIWindow!
    private var second: UIWindow?
    private var ids: [UUID] = []
    private var customInkBefore = false
    private var penBefore: UUID?
    private var highlighterBefore: UUID?

    override func setUpWithError() throws {
        customInkBefore = EditorSettings.shared.customInk
        EditorSettings.shared.customInk = true
        penBefore = BrushStore.shared.current(.pen).id
        highlighterBefore = BrushStore.shared.current(.highlighter).id
        // 原子筆（自製筆刷）
        if !BrushStore.shared.current(.pen).style.usesCustomInk,
           let ballpoint = BrushStore.shared.presets(.pen).first(where: { $0.style.usesCustomInk }) {
            BrushStore.shared.select(ballpoint.id)
        }
        first = try TestWindow.make()
    }

    override func tearDown() {
        first.isHidden = true
        second?.isHidden = true
        first = nil
        second = nil
        for id in ids { LibraryStore.shared.deleteNotebook(id) }
        if let penBefore { BrushStore.shared.select(penBefore) }
        if let highlighterBefore { BrushStore.shared.select(highlighterBefore) }
        EditorSettings.shared.customInk = customInkBefore
        super.tearDown()
    }

    private func spin(_ t: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }

    /// 在 window 裡打開一本新的筆記本
    private func openEditor(in window: UIWindow, title: String) throws -> NotebookViewController {
        let meta = LibraryStore.shared.createNotebook(title: title, folder: nil, paper: .blank, landscape: false)
        ids.append(meta.id)
        let editor = NotebookViewController(session: try NotebookSession(id: meta.id), initialPageID: nil, onClose: {})
        window.rootViewController = editor
        window.makeKeyAndVisible()
        editor.view.layoutIfNeeded()
        spin(0.5)
        return editor
    }

    private func secondWindow() throws -> UIWindow {
        let w = try TestWindow.make()
        second = w
        return w
    }

    private func writeOneStroke(_ editor: NotebookViewController) {
        let o = editor.contentOrigin(0)
        let start = CGPoint(x: o.x + 120, y: o.y + 200)
        editor.inkBegan(.init(point: start, force: 0.5))
        editor.inkMoved((1...30).map { i -> InkCaptureRecognizer.Sample in
            .init(point: CGPoint(x: start.x + CGFloat(i) * 3, y: start.y + sin(CGFloat(i) / 4) * 8), force: 0.5)
        })
        editor.inkEnded(cancelled: false)
    }

    /// 寫完馬上關掉（或切走）這個視窗：另一個視窗還開著，App 沒有要退到背景，退到背景的只有這個視窗。
    /// 剛寫的要在這時候就存好：視窗關掉之後，1.5 秒後的自動存檔不會再跑
    func testWindowGoingAwaySavesWhatWasJustWritten() throws {
        let editor = try openEditor(in: first, title: "Closing window")
        editor.setTool(.pen)
        writeOneStroke(editor)
        let written = editor.pages[0].ink.count
        XCTAssertGreaterThan(written, 0, "寫進第一頁")

        let scene = try XCTUnwrap(first.windowScene)
        NotificationCenter.default.post(name: UIScene.willDeactivateNotification, object: scene)
        defer { NotificationCenter.default.post(name: UIScene.didActivateNotification, object: scene) }
        NotebookSession.finishPendingWrites()
        XCTAssertEqual(try NotebookSession(id: editor.session.id).document.pages[0].ink.count, written,
                       "視窗退到背景時，剛寫的那一筆要已經存好")
    }

    /// 一個視窗用筆、另一個視窗（後來）換到螢光筆：用筆的視窗寫出來還是筆，不能變成另一個視窗的螢光筆
    func testEachWindowWritesWithItsOwnBrush() throws {
        let penEditor = try openEditor(in: first, title: "Pen window")
        penEditor.setTool(.pen)
        let highlighterEditor = try openEditor(in: try secondWindow(), title: "Highlighter window")
        highlighterEditor.setTool(.highlighter)
        let pen = BrushStore.shared.current(.pen)
        XCTAssertNotEqual(pen.colorHex, BrushStore.shared.current(.highlighter).colorHex, "筆和螢光筆的顏色不一樣才分得出來")

        XCTAssertTrue(penEditor.customInkActive, "用筆的視窗還是原子筆（自製筆刷）")
        writeOneStroke(penEditor)
        let stroke = try XCTUnwrap(penEditor.pages[0].ink.last, "寫進第一頁")
        XCTAssertEqual(stroke.colorHex, pen.colorHex, "用筆的視窗寫出來是筆的顏色")
    }

    /// 在一個視窗換了筆刷：另一個視窗的工具列和筆要跟上，不用等切分頁。
    /// 換筆刷的這個視窗不重排工具列（常用筆刷會捲回去、跳出來的小視窗會被關掉）
    func testBrushChangeInOneWindowShowsUpInTheOther() throws {
        let here = try openEditor(in: first, title: "Changing here")
        here.setTool(.pen)
        let there = try openEditor(in: try secondWindow(), title: "Following")
        there.setTool(.pen)
        let target = try XCTUnwrap(BrushStore.shared.presets(.pen).first { $0.id != BrushStore.shared.current(.pen).id },
                                   "要有另一支筆可以換")
        let stripHere = try XCTUnwrap(here.presetStrip), stripThere = try XCTUnwrap(there.presetStrip)

        here.selectPreset(target.id)
        XCTAssertEqual(BrushStore.shared.current(.pen).id, target.id)
        spin(0.8)
        XCTAssertEqual(there.appliedToolInputs, there.toolInputs, "另一個視窗的工具列和筆跟上了")
        XCTAssertTrue(here.presetStrip === stripHere, "換筆刷的這個視窗不重排常用筆刷")
        XCTAssertTrue(there.presetStrip === stripThere, "只換了選哪一支：另一個視窗原地更新，不用整列重排")
    }
}
