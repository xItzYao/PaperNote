import XCTest
import UIKit
@testable import PaperNote

/// 2026-12-16 回報：iPad 視窗化縮小時，工具列有些工具擠在一起（例如線條粗細）。
/// 不同寬度的視窗、每個工具：兩列工具列上的按鈕和文字都要保持原本的大小、不能疊在一起，
/// 也不能跑到視窗外面（放不下時要能左右捲動看到）。
/// 在模擬器上跑時，每個寬度的工具列截圖存到電腦的 ~/toolbar-shots（CI 上傳成 artifact）：有問題的地方框紅色
final class NarrowWindowToolbarTests: XCTestCase {
    private var window: UIWindow!
    private var ids: [UUID] = []
    private var addedPresets: [UUID] = []
    private var penBefore: UUID?
    private var pixelEraserBefore = false

    override func setUpWithError() throws {
        window = try TestWindow.make()
        penBefore = BrushStore.shared.current(.pen).id
        pixelEraserBefore = EditorSettings.shared.pixelEraser
        // 常用筆刷多的人：第二列最容易放不下
        while BrushStore.shared.presets(.pen).count < 9 {
            addedPresets.append(BrushStore.shared.add(basedOn: BrushStore.shared.current(.pen)).id)
        }
    }

    override func tearDown() {
        window?.rootViewController = nil
        window?.isHidden = true
        window = nil
        for id in addedPresets { BrushStore.shared.remove(id) }
        if let penBefore { BrushStore.shared.select(penBefore) }
        EditorSettings.shared.pixelEraser = pixelEraserBefore
        for id in ids { LibraryStore.shared.deleteNotebook(id) }
        super.tearDown()
    }

