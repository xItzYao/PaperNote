import XCTest
import SwiftUI
import PDFKit
import PencilKit
@testable import PaperNote

/// 2026-12-30 要求：可以自訂紙面，用 PDF，或點紙張左下角的筆直接在模板上畫
@MainActor
final class CustomPaperTests: XCTestCase {
    private var dir: URL!
    private var store: PaperStore!
    private var window: UIWindow?
    private var notebooks: [UUID] = []
    /// 放進 App 自己那份清單的紙張（選紙張的小視窗用的是那一份），測完拿掉
    private var sharedPapers: [UUID] = []

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("CustomPaperTests-\(UUID().uuidString)", isDirectory: true)
        store = PaperStore(directory: dir)
    }

    override func tearDown() async throws {
        window?.rootViewController = nil
        window?.isHidden = true
        window = nil
        for id in sharedPapers { PaperStore.shared.remove(id) }
        for id in notebooks { LibraryStore.shared.deleteNotebook(id) }
        sharedPapers = []
        notebooks = []
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: 工具

    private func spin(_ s: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

    /// 每頁整頁塗一種顏色的 PDF
    private func makePDF(_ pages: [(size: CGSize, color: UIColor)], name: String = "Planner") throws -> URL {
        let url = dir.appendingPathComponent("\(name).pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: pages[0].size)).writePDF(to: url) { rc in
            for p in pages {
                rc.beginPage(withBounds: CGRect(origin: .zero, size: p.size), pageInfo: [:])
                p.color.setFill()
                rc.fill(CGRect(origin: .zero, size: p.size))
            }
        }
        return url
    }

    /// 圖片裡某個位置（0…1）的顏色
    private func pixel(_ img: UIImage, at p: CGPoint) throws -> (r: Int, g: Int, b: Int) {
        let cg = try XCTUnwrap(img.cgImage)
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = try XCTUnwrap(CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        // 要的那一點移到 1×1 的畫布上（CGContext 的 y 往上）
        ctx.draw(cg, in: CGRect(x: -(p.x * w).rounded(.down), y: -(h - 1 - (p.y * h).rounded(.down)), width: w, height: h))
        return (Int(px[0]), Int(px[1]), Int(px[2]))
    }

    private func isRed(_ c: (r: Int, g: Int, b: Int)) -> Bool { c.r > 180 && c.g < 90 && c.b < 90 }
    private func isBlue(_ c: (r: Int, g: Int, b: Int)) -> Bool { c.b > 180 && c.r < 90 && c.g < 110 }

    /// 頁面正中間一條很粗的紅線（自製筆刷）
    private func redLine(in size: CGSize) -> InkStroke {
        InkStroke(colorHex: "#FF0000FF", points: stride(from: 0.2, through: 0.8, by: 0.05).map {
            InkPoint(CGPoint(x: size.width * $0, y: size.height / 2), width: 40)
        })
    }

    /// PencilKit 的藍線，在頁面上面四分之一的地方
    private func bluePencilKitLine(in size: CGSize) -> PKDrawing {
        let pts = stride(from: 0.2, through: 0.8, by: 0.05).map {
            PKStrokePoint(location: CGPoint(x: size.width * $0, y: size.height / 4), timeOffset: $0, size: CGSize(width: 30, height: 30),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .blue), path: PKStrokePath(controlPoints: pts, creationDate: Date()))])
    }

    // MARK: 匯入 PDF

    func testOnePageOfAPDFBecomesAPaper() throws {
        let url = try makePDF([(CGSize(width: 595, height: 842), .red), (CGSize(width: 420, height: 300), .blue)])
        let pdf = try ImportedPDF(url: url)
        let paper = try store.add(pdf.document, page: 1, title: pdf.paperTitle(page: 1))

        XCTAssertEqual(paper.size, CGSize(width: 420, height: 300), "大小照 PDF 那一頁")
        XCTAssertEqual(paper.title, "Planner 2", "好幾頁的 PDF：名稱加上頁碼")
        XCTAssertEqual(PDFDocument(url: store.pdfURL(paper))?.pageCount, 1, "只留選的那一頁")
        let preview = try XCTUnwrap(store.preview(paper))
        XCTAssertTrue(isBlue(try pixel(preview, at: CGPoint(x: 0.5, y: 0.5))), "縮圖是選的那一頁")

        // 重開 App 還在
        XCTAssertEqual(PaperStore(directory: dir).papers, [paper])
    }

    func testUnreadableFileIsRefused() throws {
        let url = dir.appendingPathComponent("bad.pdf")
        try Data("不是 PDF".utf8).write(to: url)
        XCTAssertThrowsError(try ImportedPDF(url: url))
        XCTAssertTrue(store.papers.isEmpty)
    }

    /// 用自己的紙張開新筆記本：頁面是那張紙；之後把紙張從清單刪掉，頁面不受影響
    func testNotebookKeepsItsPaperAfterThePaperIsDeleted() throws {
        let pdf = try ImportedPDF(url: makePDF([(CGSize(width: 500, height: 700), .blue)], name: "Cornell"))
        let paper = try PaperStore.shared.add(pdf.document, page: 0, title: pdf.paperTitle(page: 0))
        sharedPapers.append(paper.id)
        XCTAssertEqual(paper.title, "Cornell")
        let meta = LibraryStore.shared.createNotebook(title: "Custom", folder: nil, paper: .custom(paper.id), landscape: false, size: .a4)
        notebooks.append(meta.id)
        PaperStore.shared.remove(paper.id)
        XCTAssertNil(PaperStore.shared.paper(paper.id))

        let session = try NotebookSession(id: meta.id)
        let page = try XCTUnwrap(session.pages.first)
        XCTAssertEqual(session.baseSize(of: page), CGSize(width: 500, height: 700))
        let img = try XCTUnwrap(session.renderThumbnail(pageIndex: 0))
        XCTAssertTrue(isBlue(try pixel(img, at: CGPoint(x: 0.5, y: 0.5))), "頁面上看得到那張紙")
    }

    // MARK: 在模板上畫

    func testDrawingOnABuiltInPaperMakesANewPaper() throws {
        let size = CGSize(width: 516, height: 729)
        let draft = try store.draft(of: .builtIn(.grid), size: size)
        draft.session.document.pages[0].ink = [redLine(in: size)]
        draft.session.drawings[draft.session.pages[0].id] = bluePencilKitLine(in: size)
        XCTAssertTrue(draft.isChanged)
        let paper = try XCTUnwrap(store.save(draft))

        XCTAssertEqual(store.papers, [paper])
        XCTAssertEqual(paper.size, size)
        XCTAssertFalse(FileManager.default.fileExists(atPath: draft.session.directory.path), "暫存的清掉")
        let preview = try XCTUnwrap(store.preview(paper))
        XCTAssertTrue(isRed(try pixel(preview, at: CGPoint(x: 0.5, y: 0.5))), "自製筆刷畫的在紙上")
        XCTAssertTrue(isBlue(try pixel(preview, at: CGPoint(x: 0.5, y: 0.25))), "PencilKit 畫的在紙上")

        // 再打開：之前畫的還可以改，底下還是方格
        let again = try store.draft(of: .custom(paper.id), size: .zero)
        XCTAssertEqual(again.session.pages[0].background, .paper(width: size.width, height: size.height, style: .grid))
        XCTAssertEqual(again.session.pages[0].ink.count, 1)
        XCTAssertEqual(again.session.drawings[again.session.pages[0].id]?.strokes.count, 1)
        XCTAssertFalse(again.isChanged)
        again.session.document.pages[0].ink = []
        let edited = try XCTUnwrap(store.save(again))
        XCTAssertEqual(edited.id, paper.id, "改的是同一張，不會多一張")
        XCTAssertEqual(store.papers, [edited])
        XCTAssertNotEqual(edited.fileName, paper.fileName, "檔名換了：已經用舊版的頁面不會跟著變")
        XCTAssertFalse(isRed(try pixel(XCTUnwrap(store.preview(edited)), at: CGPoint(x: 0.5, y: 0.5))), "擦掉的不見了")
    }

    /// 匯入的 PDF 也可以在上面畫
    func testDrawingOnAnImportedPaper() throws {
        let size = CGSize(width: 400, height: 600)
        let pdf = try ImportedPDF(url: makePDF([(size, .blue)]))
        let paper = try store.add(pdf.document, page: 0, title: "x")
        let draft = try store.draft(of: .custom(paper.id), size: .zero)
        XCTAssertEqual(draft.session.baseSize(of: draft.session.pages[0]), size)
        draft.session.document.pages[0].ink = [redLine(in: size)]
        let edited = try XCTUnwrap(store.save(draft))
        let preview = try XCTUnwrap(store.preview(edited))
        XCTAssertTrue(isRed(try pixel(preview, at: CGPoint(x: 0.5, y: 0.5))), "畫的在上面")
        XCTAssertTrue(isBlue(try pixel(preview, at: CGPoint(x: 0.5, y: 0.2))), "PDF 還在底下")
    }

    func testLeavingATemplateUntouchedAddsNothing() throws {
        let draft = try store.draft(of: .builtIn(.ruled), size: PaperSize.a4.size)
        XCTAssertNil(try store.save(draft))
        XCTAssertTrue(store.papers.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: draft.session.directory.path))
    }

    /// 編輯畫面：頁面相關的按鈕收起來、不能加頁；按完成存成一張紙
    func testTheTemplateEditorSavesWhatWasDrawn() throws {
        let size = PaperSize.a4.size
        let draft = try store.draft(of: .builtIn(.ruled), size: size)
        var saved: CustomPaper?
        var finished = 0
        let vc = PaperTemplateEditorController(draft: draft, store: store) { saved = $0; finished += 1 }
        let w = try TestWindow.make()
        window = w
        w.rootViewController = vc
        w.makeKeyAndVisible()
        vc.view.layoutIfNeeded()
        spin(0.4)
        let editor = vc.editor
        XCTAssertTrue(editor.pageLabel.isHidden)
        XCTAssertTrue((editor.secondaryTopButtons + [editor.favoriteButton]).allSatisfy(\.isHidden), "全部頁面、匯出、我的最愛用不到")
        XCTAssertGreaterThanOrEqual(editor.topBar.convert(editor.topBar.bounds, to: vc.view).minY, 40, "工具列在「取消／完成」下面")
        // 拉過頁面底部：不會出現新增頁面
        let canvas = editor.canvas
        canvas.contentOffset.y = canvas.contentSize.height - canvas.bounds.height + canvas.adjustedContentInset.bottom + 300
        editor.scrollViewDidScroll(canvas)
        XCTAssertTrue(editor.addPagePull.isHidden, "模板只有一頁")
        canvas.contentOffset.y = 0

        editor.updatePage(0) { $0.ink.append(self.redLine(in: size)) }
        TestShots.save(UIGraphicsImageRenderer(bounds: w.bounds).image { _ in w.drawHierarchy(in: w.bounds, afterScreenUpdates: true) },
                       name: "paper-template-editor.png")
        vc.doneTapped()
        XCTAssertEqual(finished, 1)
        let paper = try XCTUnwrap(saved)
        XCTAssertEqual(store.papers, [paper])
        XCTAssertTrue(isRed(try pixel(XCTUnwrap(store.preview(paper)), at: CGPoint(x: 0.5, y: 0.5))))
    }

    // MARK: 選紙張

    /// 選自己的紙張新增頁面；下一次打開預設就是它
    func testAddingAPageWithACustomPaper() throws {
        let pdf = try ImportedPDF(url: makePDF([(CGSize(width: 420, height: 300), .blue)]))
        let paper = try PaperStore.shared.add(pdf.document, page: 0, title: "Wide")
        sharedPapers.append(paper.id)
        let meta = LibraryStore.shared.createNotebook(title: "AddCustom", folder: nil, paper: .grid, landscape: false)
        notebooks.append(meta.id)
        let editor = NotebookViewController(session: try NotebookSession(id: meta.id), initialPageID: nil, onClose: {})
        let w = try TestWindow.make()
        window = w
        w.rootViewController = editor
        w.makeKeyAndVisible()
        editor.view.layoutIfNeeded()
        spin(0.3)

        editor.insertPage(at: 1, paper: .custom(paper.id), landscape: false, size: .a4)
        editor.insertPage(at: 2, paper: .custom(paper.id), landscape: false, size: .a4)
        XCTAssertEqual(editor.pages.count, 3)
        XCTAssertEqual(editor.pages[1].background, .pdf(file: paper.fileName, index: 0))
        XCTAssertEqual(editor.pageFrames[1].size, CGSize(width: 420, height: 300))
        let files = try FileManager.default.contentsOfDirectory(atPath: editor.session.filesURL.path)
        XCTAssertEqual(files, [paper.fileName], "用兩次也只放一份")

        editor.presentPaperPicker(title: "新增頁面", insertAt: 3)
        spin(0.4)
        let host = try XCTUnwrap(editor.presentedViewController as? UIHostingController<PaperPickerOverlay>)
        XCTAssertEqual(host.rootView.choice, .custom(paper.id), "預設是前一頁的那張紙")
        host.rootView.onCancel()
        spin(0.6)
        // 前一頁是方格就選方格
        editor.presentPaperPicker(title: "新增頁面", insertAt: 1)
        spin(0.4)
        XCTAssertEqual((editor.presentedViewController as? UIHostingController<PaperPickerOverlay>)?.rootView.choice, .builtIn(.grid))
    }

    /// 選紙張的小視窗：不同寬度的視窗截圖（CI 上傳，用看的），紙張多的時候也不能超出視窗
    func testPickerFitsNarrowWindows() throws {
        let sizes = [CGSize(width: 595, height: 842), CGSize(width: 842, height: 595), CGSize(width: 300, height: 842), CGSize(width: 595, height: 842)]
        for (i, s) in sizes.enumerated() {
            let pdf = try ImportedPDF(url: makePDF([(s, i.isMultiple(of: 2) ? .systemTeal : .systemOrange)], name: "Paper \(i + 1)"))
            sharedPapers.append(try PaperStore.shared.add(pdf.document, page: 0, title: pdf.paperTitle(page: 0)).id)
        }
        let w = try TestWindow.make()
        window = w
        let full = w.bounds
        for width in [full.width, 507, 375, 320] {
            w.frame = CGRect(x: 0, y: 0, width: width, height: full.height)
            let host = UIHostingController(rootView: PaperPickerOverlay(title: "新增筆記本", confirmTitle: "建立", askName: true,
                                                                        choice: .custom(sharedPapers[3]), landscape: false,
                                                                        onConfirm: { _, _, _, _ in }, onCancel: {}))
            w.rootViewController = host
            w.makeKeyAndVisible()
            host.view.layoutIfNeeded()
            spin(0.6)
            let shot = UIGraphicsImageRenderer(bounds: w.bounds).image { _ in w.drawHierarchy(in: w.bounds, afterScreenUpdates: true) }
            TestShots.save(shot, name: "paper-picker-\(Int(width)).png")
            // 卡片是白的、旁邊是變暗的背景：左右邊緣各留一點
            let y = 0.5
            let left = try pixel(shot, at: CGPoint(x: 4 / width, y: y)), right = try pixel(shot, at: CGPoint(x: 1 - 4 / width, y: y))
            XCTAssertLessThan(left.r, 230, "\(Int(width))pt：左邊看得到背景，卡片沒有超出視窗")
            XCTAssertLessThan(right.r, 230, "\(Int(width))pt：右邊看得到背景，卡片沒有超出視窗")
            guard width < 460 else { continue }
            // 紙張可以滑到卡片邊緣，會蓋住一部分白底：這一直排只要有白的就是卡片
            let inside = try stride(from: 0.4, through: 0.6, by: 0.02).map { try pixel(shot, at: CGPoint(x: 24 / width, y: $0)).r }
            XCTAssertGreaterThan(inside.max() ?? 0, 230, "\(Int(width))pt：卡片用滿視窗的寬度")
        }
    }
}
