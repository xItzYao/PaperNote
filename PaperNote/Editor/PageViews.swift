import UIKit

final class FastTiledLayer: CATiledLayer {
    override class func fadeDuration() -> CFTimeInterval { 0.05 }
}

/// 頁面背景（紙張、PDF），用 CATiledLayer 讓放大時仍然清晰。螢光標示不畫在這裡（見 TextHighlightView）
final class PageBackgroundView: UIView {
    override class var layerClass: AnyClass { FastTiledLayer.self }

    private let lock = NSLock()
    private var _snapshot: BackgroundSnapshot?

    var snapshot: BackgroundSnapshot? {
        get { lock.lock(); defer { lock.unlock() }; return _snapshot }
        set {
            lock.lock(); _snapshot = newValue; lock.unlock()
            setNeedsDisplay()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        let tiled = layer as! CATiledLayer
        tiled.tileSize = CGSize(width: 512, height: 512)
        tiled.levelsOfDetail = 6
        tiled.levelsOfDetailBias = 3
        backgroundColor = .white
        isOpaque = true
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        Self.countLock.lock(); Self._tilesDrawn += 1; Self.countLock.unlock()
        guard let s = snapshot, let ctx = UIGraphicsGetCurrentContext() else { return }
        PageRenderer.drawBackground(s, in: ctx, clip: rect)
    }

    /// 總共畫了幾塊（測試用：看哪些改動會讓背景重畫）。每一塊在背景執行緒畫
    private static let countLock = NSLock()
    private static var _tilesDrawn = 0
    static var tilesDrawn: Int { countLock.lock(); defer { countLock.unlock() }; return _tilesDrawn }
}

/// 表格、文字框的顯示
final class DrawnElementView: UIView {
    var element: PageElement { didSet { setNeedsDisplay() } }
    weak var session: NotebookSession?
    /// 電路圖：橡皮擦擦到、筆尖還沒離開的元件和導線
    var circuitErasing: Set<UUID> = [] { didSet { setNeedsDisplay() } }

    init(element: PageElement, session: NotebookSession) {
        self.element = element
        self.session = session
        super.init(frame: element.frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        if case let .circuit(c) = element.content {
            CircuitRenderer.draw(c, in: bounds, erasing: circuitErasing)
        } else {
            ElementRenderer.draw(element, in: bounds, session: session)
        }
    }

    /// 要用的解析度（螢幕倍率 × 縮放）。系統把 view 放回視窗時（例如切分頁再切回來）會把 contentScaleFactor
    /// 改回螢幕預設值，放大時就會變模糊；放回視窗時改回這個值
    private(set) var renderScale: CGFloat?

    func setRenderScale(_ scale: CGFloat) {
        renderScale = scale
        applyRenderScale()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        applyRenderScale()
    }

    private func applyRenderScale() {
        guard let s = renderScale, abs(contentScaleFactor - s) > 0.01 else { return }
        contentScaleFactor = s
        setNeedsDisplay()
    }
}

/// 螢光標示（PDF 上對齊文字的螢光筆、選取文字加的標示）：疊在背景上面，用 multiply 混合，
/// 和以前畫在 PDF 底下一樣，字不會被蓋淡（白紙乘上黃色＝黃色，黑字乘上黃色還是黑的）。
/// 不畫在背景裡：背景每改一次就要把整頁 PDF 重畫一次，擦螢光筆、畫螢光筆的時候會一直重畫
final class TextHighlightView: UIView {
    private(set) var highlights: [TextHighlight] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        layer.compositingFilter = "multiplyBlendMode"
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(_ new: [TextHighlight]) {
        guard new != highlights else { return }
        highlights = new
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.sublayers?.forEach { $0.removeFromSuperlayer() }
        // 後面的蓋在前面的上面（和以前依序填色一樣）
        for h in new {
            let path = CGMutablePath()
            for r in h.rects { path.addRect(r) }
            let shape = CAShapeLayer()
            shape.path = path
            shape.fillColor = UIColor(hex: h.colorHex).cgColor
            layer.addSublayer(shape)
        }
        CATransaction.commit()
    }
}

/// 一個頁面：背景＋螢光標示＋物件層。所有手勢都在畫布上處理，這裡不接收觸控。
final class PageContainerView: UIView {
    let pageID: UUID
    let background = PageBackgroundView()
    let highlightView = TextHighlightView()
    let elementsLayer = UIView()
    /// 自製筆刷的筆跡。不在這個 view 裡：編輯器把它放在 PencilKit 筆跡上面（inkContainer），螢光筆才不會蓋住字
    let inkView = PageInkView()
    private var elementViews: [UUID: UIView] = [:]
    private var lastPage: Page?

