import UIKit
import UIKit.UIGestureRecognizerSubclass
import PencilKit

/// 畫線時停住約 0.5 秒：變直線（終點跟著筆尖），或把封閉圖形修成圓、三角形、四邊形。
enum ShapeRecognizer {
    /// 接近水平或垂直時自動拉正
    static func snappedLineEnd(from a: CGPoint, to b: CGPoint) -> CGPoint {
        var b = b
        let deg = abs(atan2(b.y - a.y, b.x - a.x) * 180 / .pi)
        if deg < 6 || deg > 174 { b.y = a.y }
        if abs(deg - 90) < 6 { b.x = a.x }
        return b
    }

    static func segment(_ a: CGPoint, _ b: CGPoint) -> [CGPoint] {
        let n = max(2, Int(a.distance(to: b) / 3))
        return (0...n).map { i in
            let t = CGFloat(i) / CGFloat(n)
            return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
    }

    /// 封閉路徑簡化成多邊形後的角點
    static func closedCorners(_ pts: [CGPoint], box: CGRect) -> [CGPoint] {
        simplifyClosed(pts, epsilon: max(6, hypot(box.width, box.height) * 0.07))
    }

    /// 筆跡接近直線（偏離不大）時回傳拉直後的筆跡，否則 nil
    static func straightenIfNearlyStraight(_ stroke: PKStroke, preset: BrushPreset) -> PKStroke? {
        let pts = stroke.path.map { $0.location.applying(stroke.transform) }
        guard pts.count >= 3, let a = pts.first, let b = pts.last else { return nil }
        let chord = a.distance(to: b)
        guard chord > 30 else { return nil }
        var length: CGFloat = 0
        var maxDev: CGFloat = 0
        for i in pts.indices {
            if i > 0 { length += pts[i].distance(to: pts[i - 1]) }
            maxDev = max(maxDev, perpendicularDistance(pts[i], a, b))
        }
        guard maxDev <= max(4, chord * 0.045), length / chord < 1.08 else { return nil }
        return makeStroke(points: segment(a, snappedLineEnd(from: a, to: b)), ink: stroke.ink,
                          width: preset.width, sample: samplePoint(of: stroke))
    }

    /// 一筆的代表點（粗細排在中間的那一點）；新畫的直線沿用它的粗細、壓力，看起來和手寫的一樣
    static func samplePoint(of stroke: PKStroke) -> PKStrokePoint? {
        let pts = Array(stroke.path)
        guard !pts.isEmpty else { return nil }
        return pts.sorted { $0.size.width < $1.size.width }[pts.count / 2]
    }

    static func makeStroke(points: [CGPoint], preset: BrushPreset, sample: PKStrokePoint? = nil) -> PKStroke {
        let t = preset.tool
        return makeStroke(points: points, ink: t.ink, width: t.width, sample: sample)
    }

    /// width：畫出來的線寬（和筆工具的粗細、預覽線一樣）。有手寫那一筆的取樣點就照它的 size，沒有就從線寬換算
    static func makeStroke(points: [CGPoint], ink: PKInk, width: CGFloat, sample: PKStrokePoint?,
                           creationDate: Date = Date()) -> PKStroke {
        let size = sample?.size ?? {
            let s = PencilKitInkWidth.pointSize(ink.inkType, drawn: width)
            return CGSize(width: s, height: s)
        }()
        let strokePoints = points.enumerated().map { i, p in
            strokePoint(p, timeOffset: TimeInterval(i) * 0.005, size: size, like: sample)
        }
        return PKStroke(ink: ink, path: PKStrokePath(controlPoints: strokePoints, creationDate: creationDate))
    }

    /// 筆跡點要帶 secondaryScale（iPadOS 18 起才有），用舊的建構方式可能畫不出來
    private static func strokePoint(_ p: CGPoint, timeOffset: TimeInterval, size: CGSize, like s: PKStrokePoint?) -> PKStrokePoint {
        PKStrokePoint(location: p, timeOffset: timeOffset, size: size, opacity: s?.opacity ?? 1, force: s?.force ?? 1,
                      azimuth: s?.azimuth ?? 0, altitude: s?.altitude ?? .pi / 2, secondaryScale: s?.secondaryScale ?? 1)
    }

    // MARK: - Helpers

    /// 封閉路徑簡化成多邊形的角點
    private static func simplifyClosed(_ pts: [CGPoint], epsilon: CGFloat) -> [CGPoint] {
        // 以離起點最遠的點把路徑切成兩半，各自做 Douglas-Peucker
        var farIndex = 0
        var farDist: CGFloat = 0
        for (i, p) in pts.enumerated() where p.distance(to: pts[0]) > farDist {
            farDist = p.distance(to: pts[0])
            farIndex = i
        }
        guard farIndex > 0 else { return [] }
        let a = douglasPeucker(Array(pts[0...farIndex]), epsilon)
        let b = douglasPeucker(Array(pts[farIndex...]) + [pts[0]], epsilon)
        let corners = Array(a.dropLast()) + Array(b.dropLast())
        // 合併太近的角點
        var merged: [CGPoint] = []
        for c in corners where merged.last.map({ $0.distance(to: c) > epsilon * 1.5 }) ?? true {
            merged.append(c)
        }
        if merged.count > 2, let f = merged.first, let l = merged.last, f.distance(to: l) < epsilon * 1.5 {
            merged.removeLast()
        }
        // 起點一定會被當成角：從邊的中間開始畫的話，那一點其實是直的（轉不到 25°），拿掉，
        // 不然從斜邊中間開始畫的三角形會有四個角、被認成矩形
        if merged.count > 3, let c = merged.first, let p = merged.last {
            let n = merged[1]
            let turn = abs(atan2((c.x - p.x) * (n.y - c.y) - (c.y - p.y) * (n.x - c.x),
                                 (c.x - p.x) * (n.x - c.x) + (c.y - p.y) * (n.y - c.y)))
            if turn < 25 * .pi / 180 { merged.removeFirst() }
        }
        return merged
    }

    private static func douglasPeucker(_ pts: [CGPoint], _ eps: CGFloat) -> [CGPoint] {
        guard pts.count > 2 else { return pts }
        let a = pts[0], b = pts[pts.count - 1]
        var maxD: CGFloat = 0
        var idx = 0
        for i in 1..<(pts.count - 1) {
            let d = perpendicularDistance(pts[i], a, b)
            if d > maxD { maxD = d; idx = i }
        }
        if maxD > eps {
            let left = douglasPeucker(Array(pts[0...idx]), eps)
            let right = douglasPeucker(Array(pts[idx...]), eps)
            return Array(left.dropLast()) + right
        }
        return [a, b]
    }

    private static func perpendicularDistance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len = hypot(dx, dy)
        guard len > 0 else { return p.distance(to: a) }
        return abs(dy * p.x - dx * p.y + b.x * a.y - b.y * a.x) / len
    }
}

