import SwiftUI
import UIKit
import PDFKit
import UniformTypeIdentifiers

/// 選紙張：畫面中間的小視窗，可以預覽每種紙、選直式或橫式；點旁邊取消。
/// 內建四種，也可以匯入 PDF 當紙張，或點紙張左下角的筆，在紙上畫自己的模板（見 PaperStore）。
/// 新增筆記本、新增頁面（拉過最後一頁、在此頁前／後新增）都用這個
struct PaperPickerOverlay: View {
    let title: String
    let confirmTitle: String
    /// 要不要輸入名稱（新增筆記本）
    let askName: Bool
    @State var choice: PaperChoice
    @State var landscape: Bool
    /// 可以選的大小（新增頁面時，旁邊那頁不是 A4／B5／Letter 的話，最前面多一個「同第 N 頁」）
    var sizes: [PaperSize] = PaperSize.presets
    @State var sizeIndex = 0
    let onConfirm: (_ name: String, _ paper: PaperChoice, _ landscape: Bool, _ size: PaperSize) -> Void
    let onCancel: () -> Void

    @ObservedObject private var store = PaperStore.shared
    @State private var name = ""
    @State private var appeared = false
    @State private var importing = false
    /// 匯入的 PDF 有好幾頁：選一頁
    @State private var choosingPage: ImportedPDF?
    @State private var draft: PaperDraft?
    @State private var renaming: CustomPaper?
    @State private var newName = ""
    @State private var deleting: CustomPaper?
    @State private var errorMessage: String?