    init(pageID: UUID) {
        self.pageID = pageID
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .white
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.12
        layer.shadowRadius = 6
        layer.shadowOffset = CGSize(width: 0, height: 2)
        addSubview(background)
        addSubview(highlightView)
        addSubview(elementsLayer)
        elementsLayer.clipsToBounds = false
        // 筆跡不會畫到頁面外
        inkView.clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    /// contentScale：物件的解析度；inkScale：筆跡的解析度
    func configure(page: Page, session: NotebookSession, contentScale: CGFloat, inkScale: CGFloat) {
        let size = session.fullSize(of: page)
        let base = session.baseSize(of: page)
        let bgChanged = lastPage == nil || lastPage!.insets != page.insets || lastPage!.background != page.background
        if bgChanged {
            background.frame = CGRect(origin: .zero, size: size)
            background.snapshot = session.backgroundSnapshot(for: page, highlights: false)
            layer.shadowPath = UIBezierPath(rect: CGRect(origin: .zero, size: size)).cgPath
        }
        // 螢光標示的座標和物件一樣是內容座標（原本頁面的左上角為原點）
        highlightView.frame = CGRect(x: page.insets.left, y: page.insets.top, width: base.width, height: base.height)
        highlightView.set(page.highlights)
        elementsLayer.frame = CGRect(x: page.insets.left, y: page.insets.top, width: base.width, height: base.height)
        inkView.set(strokes: page.ink, offset: CGPoint(x: page.insets.left, y: page.insets.top), renderScale: inkScale)

        if lastPage == nil || lastPage!.elements != page.elements {
            var reuse = elementViews
            elementViews = [:]
            for e in page.elements {
                let view: UIView
                if let old = reuse.removeValue(forKey: e.id) {
                    view = old
                    if let iv = view as? UIImageView, case let .image(d) = e.content {
                        iv.image = session.image(named: d.file)
                    } else if let dv = view as? DrawnElementView, dv.element != e {
                        dv.element = e
                    }
                } else {
                    view = makeView(e, session: session)
                }
                view.frame = e.frame
                elementsLayer.addSubview(view)   // 重新加入維持疊放順序
                elementViews[e.id] = view
            }
            for v in reuse.values { v.removeFromSuperview() }
            updateContentScale(contentScale)
        }
        lastPage = page
    }

    private func makeView(_ e: PageElement, session: NotebookSession) -> UIView {
        switch e.content {
        case let .image(d):
            let iv = UIImageView(image: session.image(named: d.file))
            iv.contentMode = .scaleToFill
            iv.isUserInteractionEnabled = false
            return iv
        case .table, .text, .circuit:
            return DrawnElementView(element: e, session: session)
        }
    }

    func elementView(_ id: UUID) -> UIView? { elementViews[id] }

    func setCircuitErasing(_ id: UUID, _ erasing: Set<UUID>) {
        (elementViews[id] as? DrawnElementView)?.circuitErasing = erasing
    }

    /// 拖曳中即時更新，不重建整頁
    func liveUpdate(_ e: PageElement) {
        guard let v = elementViews[e.id] else { return }
        v.frame = e.frame
        if let dv = v as? DrawnElementView { dv.element = e }
    }

    func updateContentScale(_ scale: CGFloat) {
        for v in elementViews.values { (v as? DrawnElementView)?.setRenderScale(scale) }
    }
}

/// 最上層：選取框、文字選取、截圖範圍（文件座標）
final class OverlayView: UIView {
    let selectionLayer = CAShapeLayer()
    let handleLayer = CAShapeLayer()
    let textLayer = CAShapeLayer()
    /// 文字選取兩端的控制點
    let textHandleLayer = CAShapeLayer()
    let captureLayer = CAShapeLayer()
    /// 截圖範圍的錨點
    let captureHandleLayer = CAShapeLayer()
    /// 橡皮擦的圓圈（局部擦除時，擦的範圍）
    let eraserLayer = CAShapeLayer()
    let tablePlusCircles = CAShapeLayer()
    let tablePlusMarks = CAShapeLayer()
    /// 表格外側拖曳格線的圓點
    let gripLayer = CAShapeLayer()
    let pageContentLayer = CAShapeLayer()
    let pageOutlineLayer = CAShapeLayer()
    let pageHandleLayer = CAShapeLayer()
    let draftLayer = CAShapeLayer()
    let lassoPathLayer = CAShapeLayer()
    let circuitFrameLayer = CAShapeLayer()
    let circuitSelLayer = CAShapeLayer()
    let circuitDraftLayer = CAShapeLayer()
    let circuitInkLayer = CAShapeLayer()
    let circuitWireSelLayer = CAShapeLayer()
    let circuitHandleLayer = CAShapeLayer()
    let lassoSelLayer = CAShapeLayer()
    let lassoPreviewLayer = CALayer()
    /// 只圈到筆跡時，選取框右下角的縮放把手
    let lassoResizeHandle = CALayer()
    let cellSelLayer = CAShapeLayer()
    let moveHandleLayer = CAShapeLayer()
    let moveHandleMarks = CAShapeLayer()
    /// 青綠色圓形控制點（和浮動圖片的縮放點同一風格）
    let moveHandleImage = CALayer()
    let resizeHandleImage = CALayer()
    /// 電路元件旁的旋轉、水平翻轉按鈕
    let circuitRotateHandle = CALayer()
    let circuitFlipHandle = CALayer()
    let circuitCopyHandle = CALayer()
    let circuitDeleteHandle = CALayer()
    /// 選取導線名稱時右下角的縮放控制點
    let circuitLabelResizeHandle = CALayer()
    /// 文字框四邊中間的把手（上、下、左、右）
    let edgeHandles: [BoxEdge: CALayer] = Dictionary(uniqueKeysWithValues: BoxEdge.allCases.map { ($0, CALayer()) })
    private static let handleSize: CGFloat = 30
    /// 導線名稱的縮放控制點小一點（名稱本身不大）
    static let labelResizeHandleScale: CGFloat = 0.8
    private var lockLayers: [CALayer] = []
    private static let lockedImage = lockImage(locked: true)
    private static let unlockedImage = lockImage(locked: false)

