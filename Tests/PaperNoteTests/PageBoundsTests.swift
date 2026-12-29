import XCTest
import SwiftUI
@testable import PaperNote

/// 回報的需求：
/// 1. 捲到最後一頁底下就停住；再往上拉出現＋，放開後畫面中間跳出選紙張的小視窗（可以預覽、選直式或橫式）
/// 2. 圖片、筆跡都不能超出頁面
final class PageBoundsTests: XCTestCase {
    /// 這裡測的是 PencilKit 的筆（App 預設用自製筆刷）
    override func invokeTest() { withPencilKitPen { super.invokeTest() } }
    private final class FakePan: UIPanGestureRecognizer {
        var fake: UIGestureRecognizer.State = .possible
        override var state: UIGestureRecognizer.State {
            get { fake }
            set { fake = newValue }
        }
    }

    private var window: UIWindow!
    private var editor: NotebookViewController!
    private var notebookID: UUID!

    override func setUpWithError() throws {
        let meta = LibraryStore.shared.createNotebook(title: "PageBoundsTest", folder: nil, paper: .blank, landscape: false)
        notebookID = meta.id
        let session = try NotebookSession(id: meta.id)
        for _ in 0..<2 { session.document.pages.append(Page(background: .paper(width: 595, height: 842, style: .grid))) }
        session.save()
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

    private var canvas: UIScrollView { editor.canvas }

    private var maxOffsetY: CGFloat {
        max(canvas.contentSize.height + canvas.adjustedContentInset.bottom - canvas.bounds.height, -canvas.adjustedContentInset.top)
    }

    private func pull(by over: CGFloat) {
        canvas.contentOffset.y = maxOffsetY + over
        editor.scrollViewDidScroll(canvas)
    }

    /// 手指放開：捲動畫面問 willEndDragging 放開後要停在哪（拉過頭的話本來是彈回最底下）
    @discardableResult
    private func release() -> CGPoint {
        var target = CGPoint(x: canvas.contentOffset.x, y: maxOffsetY)
        editor.scrollViewWillEndDragging(canvas, withVelocity: .zero, targetContentOffset: &target)
        return target
    }

    // MARK: 最後一頁

    func testScrollingStopsAtTheBottomOfTheLastPage() throws {
        canvas.contentOffset.y = maxOffsetY
        let last = try XCTUnwrap(editor.pageFrames.last)
        let bottom = editor.visibleDocRect().maxY
        XCTAssertLessThanOrEqual(bottom - last.maxY, editor.docPadding + 1, "最後一頁底下不能再有一大段空白")
    }

    private var picker: UIHostingController<PaperPickerOverlay>? {
        editor.presentedViewController as? UIHostingController<PaperPickerOverlay>
    }

    /// 等小視窗關掉（淡出動畫）
    private func waitForPickerToClose() {
        let deadline = Date().addingTimeInterval(2)
        while picker != nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    func testPullingALittleAddsABlankPageLikeTheLastOne() throws {
        let last = try XCTUnwrap(editor.pages.last)
        let size = editor.session.baseSize(of: last)
        let n = editor.pages.count
        pull(by: NotebookViewController.addPagePullThreshold + 20)
        XCTAssertFalse(editor.addPagePull.isHidden, "拉過頭要出現＋")
        XCTAssertEqual(editor.addPagePull.stage, .blankPage)
        let offset = canvas.contentOffset.y
        let target = release()
        XCTAssertEqual(target.y, offset, accuracy: 0.5, "放開時不彈回舊的底部（新的一頁已經加在那裡），停在原地")
        XCTAssertEqual(canvas.contentOffset.y, offset, accuracy: 0.5, "加頁的時候畫面不跳")
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        XCTAssertNil(picker, "還沒拉到選單的距離，不跳小視窗")
        XCTAssertEqual(editor.pages.count, n + 1, "放開就多一頁")
        XCTAssertEqual(editor.currentPageIndex, n, "接著捲到新的一頁")
        guard case let .paper(w, h, style) = try XCTUnwrap(editor.pages.last).background else { return XCTFail("要是紙張") }
        XCTAssertEqual(CGSize(width: w, height: h), size, "和上一頁一樣大")
        XCTAssertEqual(style, .blank, "是空白紙，不照抄上一頁的格線")
    }

    func testPullingBackBeforeLettingGoPicksTheNearerStage() {
        pull(by: NotebookViewController.addPagePullMenuThreshold + 10)
        XCTAssertEqual(editor.addPagePull.stage, .paperPicker)
        pull(by: NotebookViewController.addPagePullThreshold + 10)
        XCTAssertEqual(editor.addPagePull.stage, .blankPage, "拉回來就只加空白頁")
        pull(by: 30)
        XCTAssertEqual(editor.addPagePull.stage, .none)
    }

    func testPullingFurtherOpensThePaperPicker() throws {
        pull(by: NotebookViewController.addPagePullMenuThreshold + 20)
        XCTAssertFalse(editor.addPagePull.isHidden, "拉過頭要出現＋")
        XCTAssertEqual(editor.addPagePull.stage, .paperPicker)
        release()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let host = try XCTUnwrap(picker, "放開要跳出選紙張的小視窗")
        XCTAssertEqual(host.modalPresentationStyle, .overFullScreen, "小視窗疊在頁面上，旁邊看得到頁面")
        // 預設是最後一頁的紙張和方向
        XCTAssertEqual(host.rootView.choice, .builtIn(.grid))
        XCTAssertFalse(host.rootView.landscape)
        // 點旁邊取消：不會加頁
        let n = editor.pages.count
        host.rootView.onCancel()
        waitForPickerToClose()
        XCTAssertNil(picker, "點旁邊要關掉小視窗")
        XCTAssertEqual(editor.pages.count, n)
    }

    func testShortPullDoesNotAddAPage() {
        pull(by: 30)
        XCTAssertFalse(editor.addPagePull.isHidden, "拉一點點就看得到＋")
        XCTAssertEqual(editor.addPagePull.stage, .none)
        let n = editor.pages.count
        release()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertNil(picker, "沒拉夠不會跳出小視窗")
        XCTAssertEqual(editor.pages.count, n, "沒拉夠不會加頁")
    }

    func testChoosingInThePickerAddsThatPaperAtTheEnd() throws {
        editor.presentPaperPicker(title: "新增頁面", insertAt: editor.pages.count)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let host = try XCTUnwrap(picker)
        let n = editor.pages.count
        host.rootView.onConfirm("", .builtIn(.dotted), true, .a4)
        waitForPickerToClose()
        XCTAssertEqual(editor.pages.count, n + 1)
        XCTAssertEqual(editor.pages.last?.background, .paper(width: 842, height: 595, style: .dotted), "橫式＝寬邊在上")
        XCTAssertNil(picker, "選好就關掉")
    }

    func testChoosingAPaperSize() {
        editor.insertPage(at: editor.pages.count, style: .ruled, landscape: false, size: .b5)
        XCTAssertEqual(editor.pages.last?.background, .paper(width: 516, height: 729, style: .ruled), "B5 是 182 × 257 mm")
        editor.insertPage(at: editor.pages.count, style: .grid, landscape: true, size: .letter)
        XCTAssertEqual(editor.pages.last?.background, .paper(width: 792, height: 612, style: .grid), "Letter 橫式")
    }

    func testSizeOptionsDefaultToTheNeighbouringPage() {
        // A4 的頁：選項就是 A4／B5／Letter，預設 A4
        let a4 = editor.paperSizeOptions(like: editor.pages[0])
        XCTAssertEqual(a4.options.map(\.title), ["A4", "B5", "Letter"])
        XCTAssertEqual(a4.selected, 0)
        // 不是常見大小的頁（像匯入的 PDF）：最前面多一個「同第 N 頁」，預設選它
        editor.insertPage(at: 1, style: .blank, landscape: false, size: PaperSize(title: "x", size: CGSize(width: 700, height: 1000)))
        let odd = editor.paperSizeOptions(like: editor.pages[1])
        XCTAssertEqual(odd.options.first?.title, "同第 2 頁")
        XCTAssertEqual(odd.options.first?.size, CGSize(width: 700, height: 1000))
        XCTAssertEqual(odd.selected, 0)
    }

    func testNewNotebookUsesTheChosenSize() throws {
        let meta = LibraryStore.shared.createNotebook(title: "SizeTest", folder: nil, paper: .dotted, landscape: true, size: .b5)
        defer { LibraryStore.shared.deleteNotebook(meta.id) }
        let s = try NotebookSession(id: meta.id)
        XCTAssertEqual(s.document.pages.first?.background, .paper(width: 729, height: 516, style: .dotted))
    }

    func testAddingAPageBeforeThisPage() {
        let first = editor.pages[0].id
        editor.insertPage(at: 0, style: .ruled, landscape: false)
        XCTAssertEqual(editor.pages[0].background, .paper(width: 595, height: 842, style: .ruled))
        XCTAssertEqual(editor.pages[1].id, first, "原本的第一頁往後移")
    }

    func testPaperPreviewsShowTheirPaper() {
        func inkedPixels(_ img: UIImage) -> Int {
            guard let cg = img.cgImage else { return 0 }
            let w = cg.width, h = cg.height
            var px = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return (0..<(w * h)).filter { px[$0 * 4] < 250 || px[$0 * 4 + 2] < 250 }.count
        }
        let a4 = PaperSize.a4.size
        XCTAssertEqual(inkedPixels(PageRenderer.paperPreview(.blank, size: a4)), 0, "空白紙沒有線")
        for s in [PaperStyle.ruled, .grid, .dotted] {
            XCTAssertGreaterThan(inkedPixels(PageRenderer.paperPreview(s, size: a4)), 0, "\(s.title) 的預覽要看得到紙上的線或點")
        }
        let land = PageRenderer.paperPreview(.ruled, size: PaperSize.oriented(a4, landscape: true))
        XCTAssertGreaterThan(land.size.width, land.size.height, "橫式預覽是橫的")
    }

    // MARK: 不超出頁面

    func testDraggedImageStaysOnThePage() throws {
        let img = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 150)).image { _ in
            UIColor.red.setFill()
            UIRectFill(CGRect(x: 0, y: 0, width: 200, height: 150))
        }
        editor.insertImage(img, jpeg: true, at: CGPoint(x: editor.pageFrames[0].midX, y: editor.pageFrames[0].midY))
        let ref = try XCTUnwrap(editor.selected)
        let start = try XCTUnwrap(editor.pages[0].elements.first).frame
        let o = editor.contentOrigin(0)
        let grab = CGPoint(x: start.midX + o.x, y: start.midY + o.y)
        let g = FakePan(target: nil, action: nil)
        // 往左上拖到頁面外很遠的地方
        for (i, d) in [CGFloat(0), -300, -900].enumerated() {
            g.fake = i == 0 ? .began : (i == 2 ? .ended : .changed)
            editor.handleElementPan(g, CGPoint(x: grab.x + d, y: grab.y + d))
        }
        guard case let (pi, ei)? = editor.locate(ref) else { return XCTFail("圖片不見了") }
        let frame = editor.pages[pi].elements[ei].frame.offsetBy(dx: editor.contentOrigin(pi).x, dy: editor.contentOrigin(pi).y)
        XCTAssertTrue(editor.pageFrames[pi].insetBy(dx: -0.5, dy: -0.5).contains(frame), "圖片要留在頁面裡：\(frame) 頁面 \(editor.pageFrames[pi])")
    }

