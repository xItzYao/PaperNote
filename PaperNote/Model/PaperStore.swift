import UIKit
import Combine
import PDFKit
import PencilKit

/// 自己的紙張：匯入的 PDF 其中一頁，或在紙上畫出來的模板。
/// 每張紙存成一頁的 PDF；用在筆記本時 PDF 複製進那本的 files/，頁面就是一般的 PDF 頁
/// （舊版 App、匯出的 .papernote、雲端備份都照樣能用）。之後再改紙張或刪掉，已經加的頁不受影響
struct CustomPaper: Codable, Equatable, Identifiable {
    let id: UUID
    var title: String
    var width: CGFloat
    var height: CGFloat
    /// 改過幾次：每次內容改了 PDF 就換檔名，用舊版的頁面不會跟著變
    var version = 1

    var size: CGSize { CGSize(width: width, height: height) }
    var fileName: String { "paper-\(id.uuidString)-\(version).pdf" }

    /// 筆記本裡的 PDF 檔名是哪一張紙（改過幾次都算同一張）
    static func paperID(ofFile name: String) -> UUID? {
        guard name.hasPrefix("paper-") else { return nil }
        return UUID(uuidString: String(name.dropFirst("paper-".count).prefix(36)))
    }
}

/// 選紙張時選到的：內建的四種，或自己的
enum PaperChoice: Hashable {
    case builtIn(PaperStyle)
    case custom(UUID)
}

/// 正在編輯的模板。在暫存資料夾裡改，按「完成」才存回去（PaperStore.save）
final class PaperDraft: Identifiable {
    let id = UUID()
    /// 改的是自己的哪一張；nil＝從內建的紙張開始畫，存成新的一張
    let paper: CustomPaper?
    let title: String
    let session: NotebookSession
    private let original: (page: Page?, ink: Data)

    fileprivate init(paper: CustomPaper?, title: String, session: NotebookSession) {
        self.paper = paper
        self.title = title
        self.session = session
        original = (session.pages.first, Self.inkSignature(session))
    }

    /// 和打開時比，有沒有改過（畫布上的筆跡要先存進 session）
    var isChanged: Bool { session.pages.first != original.page || Self.inkSignature(session) != original.ink }

    private static func inkSignature(_ s: NotebookSession) -> Data {
        (s.pages.first.flatMap { s.drawings[$0.id] } ?? PKDrawing()).contentSignature
    }

    func discard() { try? FileManager.default.removeItem(at: session.directory) }
}

final class PaperStore: ObservableObject {
    static let shared = PaperStore()
    static let folderName = "Papers"
    static let indexName = "papers.json"

    @Published private(set) var papers: [CustomPaper] = []
    let directory: URL
    private var indexURL: URL { directory.appendingPathComponent(Self.indexName) }
    private let fm = FileManager.default
    private let previews = NSCache<NSString, UIImage>()