    private static func lockImage(locked: Bool) -> CGImage? {
        let size = CGSize(width: handleSize, height: handleSize)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 6
        fmt.opaque = false
        return UIGraphicsImageRenderer(size: size, format: fmt).image { _ in
            let r = CGRect(origin: .zero, size: size).insetBy(dx: 1.5, dy: 1.5)
            let circle = UIBezierPath(ovalIn: r)
            (locked ? UIColor.systemOrange : UIColor.white).setFill()
            circle.fill()
            circle.lineWidth = 1.5
            (locked ? UIColor.white : UIColor.systemGray3).setStroke()
            circle.stroke()
            let symbol = locked ? "lock.fill" : "lock.open"
            if let img = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold))?
                .withTintColor(locked ? .white : .darkGray, renderingMode: .alwaysOriginal) {
                img.draw(at: CGPoint(x: (size.width - img.size.width) / 2, y: (size.height - img.size.height) / 2))
            }
        }.cgImage
    }

    /// 選到的圖片左上角、鎖頭旁邊的紅色叉叉（點一下刪除）
    private let imageDeleteLayer = CALayer()
    private static let deleteImage = handleImage("xmark", color: .systemRed)

    func showImageDelete(_ p: CGPoint?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if imageDeleteLayer.superlayer == nil {
            imageDeleteLayer.contents = Self.deleteImage
            imageDeleteLayer.contentsGravity = .resizeAspect
            imageDeleteLayer.shadowColor = UIColor.black.cgColor
            imageDeleteLayer.shadowOpacity = 0.2
            imageDeleteLayer.shadowRadius = 2
            imageDeleteLayer.shadowOffset = CGSize(width: 0, height: 1)
            layer.addSublayer(imageDeleteLayer)
        }
        if let p {
            let s = Self.handleSize * lineScale
            imageDeleteLayer.frame = CGRect(x: p.x - s / 2, y: p.y - s / 2, width: s, height: s)
        }
        imageDeleteLayer.isHidden = p == nil
        CATransaction.commit()
    }

    /// 表格旁的鎖頭（點一下鎖定／解鎖）
    func showLockIcons(_ items: [(CGPoint, Bool)]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        while lockLayers.count < items.count {
            let l = CALayer()
            l.contentsGravity = .resizeAspect
            l.shadowColor = UIColor.black.cgColor
            l.shadowOpacity = 0.2
            l.shadowRadius = 2
            l.shadowOffset = CGSize(width: 0, height: 1)
            layer.addSublayer(l)
            lockLayers.append(l)
        }
        let s = Self.handleSize * lineScale
        for (i, l) in lockLayers.enumerated() {
            if i < items.count {
                let (p, locked) = items[i]
                l.contents = locked ? Self.lockedImage : Self.unlockedImage
                l.frame = CGRect(x: p.x - s / 2, y: p.y - s / 2, width: s, height: s)
                l.isHidden = false
            } else {
                l.isHidden = true
            }
        }
        CATransaction.commit()
    }