    var body: some View {
        ZStack {
            Color.black.opacity(appeared ? 0.3 : 0)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: onCancel)
                .accessibilityIdentifier("paperPickerBackdrop")
            alerts(card)
                .scaleEffect(appeared ? 1 : 0.92)
                .opacity(appeared ? 1 : 0)
        }
        .onAppear { withAnimation(.easeOut(duration: 0.18)) { appeared = true } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf], onCompletion: importPDF)
        .sheet(item: $choosingPage) { pdf in
            PDFPagePicker(pdf: pdf, onPick: { add(pdf, page: $0) }, onCancel: { choosingPage = nil })
        }
        .fullScreenCover(item: $draft) { d in
            PaperTemplateEditor(draft: d, onFinish: { saved in
                draft = nil
                if let saved { choice = .custom(saved.id) }
            })
            .ignoresSafeArea()
        }
    }

    /// 選的是自己的紙張：大小照它自己的
    private var customPaper: CustomPaper? {
        if case let .custom(id) = choice { return store.paper(id) }
        return nil
    }

    /// 內建的紙張現在選的大小和方向
    private var previewSize: CGSize {
        PaperSize.oriented(sizes[min(sizeIndex, sizes.count - 1)].size, landscape: landscape)
    }

    /// 縮圖的框：長邊 92pt，照紙張比例
    private static func thumbnailFrame(_ s: CGSize) -> CGSize {
        let k = 92 / max(s.width, s.height, 1)
        return CGSize(width: max(20, s.width * k), height: max(20, s.height * k))
    }

    private static let cardPadding: CGFloat = 22

    private var card: some View {
        VStack(spacing: 18) {
            Text(title).font(.headline)
            if askName {
                TextField(L("筆記本名稱"), text: $name)
                    .textFieldStyle(.roundedBorder)
            }
            VStack(spacing: 10) {
                HStack {
                    Text(L("紙張")).font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    Button { importing = true } label: { Label(L("匯入 PDF"), systemImage: "doc.badge.plus") }
                        .font(.subheadline)
                }
                // 放得下就置中，紙張多了改成左右滑
                ViewThatFits(in: .horizontal) {
                    paperRow
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) { paperRow }
                            // 捲動的範圍到卡片的邊緣
                            .contentMargins(.horizontal, Self.cardPadding, for: .scrollContent)
                            .padding(.horizontal, -Self.cardPadding)
                            .onAppear { proxy.scrollTo(choice) }
                            .onChange(of: choice) { _, c in withAnimation { proxy.scrollTo(c) } }
                    }
                }
            }
            VStack(spacing: 18) {
                Picker(L("大小"), selection: $sizeIndex) {
                    ForEach(sizes.indices, id: \.self) { i in Text(sizes[i].title).tag(i) }
                }
                .pickerStyle(.segmented)
                Picker(L("方向"), selection: $landscape) {
                    Label(L("直式"), systemImage: "rectangle.portrait").tag(false)
                    Label(L("橫式"), systemImage: "rectangle").tag(true)
                }
                .pickerStyle(.segmented)
            }
            .disabled(customPaper != nil)
            .opacity(customPaper == nil ? 1 : 0.4)
            HStack {
                Button(L("取消"), action: onCancel)
                Spacer()
                Button(confirmTitle) {
                    onConfirm(name.trimmingCharacters(in: .whitespacesAndNewlines), choice, landscape, sizes[min(sizeIndex, sizes.count - 1)])
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(Self.cardPadding)
        .frame(maxWidth: 460)
        // 陰影只給背景：給整張卡片的話，裡面的輸入框、按鈕也各自有陰影
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color(.systemBackground))
            .shadow(color: .black.opacity(0.2), radius: 24, y: 8))
        .padding(.horizontal, 12)
    }

    // MARK: 紙張

    private var paperRow: some View {
        HStack(alignment: .bottom, spacing: 0) {
            ForEach(PaperStyle.allCases) { s in
                thumbnail(.builtIn(s), title: s.title, image: PageRenderer.paperPreview(s, size: previewSize), size: previewSize)
            }
            ForEach(store.papers) { p in
                thumbnail(.custom(p.id), title: p.title, image: store.preview(p), size: p.size)
                    .contextMenu {
                        Button { newName = p.title; renaming = p } label: { Label(L("重新命名"), systemImage: "pencil") }
                        Button(role: .destructive) { deleting = p } label: { Label(L("刪除"), systemImage: "trash") }
                    }
            }
        }
        .padding(.vertical, 8)
        .animation(.easeInOut(duration: 0.15), value: landscape)
        .animation(.easeInOut(duration: 0.15), value: sizeIndex)
    }

    /// 一張紙的縮圖：點一下選它，點左下角的筆在上面畫
    private func thumbnail(_ paper: PaperChoice, title: String, image: UIImage?, size: CGSize) -> some View {
        let selected = choice == paper
        let frame = Self.thumbnailFrame(size)
        return VStack(spacing: 6) {
            Button { choice = paper } label: {
                Image(uiImage: image ?? UIImage())
                    .resizable()
                    .frame(width: frame.width, height: frame.height)
                    .background(Color.white)
                    .overlay(RoundedRectangle(cornerRadius: 3)
                        .stroke(selected ? Color.accentColor : Color.gray.opacity(0.35), lineWidth: selected ? 3 : 1))
                    .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("紙張 \(title)"))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .overlay(alignment: .bottomLeading) {
                Button { edit(paper) } label: {
                    Image(systemName: "pencil.circle.fill")
                        .font(.system(size: 22))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(Color.white, Color.accentColor)
                        // 按得到的範圍比圖示大一點
                        .padding(7)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: -13, y: 13)
                .accessibilityLabel(L("編輯紙張 \(title)"))
            }
            Text(title)
                .font(.caption)
                .lineLimit(1)
                .foregroundStyle(selected ? Color.accentColor : Color.primary)
                .frame(maxWidth: max(frame.width, 56))
                .onTapGesture { choice = paper }
                .accessibilityHidden(true)
        }
        // 選取的粗框、左下角的筆稍微超出紙張：算在這張紙裡，捲到它的時候才不會被切掉
        .padding(.horizontal, 7)
        .id(paper)
    }

    private func alerts(_ content: some View) -> some View {
        content
            .alert(L("重新命名"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { p in
                TextField(L("名稱"), text: $newName)
                Button(L("取消"), role: .cancel) {}
                Button(L("確定")) { store.rename(p.id, to: newName) }
            }
            .alert(L("刪除這張紙？"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { p in
                Button(L("取消"), role: .cancel) {}
                Button(L("刪除"), role: .destructive) {
                    if choice == .custom(p.id) { choice = .builtIn(.blank) }
                    store.remove(p.id)
                }
            } message: { p in
                Text(L("「\(p.title)」會從紙張清單拿掉，已經用這張紙的頁面不受影響。"))
            }
            .alert(L("無法使用這張紙"), isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button(L("好"), role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
    }

    private func edit(_ paper: PaperChoice) {
        choice = paper
        do {
            draft = try store.draft(of: paper, size: previewSize)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func importPDF(_ result: Result<URL, Error>) {
        do {
            let pdf = try ImportedPDF(url: result.get())
            if pdf.document.pageCount == 1 {
                add(pdf, page: 0)
            } else {
                // 等選檔案的視窗收起來，再跳出選頁面
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { choosingPage = pdf }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func add(_ pdf: ImportedPDF, page: Int) {
        choosingPage = nil
        do {
            choice = .custom(try store.add(pdf.document, page: page, title: pdf.paperTitle(page: page)).id)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// 匯入當紙張的 PDF
final class ImportedPDF: Identifiable {
    let id = UUID()
    let document: PDFDocument
    private let title: String
    /// 縮圖在背景畫，用自己的一份：同一份 PDF 不能兩個執行緒一起用
    private let forThumbnails: PDFDocument?
    private let queue = DispatchQueue(label: "PaperNote.paper.thumbs", qos: .userInitiated)
    private let cache = NSCache<NSNumber, UIImage>()

    /// 有密碼、讀不出來就丟錯誤
    init(url: URL) throws {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        // 整個讀進來：離開這裡之後就不能再讀那個檔案了
        guard let data = try? Data(contentsOf: url), let pdf = PDFDocument(data: data) else { throw LibraryError.unreadablePDF }
        if pdf.isLocked { throw LibraryError.lockedPDF }
        guard pdf.pageCount > 0 else { throw LibraryError.unreadablePDF }
        document = pdf
        title = url.deletingPathExtension().lastPathComponent
        forThumbnails = pdf.pageCount > 1 ? PDFDocument(data: data) : nil
    }

    /// 紙張的名稱：檔名；好幾頁的再加頁碼
    func paperTitle(page: Int) -> String { document.pageCount > 1 ? "\(title) \(page + 1)" : title }

    func thumbnail(_ index: Int) async -> UIImage? {
        if let img = cache.object(forKey: NSNumber(value: index)) { return img }
        return await withCheckedContinuation { done in
            queue.async { [self] in
                let img = forThumbnails?.page(at: index).map { PaperStore.thumbnail($0, longSide: 360) }
                if let img { cache.setObject(img, forKey: NSNumber(value: index)) }
                done.resume(returning: img)
            }
        }
    }
}

/// 好幾頁的 PDF：選一頁當紙張
private struct PDFPagePicker: View {
    let pdf: ImportedPDF
    let onPick: (Int) -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 16)], spacing: 16) {
                    ForEach(0..<pdf.document.pageCount, id: \.self) { i in
                        Button { onPick(i) } label: { PDFPageThumbnail(pdf: pdf, index: i) }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L("第 \(i + 1) 頁"))
                    }
                }
                .padding(16)
            }
            .navigationTitle(L("選一頁當紙張"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("取消"), action: onCancel) }
            }
        }
    }
}

private struct PDFPageThumbnail: View {
    let pdf: ImportedPDF
    let index: Int
    @State private var image: UIImage?

    var body: some View {
        VStack(spacing: 6) {
            Image(uiImage: image ?? UIImage())
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(height: 170)
                .frame(maxWidth: .infinity)
                .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
            Text("\(index + 1)").font(.caption).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .task { image = await pdf.thumbnail(index) }
    }
}

extension PageRenderer {
    /// 紙張的縮圖（和真的頁面用同一套畫法）；size 是頁面大小（點）
    static func paperPreview(_ style: PaperStyle, size page: CGSize) -> UIImage {
        // 整數大小，邊緣才不會有半透明的像素
        let size = CGSize(width: (page.width / 4).rounded(), height: (page.height / 4).rounded())
        let fmt = UIGraphicsImageRendererFormat()
        fmt.opaque = true
        return UIGraphicsImageRenderer(size: size, format: fmt).image { rc in
            let ctx = rc.cgContext
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            ctx.scaleBy(x: size.width / page.width, y: size.height / page.height)
            let full = CGRect(origin: .zero, size: page)
            drawPaper(style, in: full, visible: full, ctx: ctx)
        }
    }
}

extension NotebookViewController {
    /// 打開選紙張的小視窗，選好後在 index 插入新頁面。預設是參考頁（前一頁）的紙張與方向
    func presentPaperPicker(title: String, insertAt index: Int) {
        guard !pages.isEmpty else { return }
        let ref = pages[min(max(0, index - 1), pages.count - 1)]
        var paper = PaperChoice.builtIn(.blank)
        if case let .paper(_, _, s) = ref.background { paper = .builtIn(s) }
        if let p = PaperStore.shared.paper(usedBy: ref) { paper = .custom(p.id) }
        let size = session.baseSize(of: ref)
        let sizes = paperSizeOptions(like: ref)
        // 關掉之後：剛才編輯模板時換過筆刷、設定的話，這裡的工具列跟上
        let close: () -> Void = { [weak self] in
            guard let self else { return }
            self.dismiss(animated: true) { [weak self] in self?.followToolInputs() }
        }
        let picker = PaperPickerOverlay(title: title, confirmTitle: L("新增"), askName: false, choice: paper,
                                        landscape: size.width > size.height, sizes: sizes.options, sizeIndex: sizes.selected,
                                        onConfirm: { [weak self] _, paper, l, size in
                                            close()
                                            self?.insertPage(at: index, paper: paper, landscape: l, size: size)
                                        },
                                        onCancel: close)
        let h = UIHostingController(rootView: picker)
        h.modalPresentationStyle = .overFullScreen
        h.modalTransitionStyle = .crossDissolve
        h.view.backgroundColor = .clear
        present(h, animated: false)
    }

    /// 新增頁面可以選的大小：A4／B5／Letter；旁邊那頁（例如匯入的 PDF）不是這三種的話，最前面多一個「同第 N 頁」並預設選它
    func paperSizeOptions(like ref: Page) -> (options: [PaperSize], selected: Int) {
        let size = PaperSize.oriented(session.baseSize(of: ref), landscape: false)
        if let i = PaperSize.presets.firstIndex(where: { abs($0.size.width - size.width) < 2 && abs($0.size.height - size.height) < 2 }) {
            return (PaperSize.presets, i)
        }
        let n = (pageIndex(of: ref.id) ?? 0) + 1
        return ([PaperSize(title: L("同第 \(n) 頁"), size: size)] + PaperSize.presets, 0)
    }

    /// 在 index 插入選好的紙張。自己的紙張照它自己的大小
    func insertPage(at index: Int, paper: PaperChoice, landscape: Bool, size: PaperSize) {
        switch paper {
        case let .builtIn(style):
            insertPage(at: index, style: style, landscape: landscape, size: size)
        case let .custom(id):
            guard let p = PaperStore.shared.paper(id) else { return }
            do {
                insertPage(at: index, background: try PaperStore.shared.install(p, inNotebook: session.directory))
            } catch {
                showToast(error.localizedDescription)
            }
        }
    }

    /// 在 index 插入一頁：大小照選的（沒指定就和參考頁一樣），方向照選的（直式＝窄邊在上）
    func insertPage(at index: Int, style: PaperStyle, landscape: Bool, size paper: PaperSize? = nil, scroll: Bool = true) {
        guard !pages.isEmpty else { return }
        let ref = pages[min(max(0, index - 1), pages.count - 1)]
        let s = PaperSize.oriented(paper?.size ?? session.baseSize(of: ref), landscape: landscape)
        insertPage(at: index, background: .paper(width: s.width, height: s.height, style: style), scroll: scroll)
    }

    private func insertPage(at index: Int, background: PageBackground, scroll: Bool = true) {
        let newPage = Page(background: background)
        let at = min(max(0, index), pages.count)
        performLayoutChange {
            session.document.pages.insert(newPage, at: at)
        }
        if scroll { scrollToPage(at, animated: true) }
    }
}