    private func spin(_ s: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

    func testToolbarFitsEveryWindowWidth() throws {
        let meta = LibraryStore.shared.createNotebook(title: "NarrowToolbar", folder: nil, paper: .ruled, landscape: false)
        ids.append(meta.id)
        let editor = NotebookViewController(session: try NotebookSession(id: meta.id), initialPageID: nil, onClose: {})
        window.rootViewController = editor
        window.makeKeyAndVisible()
        editor.view.layoutIfNeeded()
        spin(0.3)

        let full = window.bounds.width, height = window.bounds.height
        let widths = [full] + [834, 700, 600, 500, 375, 320].filter { $0 < full - 1 }
        var all: [String] = []
        for w in widths {
            window.frame = CGRect(x: 0, y: 0, width: w, height: height)
            editor.view.setNeedsLayout()
            editor.view.layoutIfNeeded()
            var shots: [(String, UIImage)] = []
            // 第一列每個工具都一樣：同一個問題只記一次
            var topFound: [String] = [], subFound: [String] = []
            for (tool, _, name) in NotebookViewController.toolbarTools {
                // 橡皮擦用局部擦除（多一排大小，最寬）
                if tool == .eraser { EditorSettings.shared.pixelEraser = true }
                editor.setTool(tool)
                editor.view.setNeedsLayout()
                editor.view.layoutIfNeeded()
                spin(0.05)
                // 會折行的文字要排兩次才拿到正確的高度
                editor.view.layoutIfNeeded()
                let top = problems(in: editor.topBar, editor: editor)
                let sub = problems(in: editor.subBar, editor: editor)
                if shots.isEmpty { shots.append(("第一列（\(Int(w))pt）", snapshot(editor.topBar, marking: top.views))) }
                shots.append((name, snapshot(editor.subBar, marking: sub.views)))
                for t in top.text where !topFound.contains(t) { topFound.append(t) }
                subFound += sub.text.map { "\(name)：\($0)" }
            }
            let found = (topFound.map { "第一列：\($0)" } + subFound).map { "\(Int(w))pt \($0)" }
            print("NARROW \(Int(w))pt problems=\(found.count)")
            all += found
            save(compose(shots, width: w), name: "toolbar-\(Int(w)).png")
        }
        for line in all.prefix(60) { print("NARROW \(line)") }
        XCTAssertTrue(all.isEmpty, "視窗變窄時工具列有 \(all.count) 個問題，例如：\n" + all.prefix(12).joined(separator: "\n"))
    }

    // MARK: - 檢查

    /// 工具列上看得到的按鈕、文字（不往按鈕裡面找）。標題本來就設計成放不下時截斷（長按看完整名稱）
    private func controls(in v: UIView, editor: NotebookViewController) -> [UIView] {
        if v.isHidden || v.alpha < 0.01 || v === editor.notebookTitleLabel { return [] }
        if v is UIControl || v is UILabel { return [v] }
        return v.subviews.flatMap { controls(in: $0, editor: editor) }
    }

    private func problems(in bar: UIView, editor: NotebookViewController) -> (text: [String], views: [UIView]) {
        var text: [String] = [], views: [UIView] = []
        let items = controls(in: bar, editor: editor)
        for v in items {
            var bad: [String] = []
            if let label = v as? UILabel, label.numberOfLines != 1 {
                let need = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude)).height
                if need > label.bounds.height + 1 { bad.append("被截斷") }
            } else {
                let natural = v.intrinsicContentSize.width
                if natural != UIView.noIntrinsicMetric, natural > 0, v.bounds.width < natural - 1 {
                    bad.append("被壓扁（\(Int(v.bounds.width))pt，原本要 \(Int(natural.rounded(.up)))pt）")
                }
            }
            if let gap = unreachable(v, in: bar) { bad.append("跑到視窗外、捲不到（\(gap)）") }
            if !bad.isEmpty {
                text.append("\(describe(v)) " + bad.joined(separator: "、"))
                views.append(v)
            }
        }
        // 疊在一起：只看畫面上看得到的部分（捲動區、會裁切的容器外面的不算）
        let rects = items.map { ($0, visibleRect($0)) }.filter { $0.1.width > 0.5 && $0.1.height > 0.5 }
        for i in rects.indices {
            for j in rects.indices where j > i {
                let a = rects[i].1.insetBy(dx: 0.5, dy: 0.5), b = rects[j].1.insetBy(dx: 0.5, dy: 0.5)
                if a.intersects(b) {
                    text.append("\(describe(rects[i].0)) 和 \(describe(rects[j].0)) 疊在一起")
                    views += [rects[i].0, rects[j].0]
                }
            }
        }
        return (text, views)
    }

    /// 捲得到：每一層捲動區都能把它捲出來，最外層在視窗裡。捲不到時回傳差在哪裡（nil＝捲得到）。
    /// 用排版的範圍（alignment rect）算：開關的外框右邊多 2pt 透明的地方，不算跑出去
    private func unreachable(_ v: UIView, in bar: UIView) -> String? {
        func layoutRect(_ u: UIView, in target: UIView) -> CGRect {
            guard let sup = u.superview else { return u.convert(u.bounds, to: target) }
            return sup.convert(u.alignmentRect(forFrame: u.frame), to: target)
        }
        var outer = v
        var p = v.superview
        while let s = p, s !== bar {
            if let scroll = s as? UIScrollView {
                let r = layoutRect(outer, in: scroll)
                let end = max(scroll.contentSize.width, scroll.bounds.width)
                if r.minX < -0.5 || r.maxX > end + 0.5 {
                    return String(format: "x=%.1f…%.1f，捲動範圍 0…%.1f", r.minX, r.maxX, end)
                }
                outer = scroll
            }
            p = s.superview
        }
        let f = layoutRect(outer, in: window)
        if f.minX < -0.5 || f.maxX > window.bounds.width + 0.5 {
            return String(format: "x=%.1f…%.1f，視窗 0…%.1f", f.minX, f.maxX, window.bounds.width)
        }
        return nil
    }

    /// 畫面上看得到的範圍（視窗座標）
    private func visibleRect(_ v: UIView) -> CGRect {
        var r = v.convert(v.bounds, to: window)
        var p = v.superview
        while let s = p, s !== window {
            if s.clipsToBounds { r = r.intersection(s.convert(s.bounds, to: window)) }
            p = s.superview
        }
        return r.intersection(window.bounds)
    }

    private func describe(_ v: UIView) -> String {
        if let t = v.accessibilityLabel, !t.isEmpty { return "「\(t)」" }
        if let b = v as? UIButton, let t = b.configuration?.title ?? b.currentTitle, !t.isEmpty { return "「\(t)」" }
        if let l = v as? UILabel, let t = l.text, !t.isEmpty { return "「\(t.prefix(12))」" }
        if let s = v as? UISegmentedControl {
            let titles = (0..<s.numberOfSegments).compactMap { s.titleForSegment(at: $0) }.joined(separator: "/")
            if !titles.isEmpty { return "「\(titles)」" }
        }
        return String(describing: type(of: v))
    }

    // MARK: - 截圖

    private func snapshot(_ bar: UIView, marking bad: [UIView]) -> UIImage {
        UIGraphicsImageRenderer(bounds: bar.bounds).image { ctx in
            bar.drawHierarchy(in: bar.bounds, afterScreenUpdates: true)
            UIColor.systemRed.setStroke()
            for v in bad {
                let r = v.convert(v.bounds, to: bar).insetBy(dx: 0.75, dy: 0.75)
                ctx.cgContext.setLineWidth(1.5)
                ctx.cgContext.stroke(r)
            }
        }
    }

    private func compose(_ rows: [(String, UIImage)], width: CGFloat) -> UIImage {
        let caption: CGFloat = 18
        let total = rows.reduce(0) { $0 + caption + $1.1.size.height }
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: total)).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: total))
            var y: CGFloat = 0
            for (name, img) in rows {
                (name as NSString).draw(at: CGPoint(x: 6, y: y + 2), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: UIColor.darkGray,
                ])
                y += caption
                img.draw(at: CGPoint(x: 0, y: y))
                y += img.size.height
            }
        }
    }

    private func save(_ image: UIImage, name: String) {
        guard let home = ProcessInfo.processInfo.environment["SIMULATOR_HOST_HOME"],
              let data = image.pngData() else { return }
        let dir = URL(fileURLWithPath: home).appendingPathComponent("toolbar-shots")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: dir.appendingPathComponent(name))
    }
}