    private static func handleImage(_ symbol: String, color: UIColor = .systemTeal) -> CGImage? {
        let size = CGSize(width: handleSize, height: handleSize)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 6
        fmt.opaque = false
        return UIGraphicsImageRenderer(size: size, format: fmt).image { _ in
            let r = CGRect(origin: .zero, size: size).insetBy(dx: 1.5, dy: 1.5)
            let circle = UIBezierPath(ovalIn: r)
            color.setFill()
            circle.fill()
            circle.lineWidth = 2
            UIColor.white.setStroke()
            circle.stroke()
            if let img = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold))?
                .withTintColor(.white, renderingMode: .alwaysOriginal) {
                img.draw(at: CGPoint(x: (size.width - img.size.width) / 2, y: (size.height - img.size.height) / 2))
            }
        }.cgImage
    }

    var lineScale: CGFloat = 1 { didSet { updateLineWidths() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear

        textLayer.fillColor = UIColor.systemBlue.withAlphaComponent(0.25).cgColor
        layer.addSublayer(textLayer)
        textHandleLayer.fillColor = UIColor.systemBlue.cgColor
        textHandleLayer.strokeColor = UIColor.systemBlue.cgColor
        layer.addSublayer(textHandleLayer)

        cellSelLayer.fillColor = UIColor.systemBlue.withAlphaComponent(0.15).cgColor
        cellSelLayer.strokeColor = UIColor.systemBlue.cgColor
        layer.addSublayer(cellSelLayer)
        moveHandleLayer.fillColor = UIColor.systemBlue.cgColor
        moveHandleLayer.strokeColor = UIColor.white.cgColor
        layer.addSublayer(moveHandleLayer)
        moveHandleMarks.fillColor = UIColor.clear.cgColor
        moveHandleMarks.strokeColor = UIColor.white.cgColor
        moveHandleMarks.lineCap = .round
        layer.addSublayer(moveHandleMarks)
        for (l, symbol, color) in [(moveHandleImage, "arrow.up.and.down.and.arrow.left.and.right", UIColor.systemTeal),
                                   (resizeHandleImage, "arrow.up.left.and.arrow.down.right", UIColor.systemTeal),
                                   (lassoResizeHandle, "arrow.up.left.and.arrow.down.right", UIColor.systemTeal),
                                   (circuitRotateHandle, "rotate.right", UIColor.systemBlue),
                                   (circuitFlipHandle, "arrow.left.and.right", UIColor.systemBlue),
                                   (circuitCopyHandle, "plus.square.on.square", UIColor.systemBlue),
                                   (circuitDeleteHandle, "xmark", UIColor.systemRed),
                                   (circuitLabelResizeHandle, "arrow.up.left.and.arrow.down.right", UIColor.systemBlue),
                                   (edgeHandles[.top]!, "arrow.up.and.down", UIColor.systemTeal),
                                   (edgeHandles[.bottom]!, "arrow.up.and.down", UIColor.systemTeal),
                                   (edgeHandles[.left]!, "arrow.left.and.right", UIColor.systemTeal),
                                   (edgeHandles[.right]!, "arrow.left.and.right", UIColor.systemTeal)] {
            l.contents = Self.handleImage(symbol, color: color)
            l.contentsGravity = .resizeAspect
            l.shadowColor = UIColor.black.cgColor
            l.shadowOpacity = 0.25
            l.shadowRadius = 3
            l.shadowOffset = CGSize(width: 0, height: 1)
            l.isHidden = true
            layer.addSublayer(l)
        }
        // 套索的選取框之後才加：把手要在它上面
        lassoResizeHandle.zPosition = 1

        selectionLayer.fillColor = UIColor.clear.cgColor
        selectionLayer.lineDashPattern = [6, 4]
        layer.addSublayer(selectionLayer)

        handleLayer.fillColor = UIColor.white.cgColor
        handleLayer.strokeColor = UIColor.systemBlue.cgColor
        layer.addSublayer(handleLayer)

        captureLayer.fillColor = UIColor.systemTeal.withAlphaComponent(0.08).cgColor
        captureLayer.strokeColor = UIColor.systemTeal.cgColor
        captureLayer.lineDashPattern = [8, 5]
        layer.addSublayer(captureLayer)
        captureHandleLayer.fillColor = UIColor.white.cgColor
        captureHandleLayer.strokeColor = UIColor.systemTeal.cgColor
        layer.addSublayer(captureHandleLayer)
        eraserLayer.fillColor = UIColor.systemGray.withAlphaComponent(0.12).cgColor
        eraserLayer.strokeColor = UIColor.systemGray.cgColor
        layer.addSublayer(eraserLayer)

        tablePlusCircles.fillColor = UIColor.white.cgColor
        tablePlusCircles.strokeColor = UIColor.systemBlue.cgColor
        layer.addSublayer(tablePlusCircles)
        tablePlusMarks.fillColor = UIColor.clear.cgColor
        tablePlusMarks.strokeColor = UIColor.systemBlue.cgColor
        tablePlusMarks.lineCap = .round
        layer.addSublayer(tablePlusMarks)
        gripLayer.fillColor = UIColor.systemBlue.cgColor
        gripLayer.strokeColor = UIColor.white.cgColor
        layer.addSublayer(gripLayer)

        pageContentLayer.fillColor = UIColor.clear.cgColor
        pageContentLayer.strokeColor = UIColor.systemGray.cgColor
        layer.addSublayer(pageContentLayer)
        pageOutlineLayer.fillColor = UIColor.systemBlue.withAlphaComponent(0.04).cgColor
        pageOutlineLayer.strokeColor = UIColor.systemBlue.cgColor
        layer.addSublayer(pageOutlineLayer)
        pageHandleLayer.fillColor = UIColor.white.cgColor
        pageHandleLayer.strokeColor = UIColor.systemBlue.cgColor
        layer.addSublayer(pageHandleLayer)

        // 手繪表格預覽，線寬就是表格實際線寬（文件單位）
        draftLayer.fillColor = UIColor.systemBlue.withAlphaComponent(0.05).cgColor
        draftLayer.strokeColor = UIColor(hex: "#333333FF").cgColor
        draftLayer.lineWidth = 2
        draftLayer.lineCap = .round
        layer.addSublayer(draftLayer)

        circuitFrameLayer.fillColor = UIColor.clear.cgColor
        circuitFrameLayer.strokeColor = UIColor.systemGray3.cgColor
        layer.addSublayer(circuitFrameLayer)
        circuitSelLayer.fillColor = UIColor.systemBlue.withAlphaComponent(0.08).cgColor
        circuitSelLayer.strokeColor = UIColor.systemBlue.withAlphaComponent(0.6).cgColor
        circuitSelLayer.lineCap = .round
        circuitSelLayer.lineJoin = .round
        layer.addSublayer(circuitSelLayer)
        circuitWireSelLayer.fillColor = UIColor.clear.cgColor
        circuitWireSelLayer.strokeColor = UIColor.systemBlue.withAlphaComponent(0.35).cgColor
        circuitWireSelLayer.lineCap = .round
        circuitWireSelLayer.lineJoin = .round
        layer.addSublayer(circuitWireSelLayer)
        circuitHandleLayer.fillColor = UIColor.white.cgColor
        circuitHandleLayer.strokeColor = UIColor.systemBlue.cgColor
        layer.addSublayer(circuitHandleLayer)
        circuitInkLayer.fillColor = UIColor.clear.cgColor
        circuitInkLayer.strokeColor = UIColor.systemGray.withAlphaComponent(0.45).cgColor
        circuitInkLayer.lineWidth = 2
        circuitInkLayer.lineCap = .round
        circuitInkLayer.lineJoin = .round
        layer.addSublayer(circuitInkLayer)
        circuitDraftLayer.fillColor = UIColor.clear.cgColor
        circuitDraftLayer.strokeColor = UIColor.systemBlue.cgColor
        circuitDraftLayer.lineWidth = 2
        circuitDraftLayer.lineCap = .round
        circuitDraftLayer.lineJoin = .round
        layer.addSublayer(circuitDraftLayer)
        lassoPreviewLayer.contentsGravity = .resize
        lassoPreviewLayer.isHidden = true
        layer.addSublayer(lassoPreviewLayer)
        lassoPathLayer.fillColor = UIColor.systemBlue.withAlphaComponent(0.05).cgColor
        lassoPathLayer.strokeColor = UIColor.systemBlue.cgColor
        layer.addSublayer(lassoPathLayer)
        lassoSelLayer.fillColor = UIColor.systemBlue.withAlphaComponent(0.06).cgColor
        lassoSelLayer.strokeColor = UIColor.systemBlue.cgColor
        layer.addSublayer(lassoSelLayer)

        updateLineWidths()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateLineWidths() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        selectionLayer.lineWidth = 2 * lineScale
        selectionLayer.lineDashPattern = [NSNumber(value: Double(6 * lineScale)), NSNumber(value: Double(4 * lineScale))]
        handleLayer.lineWidth = 2 * lineScale
        captureLayer.lineWidth = 2 * lineScale
        captureHandleLayer.lineWidth = 2 * lineScale
        eraserLayer.lineWidth = 1 * lineScale
        captureLayer.lineDashPattern = [NSNumber(value: Double(8 * lineScale)), NSNumber(value: Double(5 * lineScale))]
        tablePlusCircles.lineWidth = 1.5 * lineScale
        tablePlusMarks.lineWidth = 2 * lineScale
        gripLayer.lineWidth = 1.5 * lineScale
        pageContentLayer.lineWidth = 1 * lineScale
        pageContentLayer.lineDashPattern = [NSNumber(value: Double(4 * lineScale)), NSNumber(value: Double(4 * lineScale))]
        pageOutlineLayer.lineWidth = 2 * lineScale
        pageOutlineLayer.lineDashPattern = [NSNumber(value: Double(8 * lineScale)), NSNumber(value: Double(5 * lineScale))]
        pageHandleLayer.lineWidth = 2 * lineScale
        cellSelLayer.lineWidth = 2 * lineScale
        circuitFrameLayer.lineWidth = 1 * lineScale
        circuitFrameLayer.lineDashPattern = [NSNumber(value: Double(5 * lineScale)), NSNumber(value: Double(4 * lineScale))]
        circuitSelLayer.lineWidth = 6 * lineScale
        circuitWireSelLayer.lineWidth = 8 * lineScale
        circuitHandleLayer.lineWidth = 1.5 * lineScale
        circuitInkLayer.lineWidth = 2 * lineScale
        for l in [lassoPathLayer, lassoSelLayer] {
            l.lineWidth = 1.5 * lineScale
            l.lineDashPattern = [NSNumber(value: Double(6 * lineScale)), NSNumber(value: Double(4 * lineScale))]
        }
        moveHandleLayer.lineWidth = 1.5 * lineScale
        moveHandleMarks.lineWidth = 2 * lineScale
        CATransaction.commit()
    }

    // MARK: 電路圖

    func showCircuit(frame: CGRect?, selection: UIBezierPath?, wire: UIBezierPath? = nil, handles: UIBezierPath? = nil) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        circuitFrameLayer.path = frame.map { UIBezierPath(rect: $0).cgPath }
        circuitSelLayer.path = selection?.cgPath
        circuitWireSelLayer.path = wire?.cgPath
        circuitHandleLayer.path = handles?.cgPath
        CATransaction.commit()
    }

    /// 接線預覽：排好的直角導線，加上淡淡的原始筆跡
    func showCircuitDraft(_ pts: [CGPoint]?, ink: [CGPoint]?) {
        func polyline(_ pts: [CGPoint]?) -> CGPath? {
            guard let pts, let first = pts.first else { return nil }
            let p = UIBezierPath()
            p.move(to: first)
            for q in pts.dropFirst() { p.addLine(to: q) }
            return p.cgPath
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        circuitDraftLayer.path = polyline(pts)
        circuitInkLayer.path = polyline(ink)
        CATransaction.commit()
    }

    // MARK: 套索

    /// crossing：電路圖逆時針圈（碰到就選）畫成綠色
    func showLassoPath(_ pts: [CGPoint]?, crossing: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let color: UIColor = crossing ? .systemGreen : .systemBlue
        lassoPathLayer.strokeColor = color.cgColor
        lassoPathLayer.fillColor = color.withAlphaComponent(crossing ? 0.08 : 0.05).cgColor
        if let pts, let first = pts.first {
            let path = UIBezierPath()
            path.move(to: first)
            for p in pts.dropFirst() { path.addLine(to: p) }
            lassoPathLayer.path = path.cgPath
        } else {
            lassoPathLayer.path = nil
        }
        CATransaction.commit()
    }

    /// outline：使用者圈的形狀（有的話選取框照它畫，不縮成外框）
    func showLassoSelection(_ rect: CGRect?, handle: CGPoint? = nil, outline: [CGPoint]? = nil) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if rect != nil, let o = outline, o.count > 2 {
            lassoSelLayer.path = LassoSelection.path(o).cgPath
        } else {
            lassoSelLayer.path = rect.map { UIBezierPath(roundedRect: $0.insetBy(dx: -6 * lineScale, dy: -6 * lineScale), cornerRadius: 6 * lineScale).cgPath }
        }
        if let h = handle {
            let s = Self.handleSize * lineScale
            lassoResizeHandle.frame = CGRect(x: h.x - s / 2, y: h.y - s / 2, width: s, height: s)
        }
        lassoResizeHandle.isHidden = rect == nil || handle == nil
        CATransaction.commit()
    }

    func showLassoPreview(_ image: UIImage?, frame: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lassoPreviewLayer.contents = image?.cgImage
        lassoPreviewLayer.frame = frame
        lassoPreviewLayer.isHidden = image == nil
        CATransaction.commit()
    }

    func moveLassoPreview(to frame: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lassoPreviewLayer.frame = frame
        CATransaction.commit()
    }

    // MARK: 表格：填滿控制點、重複預覽、鎖定標記

    private let fillHandleLayer = CAShapeLayer()
    private let fillPreviewLayer = CAShapeLayer()
    /// 欄、列標頭的底色：一般、選到、鎖定、選到又鎖定
    private let headerLayers = (0..<4).map { _ in CAShapeLayer() }
    private var headerTexts: [CATextLayer] = []

    private func install(_ l: CAShapeLayer, fill: UIColor?, stroke: UIColor?, dashed: Bool = false) {
        guard l.superlayer == nil else { return }
        l.fillColor = fill?.cgColor
        l.strokeColor = stroke?.cgColor
        if dashed { l.lineDashPattern = [6, 4] }
        layer.addSublayer(l)
    }

    /// 選取範圍右下角的小圓點：拖曳就把這一組往下或往右重複
    func showFillHandle(_ p: CGPoint?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        install(fillHandleLayer, fill: .systemBlue, stroke: .white)
        let r = 7 * lineScale
        fillHandleLayer.lineWidth = 2 * lineScale
        fillHandleLayer.path = p.map { UIBezierPath(ovalIn: CGRect(x: $0.x - r, y: $0.y - r, width: r * 2, height: r * 2)).cgPath }
        CATransaction.commit()
    }

    /// 拖曳填滿控制點時，重複之後整組會佔的範圍
    func showFillPreview(_ rect: CGRect?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        install(fillPreviewLayer, fill: UIColor.systemBlue.withAlphaComponent(0.08), stroke: .systemBlue, dashed: true)
        fillPreviewLayer.lineWidth = 2 * lineScale
        fillPreviewLayer.lineDashPattern = [NSNumber(value: Double(6 * lineScale)), NSNumber(value: Double(4 * lineScale))]
        fillPreviewLayer.path = rect.map { UIBezierPath(rect: $0).cgPath }
        CATransaction.commit()
    }

    /// 表格上方的欄標頭（A B C…）、左邊的列標頭（1 2 3…）。點、拖曳選整欄整列；鎖定的是橘色
    struct TableHeader {
        var rect: CGRect
        var label: String
        var selected: Bool
        var locked: Bool
    }

    func showTableHeaders(_ headers: [TableHeader]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let fills: [UIColor] = [UIColor(white: 0.93, alpha: 1), UIColor.systemBlue.withAlphaComponent(0.85),
                                UIColor.systemOrange.withAlphaComponent(0.35), UIColor.systemOrange.withAlphaComponent(0.9)]
        for (l, f) in zip(headerLayers, fills) {
            install(l, fill: f, stroke: UIColor(white: 0.75, alpha: 1))
            l.lineWidth = 0.5 * lineScale
        }
        var paths = (0..<4).map { _ in UIBezierPath() }
        for h in headers { paths[(h.selected ? 1 : 0) + (h.locked ? 2 : 0)].append(UIBezierPath(rect: h.rect)) }
        for (l, p) in zip(headerLayers, paths) { l.path = headers.isEmpty ? nil : p.cgPath }
        while headerTexts.count < headers.count {
            let t = CATextLayer()
            t.alignmentMode = .center
            t.contentsScale = UIScreen.main.scale * 3
            layer.addSublayer(t)
            headerTexts.append(t)
        }
        let size = 11 * lineScale
        for (i, t) in headerTexts.enumerated() {
            guard i < headers.count else { t.isHidden = true; continue }
            let h = headers[i]
            t.isHidden = false
            t.string = h.label
            t.font = UIFont.systemFont(ofSize: size, weight: .semibold)
            t.fontSize = size
            t.foregroundColor = (h.selected ? UIColor.white : UIColor.darkGray).cgColor
            t.frame = CGRect(x: h.rect.minX, y: h.rect.midY - size * 0.65, width: h.rect.width, height: size * 1.4)
        }
        CATransaction.commit()
    }

    /// 擦線時會被擦掉的格線：蓋一層半透明白色，看起來變淡
    private let fadedLinesLayer = CAShapeLayer()

    func showFadedLines(_ segments: [(CGPoint, CGPoint)], width: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        install(fadedLinesLayer, fill: nil, stroke: UIColor.white.withAlphaComponent(0.7))
        fadedLinesLayer.lineCap = .butt
        fadedLinesLayer.lineWidth = width
        let path = UIBezierPath()
        for (a, b) in segments {
            path.move(to: a)
            path.addLine(to: b)
        }
        fadedLinesLayer.path = segments.isEmpty ? nil : path.cgPath
        CATransaction.commit()
    }

    /// 表格內選取的儲存格範圍
    func showCellSelection(_ rect: CGRect?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cellSelLayer.path = rect.map { UIBezierPath(rect: $0).cgPath }
        CATransaction.commit()
    }

    /// 表格左上角的移動控制點（十字箭頭）
    func showMoveHandle(_ p: CGPoint?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        moveHandleLayer.path = nil
        moveHandleMarks.path = nil
        if let p {
            let s = Self.handleSize * lineScale
            moveHandleImage.frame = CGRect(x: p.x - s / 2, y: p.y - s / 2, width: s, height: s)
            moveHandleImage.isHidden = false
        } else {
            moveHandleImage.isHidden = true
        }
        CATransaction.commit()
    }

    /// 電路元件旁的旋轉、翻轉、複製、刪除按鈕（文件座標的中心點；nil 隱藏）
    func showCircuitPartHandles(rotate: CGPoint?, flip: CGPoint?, copy: CGPoint?, delete: CGPoint?, labelResize: CGPoint? = nil) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let s = Self.handleSize * lineScale
        let items: [(CALayer, CGPoint?, CGFloat)] = [(circuitRotateHandle, rotate, 1), (circuitFlipHandle, flip, 1),
                                                     (circuitCopyHandle, copy, 1), (circuitDeleteHandle, delete, 1),
                                                     (circuitLabelResizeHandle, labelResize, Self.labelResizeHandleScale)]
        for (l, p, k) in items {
            if let p {
                l.frame = CGRect(x: p.x - s * k / 2, y: p.y - s * k / 2, width: s * k, height: s * k)
                l.isHidden = false
            } else {
                l.isHidden = true
            }
        }
        CATransaction.commit()
    }

    /// 選了整欄（整列）時兩側的「＋」（插入欄／列）
    func showTablePlus(_ plus: [CGPoint], grips: [CGPoint] = []) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let r = 11 * lineScale
        let circles = UIBezierPath()
        let marks = UIBezierPath()
        for p in plus {
            circles.append(UIBezierPath(ovalIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)))
            let m = r * 0.5
            marks.move(to: CGPoint(x: p.x - m, y: p.y))
            marks.addLine(to: CGPoint(x: p.x + m, y: p.y))
            marks.move(to: CGPoint(x: p.x, y: p.y - m))
            marks.addLine(to: CGPoint(x: p.x, y: p.y + m))
        }
        tablePlusCircles.path = plus.isEmpty ? nil : circles.cgPath
        tablePlusMarks.path = plus.isEmpty ? nil : marks.cgPath
        let g = UIBezierPath()
        let gr = 7 * lineScale
        for p in grips {
            g.append(UIBezierPath(ovalIn: CGRect(x: p.x - gr, y: p.y - gr, width: gr * 2, height: gr * 2)))
        }
        gripLayer.path = grips.isEmpty ? nil : g.cgPath
        CATransaction.commit()
    }

    /// 擴展頁面：整頁外框、原始內容範圍、8 個控制點
    func showPageHandles(full: CGRect?, content: CGRect?, handles: [CGPoint]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pageOutlineLayer.path = full.map { UIBezierPath(rect: $0).cgPath }
        pageContentLayer.path = content.map { UIBezierPath(rect: $0).cgPath }
        let s = 9 * lineScale
        let h = UIBezierPath()
        for p in handles {
            h.append(UIBezierPath(roundedRect: CGRect(x: p.x - s, y: p.y - s, width: s * 2, height: s * 2), cornerRadius: 3 * lineScale))
        }
        pageHandleLayer.path = handles.isEmpty ? nil : h.cgPath
        CATransaction.commit()
    }

    func showTableDraft(rect: CGRect?, xs: [CGFloat], ys: [CGFloat], live: (CGPoint, CGPoint)?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let path = UIBezierPath()
        if let r = rect {
            path.append(UIBezierPath(rect: r))
            for x in xs {
                path.move(to: CGPoint(x: x, y: r.minY))
                path.addLine(to: CGPoint(x: x, y: r.maxY))
            }
            for y in ys {
                path.move(to: CGPoint(x: r.minX, y: y))
                path.addLine(to: CGPoint(x: r.maxX, y: y))
            }
        }
        if let l = live {
            path.move(to: l.0)
            path.addLine(to: l.1)
        }
        draftLayer.path = path.isEmpty ? nil : path.cgPath
        CATransaction.commit()
    }

    /// edges：四邊中間的把手（文字框才有）
    func showSelection(_ rect: CGRect?, locked: Bool, handle: CGPoint?, edges: [(BoxEdge, CGPoint)] = []) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let r = rect {
            selectionLayer.path = UIBezierPath(rect: r.insetBy(dx: -4 * lineScale, dy: -4 * lineScale)).cgPath
            selectionLayer.strokeColor = (locked ? UIColor.systemOrange : UIColor.systemBlue).cgColor
        } else {
            selectionLayer.path = nil
        }
        handleLayer.path = nil
        if let h = handle {
            let s = Self.handleSize * lineScale
            resizeHandleImage.frame = CGRect(x: h.x - s / 2, y: h.y - s / 2, width: s, height: s)
            resizeHandleImage.isHidden = false
        } else {
            resizeHandleImage.isHidden = true
        }
        let s = Self.handleSize * lineScale * 0.85
        for (side, l) in edgeHandles {
            if let p = edges.first(where: { $0.0 == side })?.1 {
                l.frame = CGRect(x: p.x - s / 2, y: p.y - s / 2, width: s, height: s)
                l.isHidden = false
            } else {
                l.isHidden = true
            }
        }
        CATransaction.commit()
    }

    /// handles：兩端控制點（直線＋圓點，文件座標）；lineWidth 是直線的粗細
    func showTextRects(_ rects: [CGRect], handles: [(bar: (CGPoint, CGPoint), knob: CGPoint, radius: CGFloat)] = [],
                       lineWidth: CGFloat = 2) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let path = UIBezierPath()
        for r in rects { path.append(UIBezierPath(rect: r)) }
        textLayer.path = rects.isEmpty ? nil : path.cgPath
        let h = UIBezierPath()
        for x in handles {
            h.move(to: x.bar.0)
            h.addLine(to: x.bar.1)
            h.append(UIBezierPath(ovalIn: CGRect(x: x.knob.x - x.radius, y: x.knob.y - x.radius, width: x.radius * 2, height: x.radius * 2)))
        }
        textHandleLayer.lineWidth = lineWidth
        textHandleLayer.path = handles.isEmpty ? nil : h.cgPath
        CATransaction.commit()
    }

    /// 橡皮擦的圓圈：p＝圓心（文件座標），nil 收起來
    func showEraser(at p: CGPoint?, radius r: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        eraserLayer.path = p.map { UIBezierPath(ovalIn: CGRect(x: $0.x - r, y: $0.y - r, width: 2 * r, height: 2 * r)).cgPath }
        CATransaction.commit()
    }

    func showCapture(_ path: UIBezierPath?, handles: [CGPoint] = []) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        captureLayer.path = path?.cgPath
        let r = 7 * lineScale
        let h = UIBezierPath()
        for p in handles { h.append(UIBezierPath(ovalIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))) }
        captureHandleLayer.path = handles.isEmpty ? nil : h.cgPath
        CATransaction.commit()
    }
}
