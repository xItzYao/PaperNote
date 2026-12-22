import XCTest
@testable import PaperNote

/// 縮放時左右置中的留白改變，程式不再把頁面拉回範圍內（縮放途中的跳動用 PinchJumpUITests 真的縮放來測：
/// 單元測試裡沒有手指在螢幕上，系統自己就會把頁面拉回範圍內）。這裡確認拉回範圍內原本的用途還在
final class PinchFollowsFingersTests: XCTestCase {
    private var window: UIWindow!
    private var editor: NotebookViewController!
    private var notebookID: UUID!

    override func setUpWithError() throws {
        let meta = LibraryStore.shared.createNotebook(title: "PinchFollowsFingers", folder: nil, paper: .blank, landscape: false)
        notebookID = meta.id
        editor = NotebookViewController(session: try NotebookSession(id: meta.id), initialPageID: nil, onClose: {})
        window = try TestWindow.make()
        window.rootViewController = editor
        window.makeKeyAndVisible()
        editor.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        editor.setTool(.pen)
    }

    override func tearDown() {
        window.isHidden = true
        window = nil
        editor = nil
        LibraryStore.shared.deleteNotebook(notebookID)
        super.tearDown()
    }

    /// 離開擴展頁面：四周的留白收回去，畫面不能停在留白裡（拉回範圍內原本的用途，改完照樣）
    func testLeavingPageResizeStillPullsTheViewBackOntoThePage() {
        let c = editor.canvas
        editor.setTool(.pageResize)
        let room = c.contentInset.top
        XCTAssertGreaterThan(room, 100, "擴展頁面時上面留了空間")
        c.contentOffset = CGPoint(x: c.contentOffset.x, y: -room + 20)
        editor.setTool(.pen)
        XCTAssertEqual(c.contentInset.top, 0)
        XCTAssertGreaterThanOrEqual(c.contentOffset.y, -0.5, "留白收回去了：畫面拉回頁面上")
    }
}
