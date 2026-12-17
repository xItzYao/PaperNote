import UIKit
import PencilKit

/// 停住約 0.5 秒後的即時直線／圖形
struct LiveShape {
    var start: CGPoint
    var end: CGPoint
    var shapePoints: [CGPoint]?   // 有值＝圖形（圓弧、圓、矩形、曲線…）；nil＝直線
    var preset: BrushPreset
    /// 下筆前就有的筆跡（建立時間）：手繪那一筆、換上去的圖形以外都不能動
    var existing: Set<Date>
    /// 認出來的圖形（筆不放開繼續移動時用它調整）；nil＝直線
    var shape: InkShape? = nil

    var points: [CGPoint] { shapePoints ?? ShapeRecognizer.segment(start, end) }
}

/// 剛放開的直線／圖形，等 PencilKit 收尾手繪的那一筆
struct PendingLiveStroke {
    var stroke: PKStroke
    /// 下筆前就有的筆跡（建立時間）
    var existing: Set<Date>
    var until: CFTimeInterval
    /// 筆離開螢幕的時間
    var endedAt: CFTimeInterval
    /// 畫這條線之前的筆跡（上一步就回到這裡）
    var before: PKDrawing
    /// 這支筆是虛線：換上去時切成一段一段
    var dashed = false
    var preset: BrushPreset? = nil
    /// 這一筆的下筆：PencilKit 收尾手繪那一筆時可能已經登記過上一步
    var gesture: StrokeGesture
    var undoRegistered: Bool { gesture.step != nil }
}

/// 停住變直線／圖形用到的計算（不碰畫面，可以單獨測試）
enum HoldToShape {
    /// 圖形外框上離 p 最遠的角：調整長寬時固定不動
    static func anchorCorner(of shape: [CGPoint], farthestFrom p: CGPoint) -> CGPoint? {
        guard let minX = shape.map(\.x).min(), let maxX = shape.map(\.x).max(),
              let minY = shape.map(\.y).min(), let maxY = shape.map(\.y).max() else { return nil }
        let corners = [CGPoint(x: minX, y: minY), CGPoint(x: maxX, y: minY),
                       CGPoint(x: minX, y: maxY), CGPoint(x: maxX, y: maxY)]
        return corners.max { $0.distance(to: p) < $1.distance(to: p) }
    }

    /// 跟著筆尖走的角：固定角的對角
    static func movingCorner(of shape: [CGPoint], anchor a: CGPoint) -> CGPoint? {
        guard let minX = shape.map(\.x).min(), let maxX = shape.map(\.x).max(),
              let minY = shape.map(\.y).min(), let maxY = shape.map(\.y).max() else { return nil }
        return CGPoint(x: abs(a.x - minX) <= abs(a.x - maxX) ? maxX : minX,
                       y: abs(a.y - minY) <= abs(a.y - maxY) ? maxY : minY)
    }

    /// 筆尖移到 p 時，跟著走的角要到哪裡：停住時筆尖離那個角多遠，之後就一直保持（角和筆尖一起移動）。
    /// 不能拿筆尖本身當角：筆停的地方通常離角還有一段，用它算比例的話角會比筆尖跑得快或慢，越拉越偏
    static func cornerTarget(corner c: CGPoint, grab: CGPoint, pen p: CGPoint) -> CGPoint {
        CGPoint(x: p.x + c.x - grab.x, y: p.y + c.y - grab.y)
    }

    /// 長寬分別縮放，固定角不動、對角跟著筆尖走（0.1～10 倍）
    static func scaled(_ base: [CGPoint], grab: CGPoint, anchor a: CGPoint, to p: CGPoint) -> [CGPoint] {
        guard let c = movingCorner(of: base, anchor: a) else { return base }
        let t = cornerTarget(corner: c, grab: grab, pen: p)
        func scale(_ target: CGFloat, _ corner: CGFloat, _ anchor: CGFloat) -> CGFloat {
            let d = corner - anchor
            guard abs(d) > 8 else { return 1 }
            return min(max((target - anchor) / d, 0.1), 10)
        }
        let sx = scale(t.x, c.x, a.x), sy = scale(t.y, c.y, a.y)
        return base.map { CGPoint(x: a.x + ($0.x - a.x) * sx, y: a.y + ($0.y - a.y) * sy) }
    }

