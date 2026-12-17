import XCTest
import PencilKit
@testable import PaperNote

/// 回報的問題：螢光筆可以畫到頁面外面（原子筆超出頁面的部分看不到）。
/// PencilKit 畫的一筆放開後會加上遮罩、只顯示頁面裡的部分；但螢光筆畫得接近直線時會被拉直，
/// 「停住變直線」也會換成一條新的線，換上去的新筆跡沒有遮罩
final class InkStaysOnPageTests: XCTestCase {
    private var window: UIWindow!
    private var editor: NotebookViewController!
    private var notebookID: UUID!
    private var originalPreset: BrushPreset!

    override func setUpWithError() throws {
        let meta = LibraryStore.shared.createNotebook(title: "InkStaysOnPage", folder: nil, paper: .blank, landscape: false)
        notebookID = meta.id
        editor = NotebookViewController(session: try NotebookSession(id: meta.id), initialPageID: nil, onClose: {})
        window = try TestWindow.make()
        window.rootViewController = editor
        window.makeKeyAndVisible()
        editor.view.layoutIfNeeded()
        spin(0.3)
        editor.setTool(.highlighter)
        originalPreset = BrushStore.shared.current(.highlighter)
        var p = originalPreset!
        p.dashed = false
        BrushStore.shared.update(p)
    }

    override func tearDown() {
        BrushStore.shared.update(originalPreset)
        window.isHidden = true
        window = nil
        editor = nil
        LibraryStore.shared.deleteNotebook(notebookID)
        super.tearDown()
    }

    private func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private var highlighter: BrushPreset { BrushStore.shared.current(.highlighter) }

    /// 模擬用 PencilKit 的螢光筆畫一筆（文件座標）
    private func draw(_ pts: [CGPoint]) {
        editor.canvasViewDidBeginUsingTool(editor.canvas)
        var d = editor.canvas.drawing
        d.strokes.append(ShapeRecognizer.makeStroke(points: pts, preset: highlighter))
        editor.canvas.drawing = d
        editor.canvasViewDidEndUsingTool(editor.canvas)
        spin(0.3)
    }

    /// 筆跡在畫面上看得到的範圍（文件座標）：有遮罩的只算遮罩裡面
    private func visibleBounds(_ s: PKStroke) -> CGRect {
        guard let m = s.mask else { return s.renderBounds }
        return s.renderBounds.intersection(m.bounds.applying(s.transform))
    }

    private func assertInkInsidePage(file: StaticString = #filePath, line: UInt = #line) {
        let page = editor.pageFrames[0]
        let strokes = editor.canvas.drawing.strokes
        XCTAssertFalse(strokes.isEmpty, "沒有筆跡", file: file, line: line)
        for s in strokes {
            let v = visibleBounds(s)
            XCTAssertTrue(page.insetBy(dx: -1, dy: -1).contains(v),
                          "筆跡畫到頁面外：看得到的範圍 \(v)，頁面 \(page)", file: file, line: line)
        }
    }

    /// 螢光筆畫一條直線，超出頁面右邊：拉直之後，超出的部分也要遮掉
    func testStraightenedHighlightStopsAtThePageEdge() {
        let f = editor.pageFrames[0]
        let pts = (0...40).map { CGPoint(x: f.maxX - 240 + CGFloat($0) * 8, y: f.minY + 200 + ($0 % 2 == 0 ? 0.5 : -0.5)) }
        draw(pts)
        XCTAssertEqual(editor.canvas.drawing.strokes.count, 1)
        assertInkInsidePage()
    }

    /// 彎彎的螢光筆（不會被拉直）超出頁面：本來就會遮掉，改完照樣
    func testWavyHighlightStopsAtThePageEdge() {
        let f = editor.pageFrames[0]
        let pts = (0...40).map { CGPoint(x: f.maxX - 240 + CGFloat($0) * 8, y: f.minY + 300 + sin(CGFloat($0) / 2) * 25) }
        draw(pts)
        XCTAssertEqual(editor.canvas.drawing.strokes.count, 1)
        assertInkInsidePage()
    }

    /// 螢光筆停住變直線，直線拉到頁面外：換上去的直線也只顯示頁面裡的部分
    func testHoldToLineHighlightStopsAtThePageEdge() {
        let f = editor.pageFrames[0]
        let y = f.minY + 400
        let hand = (0...40).map { CGPoint(x: f.maxX - 240 + CGFloat($0) * 8, y: y + sin(CGFloat($0)) * 3) }
        let end = CGPoint(x: f.maxX + 80, y: y)
        editor.canvasViewDidBeginUsingTool(editor.canvas)
        editor.holdToShape.hold(hand)
        editor.holdToShape.move(end)
        // PencilKit 把手繪那一筆放進筆跡
        var d = editor.canvas.drawing
        d.strokes.append(ShapeRecognizer.makeStroke(points: hand + [end], preset: highlighter))
        editor.canvas.drawing = d
        editor.canvasViewDidEndUsingTool(editor.canvas)
        editor.holdToShape.end(end, cancelled: false)
        spin(2.0)
        XCTAssertEqual(editor.canvas.drawing.strokes.count, 1, "手繪那一筆換成一條直線")
        assertInkInsidePage()
    }
}