    func testLassoMovedInkStaysOnThePage() throws {
        editor.updatePage(0) {
            $0.ink = [InkStroke(colorHex: "#1A1A1AFF", points: (0...10).map { InkPoint(CGPoint(x: 100 + CGFloat($0) * 10, y: 300), width: 2) })]
        }
        editor.setTool(.lasso)
        let o = editor.contentOrigin(0)
        func doc(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: o.x + x, y: o.y + y) }
        func drag(_ pts: [CGPoint]) {
            let g = FakePan(target: nil, action: nil)
            for (i, p) in pts.enumerated() {
                g.fake = i == 0 ? .began : (i == pts.count - 1 ? .ended : .changed)
                editor.handleLassoPan(g, p)
            }
        }
        drag([doc(80, 280), doc(220, 280), doc(220, 320), doc(80, 320), doc(80, 282), doc(81, 281)])
        XCTAssertNotNil(editor.lassoSel)
        // 往右拖到頁面外
        drag([doc(150, 300), doc(900, 300), doc(2000, 300)])
        let s = try XCTUnwrap(editor.pages.flatMap(\.ink).first)
        let pi = try XCTUnwrap(editor.pages.firstIndex { !$0.ink.isEmpty })
        let b = InkGeometry.bounds(of: s).offsetBy(dx: editor.contentOrigin(pi).x, dy: editor.contentOrigin(pi).y)
        XCTAssertLessThanOrEqual(b.maxX, editor.pageFrames[pi].maxX + 3, "套索移動的筆跡不能超出頁面")
    }

    func testInkIsClippedToThePage() throws {
        let v = try XCTUnwrap(editor.pageViews[editor.pages[0].id])
        XCTAssertTrue(v.inkView.clipsToBounds, "頁面外的筆跡不畫")
        // 寫的時候也只畫在起點那一頁
        let start = CGPoint(x: editor.pageFrames[0].maxX - 10, y: editor.pageFrames[0].midY)
        editor.setTool(.pen)
        editor.inkBegan(.init(point: start, force: 0.5))
        let expected = editor.pagesContainer.convert(editor.pageFrames[0], to: editor.liveInkView)
        let clip = try XCTUnwrap(editor.liveInkView.clip)
        XCTAssertEqual(clip.minX, expected.minX, accuracy: 0.5)
        XCTAssertEqual(clip.maxX, expected.maxX, accuracy: 0.5)
        editor.inkEnded(cancelled: true)
    }
}