    /// 手繪的那一筆：下筆前沒有、又比直線早建立的那一筆。
    /// 不能看排在第幾筆：螢光筆會被排到最底下（keepHighlightsBelowInk），排在後面的可能是原本就有的字
    static func handStrokeIndex(in strokes: [PKStroke], existing: Set<Date>, lineDate: Date) -> Int? {
        strokes.indices.last {
            let date = strokes[$0].path.creationDate
            return date < lineDate && !existing.contains(date)
        }
    }

    /// 把手繪那一筆（和之前放上去的同一條直線）換成直線：原本的筆跡、之後才畫的新筆跡照原本的順序保留，直線放最後
    static func replacingHandStroke(in strokes: [PKStroke], existing: Set<Date>, with line: PKStroke) -> [PKStroke] {
        replacingHandStroke(in: strokes, existing: existing, with: [line])
    }

    /// 同上，直線可以是好幾段（虛線）；每一段的建立時間都和直線一樣
    static func replacingHandStroke(in strokes: [PKStroke], existing: Set<Date>, with lines: [PKStroke]) -> [PKStroke] {
        guard let date = lines.first?.path.creationDate else { return strokes }
        return strokes.filter { existing.contains($0.path.creationDate) || $0.path.creationDate > date } + lines
    }
}

/// 停住變直線／圖形的完整流程：停住 → 取消 PencilKit 正在畫的手繪那一筆 → 預覽 → 放開 → 換成直線 → 登記上一步。
/// 和自製筆刷一樣：認出來之後只看得到圖形，筆不放開繼續拖也不會畫出軌跡。
/// PencilKit 沒取消成功、還是把手繪那一筆放進筆跡的話，放開後照樣換掉（見 ensureLine）。
/// 狀態都在這裡，編輯器只把事件轉過來。
final class HoldToShapeController {
    private weak var editor: NotebookViewController?
    /// 預覽：疊在畫布最上層，畫得和放開後留下的圖形一樣（同一支筆的顏色、粗細）
    let previewLayer = CALayer()
    private let lineLayer = CAShapeLayer()

    private(set) var live: LiveShape?
    private var pending: PendingLiveStroke?
    /// PencilKit 正在畫一筆（還沒收尾前不去改筆跡，以免打斷它）
    private var pencilKitDrawing = false
    /// 每支筆最近一筆手寫的代表點（實際粗細、壓力），直線和預覽線照著畫
    private var samples: [UUID: PKStrokePoint] = [:]
    private var pendingPresetID: UUID?

    init(editor: NotebookViewController) {
        self.editor = editor
        previewLayer.zPosition = 1000
        lineLayer.fillColor = UIColor.clear.cgColor
        lineLayer.lineCap = .round
        lineLayer.lineJoin = .round
        previewLayer.addSublayer(lineLayer)
    }

    var isActive: Bool { live != nil }

    // MARK: 筆的事件（PencilHoldRecognizer）

    func hold(_ pts: [CGPoint]) {
        guard let editor, editor.tool.isInking, let start = pts.first, let last = pts.last else { return }
        let preset = BrushStore.shared.current
        // 和自製筆刷一樣認（InkShapes）；直線照舊用起點、終點畫
        let recognized = InkShapes.recognize(pts)
        let shape = recognized?.kind == .line ? nil : recognized
        var ls = LiveShape(start: start, end: recognized?.kind == .line ? recognized!.end : ShapeRecognizer.snappedLineEnd(from: start, to: last),
                           shapePoints: shape?.points, preset: preset,
                           existing: Set(editor.canvas.drawing.strokes.map(\.path.creationDate)))
        ls.shape = shape
        live = ls
        DebugLog.add("hold existing=\(ls.existing.count) strokes=\(editor.canvas.drawing.strokes.count) shape=\(String(describing: shape?.kind)) pkDrawing=\(pencilKitDrawing)")
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        cancelHandStroke()
        showPreview()
    }

    /// PencilKit 正在畫的手繪那一筆取消掉（不會進筆跡，畫面上也消失）。
    /// 停住是 PencilHoldRecognizer 的計時器觸發的，不在 PencilKit 自己的 callback 裡，關掉再打開書寫手勢不會讓它卡住
    private func cancelHandStroke() {
        guard pencilKitDrawing, let editor else { return }
        let g = editor.canvas.drawingGestureRecognizer
        g.isEnabled = false
        g.isEnabled = true
        DebugLog.add("hold: hand stroke cancelled pkDrawing=\(pencilKitDrawing) strokes=\(editor.canvas.drawing.strokes.count)")
    }

