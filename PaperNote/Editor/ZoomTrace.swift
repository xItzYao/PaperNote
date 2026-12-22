import UIKit

/// 除錯紀錄：手指放開後的縮放（回彈）每一格畫面，頁面和捲動位置畫在哪裡。
/// 回報的問題：放到最大再放大，放開回彈時頁面閃一下（模擬器上做不出來，要看實機的紀錄）。
/// 縮放途中頁面離開手指底下（跳一下）也記下來（見 pinchMoved）
final class ZoomTrace: NSObject {
    private weak var editor: NotebookViewController?
    private var link: CADisplayLink?
    private var start: CFTimeInterval = 0
    /// 開始時畫面中間對到的文件位置：每一格看它實際畫在螢幕的哪裡，跳動就是頁面和捲動沒對上
    private var anchor: CGPoint = .zero
    private var lastLine = ""

    init(editor: NotebookViewController) {
        self.editor = editor
        super.init()
    }

    var isTracing: Bool { link != nil }

    /// 縮放途中：上一格兩指中點底下的文件位置、中點在畫面上的位置。系統照手指縮放時，這個文件位置一直留在手指底下
    private var pinchDocPoint: CGPoint?
    private var pinchScreenPoint: CGPoint = .zero
    private var pinchTouches = 0
    /// 這次縮放的摘要：幾格、一格最多偏多少、離開手指最遠多少（觸碰數沒變的那一段裡）、縮放從多少到多少
    private var pinchFrames = 0
    private var pinchMaxStep: CGFloat = 0
    private var pinchMaxDrift: CGFloat = 0
    private var pinchStartDoc: CGPoint = .zero
    private var pinchStartZoom: CGFloat = 0

    @objc func pinchChanged(_ g: UIPinchGestureRecognizer) {
        guard let e = editor else { return }
        switch g.state {
        case .began, .changed:
            pinchMoved(to: g.location(in: e.canvas), touches: g.numberOfTouches, began: g.state == .began)
        case .ended, .cancelled:
            if pinchDocPoint != nil {
                // fit：頁面寬度的幾倍（1＝頁面剛好填滿螢幕寬度）
                let fit = max(e.fitZoom, 0.001)
                let summary = String(format: "zoom: pinch frames=%d step=%.0f drift=%.0f fit=%.2f->%.2f",
                                     pinchFrames, pinchMaxStep, pinchMaxDrift, pinchStartZoom / fit, e.canvas.zoomScale / fit)
                DebugLog.add(summary)
                e.uiTestZoomJumps?.accessibilityLabel = "\(jumpCount) \(lastJump) | \(summary)"
            }
            pinchDocPoint = nil
            DebugLog.add("zoom: fingers up \(state(e))")
            begin()
        default:
            break
        }
    }

    /// 縮放的一格：p 是兩指中點（畫布座標，含捲動位置）。回報的問題：大幅度縮放、手指沒放開時頁面會跳。
    /// 和上一格比，手指底下的文件位置在畫面上偏掉超過 30pt（頁面離開手指）就記一行。
    /// 觸碰數變了（多一根手指、放開一根）中點本來就會換位置：記下觸碰數和這一格頁面在畫面上動了多少，從這一格重新比
    func pinchMoved(to p: CGPoint, touches: Int, began: Bool) {
        guard let e = editor else { return }
        let z = max(e.canvas.zoomScale, 0.001)
        let off = e.canvas.contentOffset
        let doc = CGPoint(x: p.x / z, y: p.y / z)
        let screen = CGPoint(x: p.x - off.x, y: p.y - off.y)
        defer {
            pinchDocPoint = doc
            pinchScreenPoint = screen
            pinchTouches = touches
        }
        guard !began, let last = pinchDocPoint else {
            pinchFrames = 1
            pinchMaxStep = 0
            pinchMaxDrift = 0
            pinchStartDoc = doc
            pinchStartZoom = z
            return
        }
        pinchFrames += 1
        guard touches == pinchTouches else {
            // 上一格手指底下的位置，現在在畫面上的哪裡（手指沒動的話，頁面動了多少）
            let moved = CGPoint(x: last.x * z - off.x - pinchScreenPoint.x, y: last.y * z - off.y - pinchScreenPoint.y)
            DebugLog.add(String(format: "zoom: touches %d->%d page moved %.0f,%.0f ", pinchTouches, touches, moved.x, moved.y) + state(e))
            pinchStartDoc = doc
            return
        }
        let dx = (doc.x - last.x) * z, dy = (doc.y - last.y) * z
        pinchMaxStep = max(pinchMaxStep, hypot(dx, dy))
        pinchMaxDrift = max(pinchMaxDrift, hypot(doc.x - pinchStartDoc.x, doc.y - pinchStartDoc.y) * z)
        guard hypot(dx, dy) > 30 else { return }
        let line = String(format: "zoom: jump %.0f,%.0f inset=%.0f ", dx, dy, e.canvas.contentInset.left) + state(e)
        DebugLog.add(line)
        jumpCount += 1
        lastJump = line
        e.uiTestZoomJumps?.accessibilityLabel = "\(jumpCount) \(line)"
    }