/// 和 PencilKit 同時追蹤筆尖，偵測「停住約 1 秒」。永遠不會辨識成功，所以不會干擾書寫。
final class PencilHoldRecognizer: UIGestureRecognizer {
    var allowFinger = false
    var holdDuration: TimeInterval = 0.5
    weak var coordinateView: UIView?
    /// 停住時呼叫，參數是到目前為止的路徑（coordinateView 座標）
    var onHold: (([CGPoint]) -> Void)?
    var onMove: ((CGPoint) -> Void)?
    var onEnd: ((CGPoint, Bool) -> Void)?

    private var tracked: UITouch?
    private var points: [CGPoint] = []
    private var anchor: CGPoint = .zero
    private var timer: Timer?
    private var triggered = false
    private var lastPoint: CGPoint = .zero

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    private func location(_ t: UITouch) -> CGPoint { t.location(in: coordinateView) }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        // 上一筆的結束沒收到（見 UITouch.endsTracking）：當它取消了。不能用 finish，它會讓這一筆也失敗
        if let old = tracked, let t = touches.first, t.endsTracking(of: old, in: event) {
            timer?.invalidate()
            if triggered { onEnd?(lastPoint, true) }
            tracked = nil
            triggered = false
        }
        guard tracked == nil, let t = touches.first else { return }
        guard t.type == .pencil || (allowFinger && t.type == .direct) else { return }
        tracked = t
        triggered = false
        points = [location(t)]
        anchor = t.location(in: nil)
        restartTimer()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracked, touches.contains(t) else { return }
        for c in event.coalescedTouches(for: t) ?? [t] { points.append(location(c)) }
        lastPoint = location(t)
        if triggered {
            onMove?(lastPoint)
        } else {
            let p = t.location(in: nil)
            // 筆尖還在移動（超過 6pt）就重新計時；停住時的小晃動不算
            if p.distance(to: anchor) > 6 {
                anchor = p
                restartTimer()
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracked, touches.contains(t) else { return }
        finish(at: location(t), cancelled: false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracked, touches.contains(t) else { return }
        finish(at: location(t), cancelled: true)
    }

    private func restartTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: holdDuration, repeats: false) { [weak self] _ in self?.fire() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func fire() {
        guard tracked != nil, !triggered else { return }
        var length: CGFloat = 0
        for i in points.indices.dropFirst() { length += points[i].distance(to: points[i - 1]) }
        guard length > 15 else { return }   // 剛下筆就停住不算
        triggered = true
        onHold?(points)
    }

    private func finish(at p: CGPoint, cancelled: Bool) {
        timer?.invalidate()
        timer = nil
        if triggered { onEnd?(p, cancelled) }
        tracked = nil
        triggered = false
        points = []
        state = .failed
    }

    override func reset() {
        super.reset()
        // 萬一被系統中斷，也要讓編輯器結束預覽、恢復書寫
        if triggered { onEnd?(lastPoint, true) }
        timer?.invalidate()
        timer = nil
        tracked = nil
        triggered = false
        points = []
    }
}

/// 被動追蹤筆尖位置（橡皮擦擦螢光標示用），永遠不會辨識成功，不干擾 PencilKit
final class TouchTracker: UIGestureRecognizer {
    var allowFinger = false
    weak var coordinateView: UIView?
    var onPoint: ((CGPoint) -> Void)?
    var onBegan: ((CGPoint) -> Void)?
    var onEnded: (() -> Void)?
    private var tracked: UITouch?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if let old = tracked, let t = touches.first, t.endsTracking(of: old, in: event) {
            DebugLog.add("touch tracker: previous touch was lost (phase=\(old.phase.rawValue)), starting over")
            tracked = nil
            onEnded?()
        }
        guard tracked == nil, let t = touches.first else { return }
        guard t.type == .pencil || (allowFinger && t.type == .direct) else { return }
        tracked = t
        onBegan?(t.location(in: coordinateView))
        onPoint?(t.location(in: coordinateView))
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracked, touches.contains(t) else { return }
        for c in event.coalescedTouches(for: t) ?? [t] { onPoint?(c.location(in: coordinateView)) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracked, touches.contains(t) else { return }
        tracked = nil
        onEnded?()
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracked, touches.contains(t) else { return }
        tracked = nil
        onEnded?()
        state = .failed
    }

    override func reset() {
        super.reset()
        if tracked != nil { onEnded?() }
        tracked = nil
    }
}

extension UITouch {
    /// 已經放開了。系統的選單開著時下筆，這一筆的「結束」不一定會送到畫布上的辨識器：
    /// 下一筆開始時看到記著的那一筆已經放開，就當它結束了，不然之後的筆都會被當成「上一筆還沒放開」而忽略
    var isOver: Bool { phase == .ended || phase == .cancelled }

    /// 這次觸碰事件裡已經沒有這個觸碰（系統把它收走了，放開的消息沒送來，phase 也停在「移動中」），
    /// 或是已經放開。螢幕上還按著的觸碰一定在 event.allTouches 裡
    func isOver(in event: UIEvent) -> Bool {
        if isOver { return true }
        guard let all = event.allTouches else { return false }
        return !all.contains(self)
    }

    /// 這個剛開始的觸碰表示記著的 old 已經結束了（辨識器一次只追一個觸碰，old 的結束沒收到就要換成這個）：
    /// - old 已經放開，或系統收走了（isOver）
    /// - 兩個都是 Pencil：只有一支筆，新的一筆開始，上一筆一定已經放開了。選單開著時下筆、選單關到一半，
    ///   系統會把那一筆收走、放開的消息沒送來，而且它還一直留在之後每個事件的觸碰裡（phase 停在「移動中」），只看 isOver 認不出來。
    ///   認不出來的話辨識器會一直等那一筆放開，之後的每一筆都被忽略：橡皮擦、自製筆刷都不能用
    /// - 系統拿同一個觸碰物件當新的一筆（UIKit 會重複使用 UITouch）
    func endsTracking(of old: UITouch, in event: UIEvent) -> Bool {
        self === old || old.isOver(in: event) || (type == .pencil && old.type == .pencil)
    }
}

/// 手掌防誤觸：判定為手掌的觸碰一出現就「辨識成功」，讓畫布的捲動、縮放無法開始。
/// 不攔截 Pencil，也不影響 PencilKit 書寫。
final class PalmBlocker: UIGestureRecognizer {
    /// 頁面捲到哪裡、放大多少
    struct CanvasPosition: Equatable {
        var offset: CGPoint
        var zoom: CGFloat
    }

    /// 觸碰、連它在內螢幕上同時按著幾個手指觸碰
    var isPalm: ((UITouch, Int) -> Bool)?
    /// 按下時當成手指、移動中變大才認出是手掌（見 NotebookViewController.isLatePalm）
    var isLatePalm: ((UITouch) -> Bool)?
    /// 頁面現在的位置：手指按下時記下來
    var canvasPosition: (() -> CanvasPosition)?
    /// 手指捲動、縮放到一半認出是手掌：把頁面放回按下時的位置
    var onLatePalm: ((CanvasPosition) -> Void)?
    private var palmTouches = Set<UITouch>()
    /// 按下時當成手指的觸碰（捲動、縮放照常，邊看它會不會變大）
    private var fingers = Set<UITouch>()
    /// 這一下第一個手指按下時頁面的位置
    private var fingersStart: CanvasPosition?
    /// 現在有手掌壓在螢幕上（這時候頁面不能捲動）
    var holdingPalm: Bool { !palmTouches.isEmpty }

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    /// 除錯：最近一次手指按下時，螢幕上總共有幾個觸碰（多出來的是沒結束的觸碰）
    private(set) static var lastTouchCount = 0

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        Self.lastTouchCount = event.allTouches?.count ?? 0
        let together = event.allTouches?.filter { $0.type == .direct && $0.phase != .ended && $0.phase != .cancelled }.count ?? touches.count
        // 放開的消息沒送來的觸碰（見 UITouch.isOver）：已經不在螢幕上
        fingers = fingers.filter { !$0.isOver(in: event) }
        if fingers.isEmpty { fingersStart = nil }
        for t in touches {
            if isPalm?(t, max(together, 1)) == true {
                palmTouches.insert(t)
            } else if palmTouches.isEmpty, t.type == .direct {
                if fingers.isEmpty { fingersStart = canvasPosition?() }
                fingers.insert(t)
            } else if palmTouches.isEmpty {
                ignore(t, for: event)
            }
        }
        if !palmTouches.isEmpty && state == .possible { state = .began }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if palmTouches.isEmpty, let late = touches.first(where: { fingers.contains($0) && isLatePalm?($0) == true }) {
            fingers.remove(late)
            palmTouches.insert(late)
            if let start = fingersStart { onLatePalm?(start) }
            if state == .possible { state = .began }
            return
        }
        if state == .began || state == .changed { state = .changed }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches, cancelled: false) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches, cancelled: true) }

    private func lift(_ touches: Set<UITouch>, cancelled: Bool) {
        palmTouches.subtract(touches)
        fingers.subtract(touches)
        guard palmTouches.isEmpty else { return }
        if state == .began || state == .changed {
            state = cancelled ? .cancelled : .ended
        } else if fingers.isEmpty {
            state = .failed
        }
    }

    override func reset() {
        super.reset()
        palmTouches.removeAll()
        fingers.removeAll()
        fingersStart = nil
    }
}