    func move(_ p: CGPoint) {
        guard var ls = live else { return }
        // 筆不放開繼續移動：圖形跟著調整（圓弧、曲線的終點跟著筆尖；封閉圖形縮放）
        if let s = ls.shape {
            let m = InkShapes.moved(s, to: p)
            ls.shape = m
            ls.shapePoints = m.points
        } else {
            ls.end = ShapeRecognizer.snappedLineEnd(from: ls.start, to: p)
        }
        live = ls
        showPreview()
    }

    func end(_ p: CGPoint, cancelled: Bool) {
        guard var ls = live, let editor else { return }
        live = nil
        DebugLog.add("end cancelled=\(cancelled) strokes=\(editor.canvas.drawing.strokes.count) pkDrawing=\(pencilKitDrawing)")
        if ls.shapePoints == nil { ls.end = ShapeRecognizer.snappedLineEnd(from: ls.start, to: p) }
        guard !cancelled || ls.shapePoints != nil || ls.start.distance(to: ls.end) > 4 else {
            DebugLog.add("end: too short, dropped")
            clearPreview()
            return
        }
        // 等 PencilKit 收尾手繪的那一筆再換成直線；1.5 秒內筆跡有變動或定時檢查發現不對，就再修正
        let stroke = ShapeRecognizer.makeStroke(points: ls.points, preset: ls.preset, sample: samples[ls.preset.id])
        let now = CACurrentMediaTime()
        pendingPresetID = ls.preset.id
        let before = PKDrawing(strokes: editor.canvas.drawing.strokes.filter { ls.existing.contains($0.path.creationDate) })
        pending = PendingLiveStroke(stroke: stroke, existing: ls.existing, until: now + 1.5, endedAt: now,
                                    before: before, dashed: ls.preset.isDashed, preset: ls.preset,
                                    gesture: editor.strokeGesture ?? StrokeGesture(before: before, mark: editor.history.recordCount))
        ensureLine()
        for delay in [0.05, 0.15, 0.3, 0.6, 1.0, 1.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.ensureLine() }
        }
    }

    /// 筆尖碰到畫布：上一次沒收到筆離開 → 先結束它
    func pencilTouchedDown() {
        if let ls = live { end(ls.end, cancelled: true) }
    }

    // MARK: PencilKit 的事件

    func pencilKitBegan() {
        DebugLog.add("pk began live=\(live != nil) pending=\(pending != nil)")
        pencilKitDrawing = true
        // 開始寫下一筆：之後就不再補上一條直線（這時改筆跡會打斷正在寫的這一筆）
        finishPending()
    }

    /// 回傳 true 代表這次結束是停住變直線的那一筆，編輯器不用再當新筆跡處理
    func pencilKitEnded() -> Bool {
        DebugLog.add("pk ended live=\(live != nil) pending=\(pending != nil) strokes=\(editor?.canvas.drawing.strokes.count ?? -1)")
        pencilKitDrawing = false
        if live != nil { return true }
        if pending != nil {
            DispatchQueue.main.async { [weak self] in self?.ensureLine() }
            return true
        }
        return false
    }

    /// PencilKit 改了筆跡（例如收尾手繪那一筆）→ 確認直線在
    func drawingChanged() {
        if live != nil || pending != nil { DebugLog.add("drawing changed strokes=\(editor?.canvas.drawing.strokes.count ?? -1)") }
        if pending != nil { DispatchQueue.main.async { [weak self] in self?.ensureLine() } }
    }

    /// 記住這支筆實際畫出來的粗細
    func recordSample(of stroke: PKStroke, presetID: UUID) {
        if let s = ShapeRecognizer.samplePoint(of: stroke) { samples[presetID] = s }
    }

    // MARK: 上一步／下一步

    /// 回傳 true 代表已經處理（剛放上去、還沒登記上一步的直線直接拿掉）
    func undo() -> Bool {
        guard let p = pending else { return false }
        pending = nil
        DebugLog.add("undo while pending registered=\(p.undoRegistered)")
        guard !p.undoRegistered else { return false }
        editor?.setDrawing(p.before)
        clearPreview()
        return true
    }

    func redo() { finishPending() }

    // MARK: 換成直線

    /// 確認直線在筆跡裡，並把手繪那一筆換掉
    private func ensureLine() {
        guard var p = pending, let editor else { return }
        // PencilKit 還在收尾手繪那一筆：先別動筆跡（最多等 0.6 秒）
        if pencilKitDrawing && CACurrentMediaTime() - p.endedAt < 0.6 {
            DebugLog.add("ensure: wait, pk still drawing")
            return
        }
        var line = p.stroke
        let date = line.path.creationDate
        var d = editor.canvas.drawing
        let hasLine = d.strokes.contains { $0.path.creationDate == date }
        let handIndex = HoldToShape.handStrokeIndex(in: d.strokes, existing: p.existing, lineDate: date)
        DebugLog.add("ensure strokes=\(d.strokes.count) existing=\(p.existing.count) hasLine=\(hasLine) hand=\(handIndex.map(String.init) ?? "nil")")
        if let hi = handIndex, let s = ShapeRecognizer.samplePoint(of: d.strokes[hi]) {
            // 直線改用手寫那一筆的墨水與粗細，和 PencilKit 畫出來的完全一樣
            line = ShapeRecognizer.makeStroke(points: line.path.map(\.location), ink: d.strokes[hi].ink,
                                              width: s.size.width, sample: s, creationDate: date)
            p.stroke = line
            pending = p
            if let id = pendingPresetID { samples[id] = s }
        }
        if !hasLine || handIndex != nil {
            // 和手寫的一筆一樣不畫到頁面外：超出所在那一頁的部分遮掉（切成虛線的每一段都帶著同一個遮罩）
            let onPage = editor.maskedToPage(line) ?? line
            let lines = DashedStroke.apply(onPage, dashed: p.dashed, lineWidth: line.path.first?.size.width ?? 3, preset: p.preset)
            d.strokes = HoldToShape.replacingHandStroke(in: d.strokes, existing: p.existing, with: lines)
            let w = line.path.first?.size.width ?? -1
            DebugLog.add("replace lines=\(lines.count) newStrokes=\(d.strokes.count) width=\(String(format: "%.2f", w)) ink=\(line.ink.inkType.rawValue)")
            editor.setDrawingAddingStrokes(d, added: lines.count) { [weak self, weak editor] in
                self?.clearPreview()
                editor?.keepHighlightsBelowInk()
            }
        } else {
            clearPreview()
        }
        // 手繪那一筆換掉了：登記上一步（PencilKit 收尾時已經登記過就不再登記）
        if handIndex != nil { registerUndo() }
        if CACurrentMediaTime() > p.until { finishPending() }
    }

    /// 直線的上一步：回到畫這條線之前的筆跡
    private func registerUndo() {
        guard let p = pending, !p.undoRegistered else { return }
        DebugLog.add("undo registered")
        editor?.recordStrokeGesture(p.gesture)
    }

    /// 不再補直線；還沒登記上一步就現在登記
    private func finishPending() {
        registerUndo()
        pending = nil
    }

    // MARK: 預覽線

    private func showPreview() {
        guard let ls = live, let editor else { return }
        // 預覽線用這支筆實際畫出來的粗細（和放開後的圖形一樣）；點是文件座標，換成畫布座標
        let tool = ls.preset.tool
        let width = samples[ls.preset.id].map { PencilKitInkWidth.drawn(tool.ink.inkType, size: $0.size.width) } ?? tool.width
        let pts = ls.points.map { editor.pagesContainer.convert($0, to: editor.canvas) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let first = pts.first {
            let path = UIBezierPath()
            path.move(to: first)
            for q in pts.dropFirst() { path.addLine(to: q) }
            let z = editor.canvas.zoomScale
            lineLayer.path = path.cgPath
            lineLayer.strokeColor = ls.preset.inkColor.cgColor
            lineLayer.lineWidth = width * z
            if ls.preset.isDashed {
                // 和虛線樣式的預覽、放開後切出來的虛線一樣：dash 長、gap 空
                let pattern = ls.preset.dashPattern(lineWidth: width)
                lineLayer.lineDashPattern = [NSNumber(value: Double(pattern.dash * z)), NSNumber(value: Double(pattern.gap * z))]
            } else {
                lineLayer.lineDashPattern = nil
            }
        }
        CATransaction.commit()
    }

    private func clearPreview() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lineLayer.path = nil
        CATransaction.commit()
    }
}