    private var lastJump = ""

    /// 縮放途中頁面跳開手指的次數（UI 測試讀）
    private(set) var jumpCount = 0

    func note(_ s: @autoclosure () -> String) {
        guard isTracing, let e = editor else { return }
        DebugLog.add("zoom: \(s()) \(state(e))")
    }

    func begin() {
        guard let e = editor else { return }
        link?.invalidate()
        let c = e.canvas
        anchor = c.convert(CGPoint(x: c.bounds.midX, y: c.bounds.midY), to: e.pagesContainer)
        start = CACurrentMediaTime()
        lastLine = ""
        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.add(to: .main, forMode: .common)
        link = l
    }

    private func state(_ e: NotebookViewController) -> String {
        let c = e.canvas
        return String(format: "z=%.3f max=%.3f off=%.0f,%.0f anim=%.2f zooming=%d bounce=%d",
                      c.zoomScale, c.maximumZoomScale, c.contentOffset.x, c.contentOffset.y,
                      UIView.inheritedAnimationDuration, c.isZooming ? 1 : 0, c.isZoomBouncing ? 1 : 0)
    }

    @objc private func tick() {
        guard let e = editor else { link?.invalidate(); link = nil; return }
        let t = CACurrentMediaTime() - start
        let canvasLayer = e.canvas.layer.presentation() ?? e.canvas.layer
        let pages = e.pagesContainer.layer.presentation() ?? e.pagesContainer.layer
        let ink = e.inkContainer.layer.presentation() ?? e.inkContainer.layer
        // 文件上的 anchor 在畫布可見範圍裡的位置（畫面座標）：頁面容器的位置、縮放減掉捲動位置
        func onScreen(_ l: CALayer) -> CGPoint {
            let s = l.transform.m11
            let p = CGPoint(x: l.position.x + (anchor.x - l.bounds.midX) * s,
                            y: l.position.y + (anchor.y - l.bounds.midY) * s)
            return CGPoint(x: p.x - canvasLayer.bounds.minX, y: p.y - canvasLayer.bounds.minY)
        }
        let p = onScreen(pages), q = onScreen(ink)
        let page = e.nearestPageIndex(to: anchor)
        let shown = e.pageViews[e.pages[min(page, e.pages.count - 1)].id] != nil
        let keys = (e.pagesContainer.layer.animationKeys() ?? []).joined(separator: ",")
        let line = String(format: "scale=%.3f page=(%.0f,%.0f) ink=(%.0f,%.0f) view=%d",
                          pages.transform.m11, p.x, p.y, q.x, q.y, shown ? 1 : 0) + " keys=\(keys)"
        if line != lastLine {
            DebugLog.add(String(format: "zoom: +%.0fms ", t * 1000) + line)
            lastLine = line
        }
        if t > 0.7 {
            link?.invalidate()
            link = nil
        }
    }
}
