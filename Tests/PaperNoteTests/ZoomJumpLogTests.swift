import XCTest
@testable import PaperNote

/// 縮放途中頁面跳的除錯紀錄（實機才做得出來的跳動，從紀錄看是哪一格、跳多少、當時幾個觸碰）
final class ZoomJumpLogTests: XCTestCase {
    private var window: UIWindow!
    private var editor: NotebookViewController!
    private var notebookID: UUID!

    override func setUpWithError() throws {
        let meta = LibraryStore.shared.createNotebook(title: "ZoomJumpLog", folder: nil, paper: .blank, landscape: false)
        notebookID = meta.id
        editor = NotebookViewController(session: try NotebookSession(id: meta.id), initialPageID: nil, onClose: {})
        window = try TestWindow.make()
        window.rootViewController = editor
        window.makeKeyAndVisible()
        editor.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    }

    override func tearDown() {
        window.isHidden = true
        window = nil
        editor = nil
        LibraryStore.shared.deleteNotebook(notebookID)
        super.tearDown()
    }

    /// 除錯紀錄：縮放途中手指底下的頁面一格內突然偏掉就記一行；平順的縮放、觸碰數變了只記觸碰數
    func testAPageJumpDuringAPinchIsLogged() {
        let c = editor.canvas
        c.zoomScale = editor.fitZoom * 2
        func jumps() -> Int { DebugLog.text.components(separatedBy: "zoom: jump").count - 1 }
        let before = jumps()
        let fingers = CGPoint(x: c.contentOffset.x + 400, y: c.contentOffset.y + 300)
        editor.zoomTrace.pinchMoved(to: fingers, touches: 2, began: true)
        editor.zoomTrace.pinchMoved(to: CGPoint(x: fingers.x + 3, y: fingers.y + 2), touches: 2, began: false)
        XCTAssertEqual(jumps(), before, "頁面跟著手指：不記")
        // 第三個觸碰碰到螢幕：兩指中點換了，不算頁面跳
        editor.zoomTrace.pinchMoved(to: CGPoint(x: fingers.x + 90, y: fingers.y - 60), touches: 3, began: false)
        XCTAssertEqual(jumps(), before)
        XCTAssertTrue(DebugLog.text.contains("zoom: touches 2->3"))
        // 手指沒動，頁面在畫面上往左跳了 120pt：手指底下（畫布座標）多了 120
        editor.zoomTrace.pinchMoved(to: CGPoint(x: fingers.x + 90 + 120, y: fingers.y - 60), touches: 3, began: false)
        XCTAssertEqual(jumps(), before + 1, "頁面一格跳了 120pt：記下來")
    }
}