    init(directory: URL? = nil) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.directory = directory ?? support.appendingPathComponent(Self.folderName, isDirectory: true)
        try? fm.createDirectory(at: self.directory, withIntermediateDirectories: true)
        reload()
    }

    /// 啟動時、從雲端還原（合併進磁碟上的檔案）之後讀
    func reload() {
        guard let data = try? Data(contentsOf: indexURL), let saved = try? JSONDecoder().decode([CustomPaper].self, from: data) else {
            papers = []
            return
        }
        papers = saved.filter { fm.fileExists(atPath: pdfURL($0).path) }
    }

    private func persist() throws {
        try JSONEncoder().encode(papers).write(to: indexURL, options: .atomic)
    }

    func paper(_ id: UUID) -> CustomPaper? { papers.first { $0.id == id } }

    func pdfURL(_ p: CustomPaper) -> URL { directory.appendingPathComponent(p.fileName) }

    /// 畫出來的模板可以再編輯的內容（和筆記本的資料夾一樣）；匯入的 PDF 還沒編輯過就沒有
    private func sourceURL(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString, isDirectory: true) }

    /// 這一頁用的是不是自己的紙張（刪掉的不算）
    func paper(usedBy page: Page) -> CustomPaper? {
        guard case let .pdf(file, _) = page.background, let id = CustomPaper.paperID(ofFile: file) else { return nil }
        return paper(id)
    }

    // MARK: 匯入 PDF

    /// PDF 的其中一頁變成一張紙
    func add(_ pdf: PDFDocument, page index: Int, title: String) throws -> CustomPaper {
        guard let source = pdf.page(at: index), let page = source.copy() as? PDFPage else { throw LibraryError.unreadablePDF }
        let size = NotebookSession.displaySize(of: source)
        let paper = CustomPaper(id: UUID(), title: title.isEmpty ? nextTitle() : title, width: size.width, height: size.height)
        let one = PDFDocument()
        one.insert(page, at: 0)
        // 頁面背景不畫註解（見 PDFMarkupImport）：註解直接畫進頁面
        guard one.write(to: pdfURL(paper), withOptions: [.burnInAnnotationsOption: true]) else { throw LibraryError.unreadablePDF }
        papers.append(paper)
        try persist()
        return paper
    }

    // MARK: 改名、刪除

    func rename(_ id: UUID, to name: String) {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let i = papers.firstIndex(where: { $0.id == id }) else { return }
        papers[i].title = title
        try? persist()
    }

    /// 已經用這張紙的頁面不受影響（每本裡都有自己的一份）
    func remove(_ id: UUID) {
        guard let i = papers.firstIndex(where: { $0.id == id }) else { return }
        let p = papers.remove(at: i)
        try? persist()
        try? fm.removeItem(at: pdfURL(p))
        try? fm.removeItem(at: sourceURL(id))
    }

    /// 我的紙張 1、我的紙張 2…（不和已經有的重複）
    private func nextTitle() -> String {
        let used = Set(papers.map(\.title))
        var n = 1
        while used.contains(L("我的紙張 \(n)")) { n += 1 }
        return L("我的紙張 \(n)")
    }

    // MARK: 編輯模板

    /// 打開一張紙來畫。內建的紙張用 size 這個大小
    func draft(of choice: PaperChoice, size: CGSize) throws -> PaperDraft {
        let dir = fm.temporaryDirectory.appendingPathComponent("paper-draft-\(UUID().uuidString)", isDirectory: true)
        do {
            var paper: CustomPaper?
            let title: String
            switch choice {
            case let .builtIn(style):
                title = style.title
                try NotebookSession.writeDocument(NotebookDocument(pages: [Page(background: .paper(width: size.width, height: size.height, style: style))]), to: dir)
            case let .custom(id):
                guard let p = self.paper(id) else { throw LibraryError.unreadablePDF }
                paper = p
                title = p.title
                if fm.fileExists(atPath: NotebookSession.documentURL(in: sourceURL(id)).path) {
                    try fm.copyItem(at: sourceURL(id), to: dir)
                } else {
                    try NotebookSession.writeDocument(NotebookDocument(pages: [Page(background: try install(p, inNotebook: dir))]), to: dir)
                }
            }
            return PaperDraft(paper: paper, title: title, session: try NotebookSession(id: UUID(), directory: dir))
        } catch {
            try? fm.removeItem(at: dir)
            throw error
        }
    }

    /// 編輯完存起來，回傳存好的紙張。什麼都沒改就不存（內建的回傳 nil）。
    /// 丟錯誤（例如空間不夠）時 draft 還在，可以再存一次
    func save(_ draft: PaperDraft) throws -> CustomPaper? {
        guard draft.isChanged, let page = draft.session.pages.first else {
            draft.discard()
            return draft.paper
        }
        let session = draft.session
        session.save()
        NotebookSession.finishPendingWrites(in: session.directory)
        let size = session.fullSize(of: page)
        let old = draft.paper.flatMap { self.paper($0.id) }
        var paper = old ?? CustomPaper(id: UUID(), title: nextTitle(), width: size.width, height: size.height)
        if old != nil { paper.version += 1 }
        paper.width = size.width
        paper.height = size.height
        try Self.writePDF(of: page, session: session, to: pdfURL(paper))
        // 可以再編輯的內容。先放好新的才換掉舊的，中途失敗舊的還在
        let source = sourceURL(paper.id)
        let fresh = directory.appendingPathComponent("new-\(paper.id.uuidString)", isDirectory: true)
        try? fm.removeItem(at: fresh)
        try fm.copyItem(at: session.directory, to: fresh)
        try? fm.removeItem(at: source)
        try fm.moveItem(at: fresh, to: source)
        if let i = papers.firstIndex(where: { $0.id == paper.id }) { papers[i] = paper } else { papers.append(paper) }
        try persist()
        if let old { try? fm.removeItem(at: pdfURL(old)) }
        draft.discard()
        return paper
    }

    /// 模板畫成一頁 PDF：格線、文字、自製筆刷的筆跡是向量；PencilKit 的筆跡只能是點陣圖，照放大時也清楚的解析度畫
    private static func writePDF(of page: Page, session: NotebookSession, to url: URL) throws {
        let bounds = CGRect(origin: .zero, size: session.fullSize(of: page))
        try UIGraphicsPDFRenderer(bounds: bounds).writePDF(to: url) { rc in
            rc.beginPage()
            let ctx = rc.cgContext
            PageRenderer.drawPageWithoutInk(page, session: session, in: ctx)
            ctx.saveGState()
            ctx.translateBy(x: page.insets.left, y: page.insets.top)
            let area = bounds.offsetBy(dx: -page.insets.left, dy: -page.insets.top)
            if let drawing = session.drawings[page.id], !drawing.strokes.isEmpty {
                // 只畫有筆跡的範圍：檔案小，解析度也可以高一點
                let r = drawing.bounds.insetBy(dx: -4, dy: -4).intersection(area)
                if !r.isNull, r.width > 0, r.height > 0 {
                    PageRenderer.inkImage(drawing, rect: r, scale: min(8, sqrt(PageInkView.maxBitmapPixels / (r.width * r.height)))).draw(in: r)
                }
            }
            InkRenderer.draw(page.ink, in: ctx)
            ctx.restoreGState()
        }
    }

    // MARK: 用在筆記本

    /// 把這張紙的 PDF 放進筆記本（已經有就不用再放一份），回傳頁面背景
    func install(_ p: CustomPaper, inNotebook dir: URL) throws -> PageBackground {
        let files = dir.appendingPathComponent("files", isDirectory: true)
        let to = files.appendingPathComponent(p.fileName)
        if !fm.fileExists(atPath: to.path) {
            try fm.createDirectory(at: files, withIntermediateDirectories: true)
            try fm.copyItem(at: pdfURL(p), to: to)
        }
        return .pdf(file: p.fileName, index: 0)
    }

    /// 選紙張時的縮圖
    func preview(_ p: CustomPaper) -> UIImage? {
        if let img = previews.object(forKey: p.fileName as NSString) { return img }
        guard let page = PDFDocument(url: pdfURL(p))?.page(at: 0) else { return nil }
        let img = Self.thumbnail(page, longSide: 300)
        previews.setObject(img, forKey: p.fileName as NSString)
        return img
    }

    /// PDF 其中一頁的縮圖（白底）；longSide 是長邊的像素
    static func thumbnail(_ page: PDFPage, longSide: CGFloat) -> UIImage {
        let size = NotebookSession.displaySize(of: page)
        let k = longSide / max(size.width, size.height, 1)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = true
        let out = CGSize(width: max(1, (size.width * k).rounded()), height: max(1, (size.height * k).rounded()))
        return UIGraphicsImageRenderer(size: out, format: fmt).image { rc in
            rc.cgContext.scaleBy(x: out.width / size.width, y: out.height / size.height)
            PageRenderer.drawBackground(BackgroundSnapshot(fullSize: size, insets: PageInsets(), baseSize: size, paper: nil, pdfPage: page.pageRef,
                                                           pdfTransform: NotebookSession.displayTransform(for: page), highlights: []),
                                        in: rc.cgContext)
        }
    }
}
