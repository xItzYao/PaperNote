import XCTest
import PencilKit
@testable import PaperNote

/// 回報的問題（12/30）：放大到最大時筆跡是糊的；套索移動筆跡時，拖的時候也變糊。
/// 看的都是真的顯示在畫面上的那張圖：每一點（pt）的像素要和螢幕一樣多，少了就是被拉大、會糊
final class InkSharpnessTests: XCTestCase {
    private var window: UIWindow!
    private var editor: NotebookViewController!
    private var notebookID: UUID!

    override func setUpWithError() throws {
        let meta = LibraryStore.shared.createNotebook(title: "InkSharpness", folder: nil, paper: .blank, landscape: false)
        notebookID = meta.id
        editor = NotebookViewController(session: try NotebookSession(id: meta.id), initialPageID: nil, onClose: {})
        window = try TestWindow.make()
        window.rootViewController = editor
        window.makeKeyAndVisible()
        editor.view.layoutIfNeeded()
        spin(0.3)
        // 一個「字」：自製筆刷兩筆（頁面內容座標 200…230, 300…330）
        let a = InkStroke(colorHex: "#1A1A1AFF", points: (0...10).map { InkPoint(CGPoint(x: 200 + CGFloat($0) * 3, y: 300 + CGFloat($0) * 3), width: 2) })
        let b = InkStroke(colorHex: "#1A1A1AFF", points: (0...10).map { InkPoint(CGPoint(x: 230 - CGFloat($0) * 3, y: 300 + CGFloat($0) * 3), width: 2) })
        editor.updatePage(0, undoable: false) { $0.ink = [a, b] }
        editor.setTool(.lasso)
    }

    override func tearDown() {
        window.isHidden = true
        window = nil
        editor = nil
        LibraryStore.shared.deleteNotebook(notebookID)
        super.tearDown()
    }

    private func spin(_ t: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }

    private func doc(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        let o = editor.contentOrigin(0)
        return CGPoint(x: o.x + x, y: o.y + y)
    }

    /// 放大 times 倍（1＝頁面剛好滿版），那個字在畫面中間；等清楚的那張畫好
    private func zoom(_ times: CGFloat) {
        let c = editor.canvas
        c.setZoomScale(min(editor.fitZoom * times, c.maximumZoomScale), animated: false)
        let mid = doc(215, 315)
        editor.setVisibleDocOrigin(CGPoint(x: mid.x - c.bounds.width / c.zoomScale / 2, y: mid.y - c.bounds.height / c.zoomScale / 2))
        editor.scrollViewDidEndZooming(c, with: nil, atScale: c.zoomScale)
        let ink = editor.pageViews[editor.pages[0].id]!.inkView
        let deadline = Date().addingTimeInterval(5)
        repeat { spin(0.1) } while ink.isBuilding && Date() < deadline
        spin(0.3)
    }

    /// 螢幕上一個 pt（頁面座標）有幾個像素
    private var screenPixelsPerPoint: CGFloat { editor.traitCollection.displayScale * editor.canvas.zoomScale }

    func testInkIsDrawnAtScreenResolutionAtEveryZoom() throws {
        for times in [1, 2, 4, 6] as [CGFloat] {
            zoom(times)
            let ink = try XCTUnwrap(editor.pageViews[editor.pages[0].id]).inkView
            let shown: CGFloat
            if let image = ink.detailImage, let r = ink.detailRegion {
                shown = CGFloat(image.width) / r.width
                XCTAssertTrue(r.contains(CGPoint(x: 215, y: 315)), "\(times) 倍：清晰範圍蓋住那個字")
                XCTAssertLessThanOrEqual(CGFloat(image.width * image.height), PageInkView.maxBitmapPixels * 1.02, "\(times) 倍：不超過記憶體上限")
            } else {
                let image = try XCTUnwrap(ink.layer.contents.map { $0 as! CGImage })
                shown = CGFloat(image.width) / ink.bounds.width
            }
            print(String(format: "SHARP zoom x%.0f shown=%.2f screen=%.2f", Double(times), Double(shown), Double(screenPixelsPerPoint)))
            XCTAssertGreaterThanOrEqual(shown, screenPixelsPerPoint * 0.98, "放大 \(times) 倍時筆跡要用螢幕的解析度畫")
        }
    }

    private func previewPixelsPerPoint() throws -> CGFloat {
        let l = editor.overlay.lassoPreviewLayer
        XCTAssertFalse(l.isHidden, "拖的時候看到的是預覽圖")
        let image = try XCTUnwrap(l.contents.map { $0 as! CGImage })
        return CGFloat(image.width) / l.frame.width
    }

    func testMovingALassoSelectionStaysSharp() throws {
        for times in [1, 2, 4, 6] as [CGFloat] {
            zoom(times)
            // 圈起來
            let loop = [doc(190, 290), doc(240, 290), doc(240, 340), doc(190, 340), doc(190, 290)]
            let g = TouchPan()
            for (i, p) in loop.enumerated() {
                g.fake = i == 0 ? .began : (i == loop.count - 1 ? .ended : .changed)
                g.point = p
                editor.handleLassoPan(g, p)
            }
            let sel = try XCTUnwrap(editor.lassoSel, "圈到那個字")
            XCTAssertEqual(sel.ink.count, 2)
            // 拖到一半
            let start = CGPoint(x: sel.bounds.midX, y: sel.bounds.midY)
            for (state, dx) in [(UIGestureRecognizer.State.began, CGFloat(0)), (.changed, 3), (.changed, 6)] {
                g.fake = state
                g.point = CGPoint(x: start.x + dx, y: start.y)
                g.moved = CGPoint(x: dx, y: 0)
                editor.handleLassoPan(g, g.point)
            }
            let shown = try previewPixelsPerPoint()
            print(String(format: "SHARP lasso x%.0f shown=%.2f screen=%.2f", Double(times), Double(shown), Double(screenPixelsPerPoint)))
            XCTAssertGreaterThanOrEqual(shown, screenPixelsPerPoint * 0.98, "放大 \(times) 倍時，移動中的筆跡和原本一樣清楚")
            g.fake = .cancelled
            editor.handleLassoPan(g, g.point)
            editor.clearLassoSelection()
        }
    }
}
