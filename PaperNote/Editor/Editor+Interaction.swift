import UIKit
import PencilKit
import PDFKit
import PhotosUI

// MARK: - Gestures

extension NotebookViewController: UIGestureRecognizerDelegate {
    func setupGestures() {
        toolPan = UIPanGestureRecognizer(target: self, action: #selector(handleToolPan(_:)))
        toolPan.maximumNumberOfTouches = 1
        toolPan.delegate = self
        canvas.addGestureRecognizer(toolPan)

        textHandlePan = UIPanGestureRecognizer(target: self, action: #selector(handleTextHandlePan(_:)))
        textHandlePan.maximumNumberOfTouches = 1
        textHandlePan.delegate = self
        canvas.addGestureRecognizer(textHandlePan)

        doubleTapGesture = EditDoubleTapRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTapGesture.delegate = self
        canvas.addGestureRecognizer(doubleTapGesture)

        tapGesture = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tapGesture.delegate = self
        canvas.addGestureRecognizer(tapGesture)

        longPressGesture = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPressGesture.minimumPressDuration = 0.45
        longPressGesture.delegate = self
        canvas.addGestureRecognizer(longPressGesture)

        textLongPress = UILongPressGestureRecognizer(target: self, action: #selector(handleTextLongPress(_:)))
        textLongPress.minimumPressDuration = 0.5
        textLongPress.delegate = self
        canvas.addGestureRecognizer(textLongPress)

        setupEraser()

        // 記住筆尖最後的位置（調色盤小圖示出現在這附近）
        pencilPointTracker = TouchTracker(target: nil, action: nil)
        pencilPointTracker.coordinateView = view
        pencilPointTracker.delegate = self
        pencilPointTracker.onPoint = { [weak self] p in
            self?.lastPencilPoint = p
            self?.lastPencilTime = CACurrentMediaTime()
        }
        pencilPointTracker.onBegan = { [weak self] _ in
            guard let self else { return }
            self.pencilDown = true
            // 選單開著時用筆碰頁面：和手指一樣，請選單自己關完（見 finishToolbarMenus）。
            // 系統沒關完的話，選單留下的容器會把之後的觸碰收走，筆的放開送不到頁面
            let leftover = self.finishToolbarMenus()
            // 頁面還在慣性捲動時下筆：先停住，筆跡才不會跟著頁面滑走
            self.canvas.stopMomentum()
            self.holdToShape.pencilTouchedDown()
            let g = self.canvas.drawingGestureRecognizer
            let since = self.pkUsingSince.map { String(format: "%.1fs", CACurrentMediaTime() - $0) } ?? "nil"
            DebugLog.add("pencil down tool=\(self.tool) customInk=\(self.customInkActive) drawGR enabled=\(g.isEnabled) state=\(g.state.rawValue) pkUsing=\(since) presented=\(self.presentedViewController.map { String(describing: type(of: $0)) } ?? "nil")\(leftover)")
            // 保險：筆、螢光筆用 PencilKit 寫時，PencilKit 的書寫手勢一定要開著（橡皮擦是 App 自己擦）
            if self.tool.isInking, !g.isEnabled { g.isEnabled = true }
            // 上一筆一直沒收到「結束」：PencilKit 卡在書寫中，之後的筆都會被忽略 → 重設書寫手勢
            if self.tool.isInking, let s = self.pkUsingSince, CACurrentMediaTime() - s > 0.8 {
                DebugLog.add("pencilkit stuck in a stroke, resetting drawing gesture")
                self.pkUsingSince = nil
                g.isEnabled = false
                g.isEnabled = true
            }
        }
        pencilPointTracker.onEnded = { [weak self] in
            self?.pencilDown = false
            self?.lastPencilTime = CACurrentMediaTime()
        }
        canvas.addGestureRecognizer(pencilPointTracker)

        // 停住變直線：只偵測，不碰 PencilKit 的書寫手勢
        holdRecognizer = PencilHoldRecognizer(target: nil, action: nil)
        holdRecognizer.coordinateView = pagesContainer
        holdRecognizer.delegate = self
        holdRecognizer.onHold = { [weak self] pts in self?.holdToShape.hold(pts) }
        holdRecognizer.onMove = { [weak self] p in self?.holdToShape.move(p) }
        holdRecognizer.onEnd = { [weak self] p, cancelled in self?.holdToShape.end(p, cancelled: cancelled) }
        canvas.addGestureRecognizer(holdRecognizer)

        palmBlocker = PalmBlocker(target: nil, action: nil)
        palmBlocker.delegate = self
        palmBlocker.isPalm = { [weak self] t, together in
            guard let self else { return false }
            let palm = self.isPalmTouch(t, together: together)
            // 除錯紀錄：每個手指觸碰被判成手掌與否，以及判斷的依據
            if t.type == .direct {
                let since = String(format: "%.2f", CACurrentMediaTime() - self.lastPencilTime)
                let p = t.location(in: self.view)
                let rel = self.lastPencilPoint.map { String(format: "(%.0f, %.0f)", p.x - $0.x, p.y - $0.y) } ?? "nil"
                let busy = self.busyGestures() + self.finishToolbarMenus()
                DebugLog.add("finger down r=\(String(format: "%.1f", t.majorRadius)) together=\(together) palm=\(palm) pencilDown=\(self.pencilDown) sincePencil=\(since)s fromPencil=\(rel) holdingPalm=\(self.palmBlocker.holdingPalm) busy=\(busy)")
                if let dump = self.uiTestDump {
                    dump.accessibilityLabel = "down: " + busy
                    // 手指開始移動之後再看一次（捲動手勢這時候該開始了）
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self, weak dump] in
                        guard let self, let dump else { return }
                        dump.accessibilityLabel = "down: " + busy + " ｜ moving: " + self.busyGestures()
                    }
                }
            }
            return palm
        }
        palmBlocker.isLatePalm = { [weak self] t in self?.isLatePalm(t) ?? false }
        palmBlocker.canvasPosition = { [weak self] in
            guard let self else { return .init(offset: .zero, zoom: 1) }
            return .init(offset: self.canvas.contentOffset, zoom: self.canvas.zoomScale)
        }
        palmBlocker.onLatePalm = { [weak self] start in self?.undoPalmScroll(to: start) }
        canvas.addGestureRecognizer(palmBlocker)

        setupInkCapture()

    }

    func updateGestureAvailability() {
        toolPan.isEnabled = tool.usesToolPan
        // 筆／橡皮擦／套索模式下，手指點物件也能直接選取（見 shouldReceive）
        tapGesture.isEnabled = true
        // 每個工具都開著：手指點兩下表格、電路圖就編輯（收哪些觸碰見 shouldReceive）
        doubleTapGesture.isEnabled = true
        pencilPointTracker.isEnabled = true
        holdRecognizer.isEnabled = tool.isInking && settings.shapeSnap && !customInkActive
        inkRecognizer.isEnabled = customInkActive
        inkRecognizer.allowFinger = settings.fingerDrawing
        holdRecognizer.allowFinger = settings.fingerDrawing
        eraserCapture.isEnabled = tool == .eraser
        eraserCapture.allowFinger = settings.fingerDrawing
        longPressGesture.isEnabled = tool == .select || tool == .image || tool == .sticker
        textLongPress.isEnabled = true
        textHandlePan.isEnabled = true
        // 預覽模式只能捲動、縮放
        if previewMode {
            let off: [UIGestureRecognizer] = [toolPan, tapGesture, doubleTapGesture, longPressGesture, textLongPress, textHandlePan,
                                              holdRecognizer, inkRecognizer, eraserCapture]
            for g in off { g.isEnabled = false }
        }
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if g === toolPan {
            if tool == .lasso { DebugLog.add("lasso pan should begin") }
            switch tool {
            case .capture, .textSelect, .tableDraw:
                return true
            case .select, .image, .sticker:
                // 用手指剛碰到的位置判斷：拖曳要移動一小段才開始，那時手指已經離開格線了
                let q = panTouchDownPoint(g)
                guard editingTextView == nil else { return false }
                if dragTarget(at: q) != nil || ((tool == .select || tool == .sticker) && lassoGrab(at: q) != nil) { return true }
                // 選著物件時工具列亮的是套索：Pencil 從空白處拖就是用套索圈（手指照樣捲動頁面）
                return tool == .select && toolPanByDrawingTouch
            case .pageResize:
                // 用剛碰到的位置判斷（拖曳要移動一小段才開始，那時手指可能已經離開控制點）
                return pageHandle(at: panTouchDownPoint(g)) != nil
            case .lasso:
                return true
            case .circuit:
                return circuitPanShouldBegin(at: panTouchDownPoint(g))
            default:
                return false
            }
        }
        return true
    }

    /// 這個手指觸碰是不是手掌（寫字時壓在螢幕上的手）。together：連這個在內，螢幕上同時按著幾個手指觸碰。
    /// 觸碰半徑是一格一格的（31.3、41.7、52.1、62.6、73.0…）。實機紀錄：手指（含用指腹滑）最大 52.1；
    /// 手掌常常只回報 31～62，一個觸碰分不出來，但手掌放下去是好幾個觸碰一起出現。
    /// 不看筆離開多久、也不看在筆的哪一邊：筆離開螢幕之後才放下的一兩根手指，一律可以捲動、縮放
    /// （常常手一拿開就在剛寫的字右邊滑、縮放）。按下時跟手指一樣大的手掌，大多碰一下就放開、沒有移動，
    /// 不會捲動頁面；會移動的，壓著壓著會變大，那時再認出來（見 isLatePalm）。
    /// 寫字時就壓著的手，PalmBlocker 會一直把它當手掌到它離開為止
    func isPalmTouch(_ t: UITouch, together: Int = 1) -> Bool {
        let mode = settings.palmRejection
        guard mode != "off", t.type == .direct else { return false }
        // 比手指大一格以上：手掌（手指壓得再用力也沒超過 52.1）
        if t.majorRadius >= 60 { return true }
        // 筆尖正在接觸螢幕（超過 3 秒沒收到筆尖移動就不算「正在寫字」，避免狀態卡住讓頁面一直沒反應）
        if pencilDown && CACurrentMediaTime() - lastPencilTime < 3 { return true }
        // 三個以上一起按下：整個手放上去（畫布沒有三指的手勢）
        return together >= 3
    }

    /// 按下時當成手指、壓著的時候變大的觸碰是不是手掌。實機標記（137 個觸碰）：手指從按下到放開最大 62.6；
    /// 會讓頁面跑掉的手掌按下時 52.1，移動中變成 73、114.7
    func isLatePalm(_ t: UITouch) -> Bool {
        settings.palmRejection != "off" && t.type == .direct && t.majorRadius >= 70
    }

    /// 手指捲動、縮放到一半才認出是手掌：停下來，頁面放回這個觸碰按下時的位置、大小
    func undoPalmScroll(to start: PalmBlocker.CanvasPosition) {
        // 關掉再打開：進行中的捲動、縮放手勢會被取消（之後的觸碰照常）
        let scrolling: [UIGestureRecognizer?] = [canvas.panGestureRecognizer, canvas.pinchGestureRecognizer]
        for g in scrolling.compactMap({ $0 }) {
            g.isEnabled = false
            g.isEnabled = true
        }
        canvas.stopMomentum()
        if canvas.zoomScale != start.zoom { canvas.setZoomScale(start.zoom, animated: false) }
        canvas.contentOffset = start.offset
        DebugLog.add("late palm r grew: undo scroll to \(start.offset) zoom \(start.zoom)")
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // 手掌只擋畫布的捲動與縮放，其他手勢（含 PencilKit 書寫）照常
        if g === palmBlocker || other === palmBlocker {
            let o = g === palmBlocker ? other : g
            return !(o === canvas.panGestureRecognizer || o === canvas.pinchGestureRecognizer)
        }
        // 被動追蹤筆尖的辨識器要和 PencilKit 同時運作
        let passive: [UIGestureRecognizer?] = [holdRecognizer, pencilPointTracker]
        if passive.contains(where: { $0 === g || $0 === other }) { return true }
        // 開了「用手指書寫」：寫字、擦除在手指一碰到就開始，不同時辨識的話點兩下永遠輪不到
        guard g === doubleTapGesture || other === doubleTapGesture else { return false }
        let o = g === doubleTapGesture ? other : g
        return o === inkRecognizer || o === eraserCapture || o === canvas.drawingGestureRecognizer
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
        g === tapGesture && other === doubleTapGesture && tool == .select && tapWaitsForDoubleTap(at: g.location(in: pagesContainer))
    }

    /// 選取工具點一下要不要先等「點兩下」失敗（大約 0.3～0.5 秒）。只有點一下會打開選單時要等：
    /// 點在選起來的物件上（表格是選起來的格子上），不等的話點兩下會先閃出選單。
    /// 選物件、選格子本來就是點兩下（打字、編輯）的第一步，馬上做；筆跡、空白處也馬上
    func tapWaitsForDoubleTap(at p: CGPoint) -> Bool {
        guard let hit = hitElement(at: p), hit == selected, case let (pi, ei)? = locate(hit) else { return false }
        guard pages[pi].elements[ei].isTable else { return true }
        return tableCellSel != nil && tableSelectionDocRect()?.contains(p) == true
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        // 自製筆刷接住 Pencil 後，PencilKit 的書寫與頁面捲動都不會開始（不用開關 PencilKit 的手勢）
        if g === inkRecognizer {
            return customInkActive && (other === canvas.drawingGestureRecognizer || other === canvas.panGestureRecognizer)
        }
        // 橡皮擦也一樣：接住 Pencil 後頁面不會跟著捲動
        if g === eraserCapture {
            return tool == .eraser && (other === canvas.drawingGestureRecognizer || other === canvas.panGestureRecognizer)
        }
        // 按在文字選取的控制點上：拖控制點，不捲動、不重新選
        if g === textHandlePan { return other === canvas.panGestureRecognizer || other === toolPan }
        return g === toolPan && other === canvas.panGestureRecognizer && tool.panYieldsToScroll
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if g === tapGesture { tapOnlyClears = false }
        // 手掌的觸碰不觸發點選、長按、拖曳物件
        if g !== palmBlocker, touch.type == .direct, isPalmTouch(touch) { return false }
        // 編輯文字時，點文字框內部交給 UITextView
        if let tv = editingTextView, touch.view?.isDescendant(of: tv) == true { return false }
        // 自製筆刷只收 Pencil（開了「用手指書寫」才收手指）；沒收到觸碰就不會擋住頁面捲動
        if g === inkRecognizer || g === eraserCapture { return touch.type == .pencil || settings.fingerDrawing }
        // 控制點：手指、Pencil 都可以拖；沒按在控制點上就不收，不會擋住捲動
        if g === textHandlePan { return textHandle(at: touch.location(in: pagesContainer)) != nil }
        if g === textLongPress {
            // 按住控制點準備拖：不要重新選字
            if textHandle(at: touch.location(in: pagesContainer)) != nil { return false }
            // 手指長按：剪貼簿有東西就能貼上；PDF 頁面上也可以選字（選取工具有自己的長按選單）
            // 套索、截圖工具 Pencil 長按也可以貼上（套索長按圈選範圍內則打開套索選單）
            guard tool != .select, !(settings.fingerDrawing && tool.isDrawing) else { return false }
            let p = touch.location(in: pagesContainer)
            if tool == .lasso, lassoSelectionHit(p) { return true }
            if touch.type == .pencil { return (tool == .lasso || tool == .capture) && clipboardHasContent }
            guard touch.type == .direct, let i = pageIndex(containing: p) else { return false }
            return clipboardHasContent || session.pdfPage(for: pages[i]) != nil
        }
        if g === doubleTapGesture { return doubleTapShouldReceive(touch) }
        if g === toolPan, toolPan.numberOfTouches == 0 {
            toolPanByDrawingTouch = touch.type == .pencil || settings.fingerDrawing
        }
        // 擴展頁面：選著的那一頁的控制點手指也能拉（按在控制點上不是捲動）；點一下換要擴展的頁面（頁面不是物件）
        if tool == .pageResize, touch.type == .direct, !settings.fingerDrawing, g === toolPan || g === tapGesture {
            return g === tapGesture || pageHandle(at: touch.location(in: pagesContainer)) != nil
        }
        // 手指（沒開「用手指書寫」）點空白處：取消選取。筆尖剛離開時碰到的是寫字的手、捲動中的是要停下來，都不算
        if g === tapGesture, touch.type == .direct, !settings.fingerDrawing,
           fingerTapClears(at: touch.location(in: pagesContainer)) {
            tapOnlyClears = CACurrentMediaTime() - lastPencilTime >= 0.5 && !canvas.isDecelerating
            return tapOnlyClears
        }
        // 手指（沒開「用手指書寫」）：只能拖動、點已經選起來的東西（和旁邊的控制點、按鈕），不能選新的；
        // 其他地方交給捲動、縮放頁面
        if touch.type == .direct, !settings.fingerDrawing,
           g === tapGesture || g === toolPan || g === longPressGesture {
            return fingerReachesSelection(at: touch.location(in: pagesContainer))
        }
        // 截圖、PDF 文字、手繪表格、套索：沒開「用手指書寫」時只接受 Pencil，手指只用來捲動
        if g === toolPan, tool.drawsWithPan {
            // 套索：手指按在圈選範圍內（或縮放把手上）可以直接拖著移動、縮放（範圍外照樣捲動頁面）
            if tool == .lasso, touch.type == .direct, lassoGrab(at: touch.location(in: pagesContainer)) != nil { return true }
            return touch.type == .pencil || settings.fingerDrawing
        }
        // 套索模式下 Pencil 或手指點鎖頭都可以
        if g === tapGesture, tool == .lasso, lockIconHit(at: touch.location(in: pagesContainer)) != nil { return true }
        if g === tapGesture, tool.isDrawing {
            // 筆、螢光筆：Pencil 的點交給 PencilKit（手指已經在上面處理）
            return false
        }
        return true
    }

    /// 點兩下收不收這個觸碰。手指：表格、電路圖上任何工具都收；Pencil：只有選取工具（別的工具是寫字、畫圖）
    private func doubleTapShouldReceive(_ touch: UITouch) -> Bool {
        let first = !doubleTapGesture.inProgress
        if first { stepBeforeEditTap = nil }
        guard touch.type == .direct else { return tool == .select }
        let p = touch.location(in: pagesContainer)
        if fingerEditTarget(at: p) != nil {
            // 筆尖剛離開：碰到表格的是寫字的手
            if tool != .select, CACurrentMediaTime() - lastPencilTime < 0.5 { return false }
            if first, settings.fingerDrawing, tool != .select { stepBeforeEditTap = history.topStepID ?? 0 }
            return true
        }
        return tool == .select && (settings.fingerDrawing || fingerReachesSelection(at: p))
    }

    /// 手指在 p 點兩下要編輯的表格、電路圖。正在編輯的電路圖除外（第二下是改名）；
    /// 電路工具開了「用手指書寫」時，手指在電路圖上是放、選元件
    func fingerEditTarget(at p: CGPoint) -> ElementRef? {
        guard let hit = hitElement(at: p), case let (pi, ei)? = locate(hit) else { return nil }
        let e = pages[pi].elements[ei]
        if e.isTable { return hit }
        guard e.isCircuit else { return nil }
        if tool == .circuit, settings.fingerDrawing || hit == circuitTarget { return nil }
        return hit
    }

    /// 有東西選著，p 是旁邊什麼都沒有的地方（手指點一下就取消選取）
    private func fingerTapClears(at p: CGPoint) -> Bool {
        switch tool {
        case .select, .lasso, .image, .sticker:
            return (selected != nil || lassoSel != nil) && isBlank(at: p)
        case .circuit:
            guard lockIconHit(at: p) == nil, !circuitSelectionHit(at: p), circuitHit(at: p) == nil else { return false }
            // 沒選著元件：點在電路圖外面才算，裡面是在編輯它
            return circuitSel != nil || (circuitTarget != nil && hitElement(at: p) == nil)
        default:
            return false
        }
    }

    /// 沒有物件，也不是選起來的東西的控制點、按鈕（筆跡不算：手指本來就不能選）
    private func isBlank(at p: CGPoint) -> Bool {
        guard hitElement(at: p) == nil, lockIconHit(at: p) == nil, lassoGrab(at: p) == nil, dragTarget(at: p) == nil else { return false }
        let z = canvas.zoomScale
        if let t = imageDeleteTarget(), t.point.distance(to: p) < 20 / z { return false }
        guard let h = selectedTableHandles()?.handles else { return true }
        return !(h.plusCols + h.plusRows).contains { $0.point.distance(to: p) < 18 / z }
    }

    private func clearSelectionByTap(at p: CGPoint) {
        endTextEditing()
        if tool == .circuit {
            // 外框跟著收掉；點在電路圖裡面的空白只取消元件
            circuitSel = nil
            if let ref = circuitTarget, let info = circuitInfo(ref),
               !docFrame(of: info.element, pageIndex: info.pi).contains(p) {
                circuitTarget = nil
            }
            rebuildSubBar()
            updateCircuitChrome()
        } else {
            clearLassoSelection()
            select(nil)
        }
        DebugLog.add("tap clears selection")
    }

    /// 手指按的地方是不是已經選起來的東西：選起來的物件（含表格的標頭、＋、控制點）、套索圈起來的範圍和縮放把手、
    /// 選起來的電路元件／導線和旁邊的按鈕；鎖頭也可以點
    func fingerReachesSelection(at p: CGPoint) -> Bool {
        if lockIconHit(at: p) != nil { return true }
        if lassoGrab(at: p) != nil { return true }
        if tool == .circuit { return circuitSelectionHit(at: p) }
        if dragTarget(at: p) != nil { return true }
        guard let s = selected, case let (pi, ei)? = locate(s) else { return false }
        // 點到別的物件：不能用手指選
        if let hit = hitElement(at: p), hit != s { return false }
        // 選起來的物件，和旁邊一圈（表格的標頭、＋在外框外面）
        let m = 60 / canvas.zoomScale
        return docFrame(of: pages[pi].elements[ei], pageIndex: pi).insetBy(dx: -m, dy: -m).contains(p)
    }

    /// 工具列的選單開著時滑頁面：頁面跟著捲、選單也看不見了，但系統沒有真的把選單關完（選單的容器還留在視窗裡），
    /// 之後系統一直當作選單還開著：幫選單捲動頁面的手勢（_UIPassthroughScrollGestureRecognizer）每次都先開始，頁面自己的捲動就開始不了。
    /// 手指碰到頁面時，請工具列上有選單的按鈕把選單關完（碰到頁面本來就該關掉選單）；
    /// 選單的容器還留在視窗裡（系統沒收掉）就拿掉。回傳留下來的容器（除錯用）
    func finishToolbarMenus() -> String {
        func walk(_ v: UIView) {
            if let b = v as? UIButton, b.menu != nil { b.contextMenuInteraction?.dismissMenu() }
            v.subviews.forEach(walk)
        }
        walk(topBar)
        walk(subBarStack)
        guard let window = view.window else { return "" }
        var left: [String] = []
        // 最外層的選單容器（裡面的不用再找）
        func find(_ v: UIView) {
            if String(describing: type(of: v)).contains("ContextMenu") {
                left.append("\(type(of: v))[\(Int(v.frame.width))x\(Int(v.frame.height)) sub=\(v.subviews.count)]")
                v.removeFromSuperview()
                return
            }
            v.subviews.forEach(find)
        }
        for w in window.windowScene?.windows ?? [window] { find(w) }
        if !left.isEmpty { DebugLog.add("removed leftover menu container " + left.joined(separator: " ")) }
        return left.isEmpty ? "" : " leftover=" + left.joined(separator: " ")
    }

    /// 畫面上有系統選單（工具列按鈕的選單、長按選單）
    private func menuOnScreen(in window: UIWindow) -> Bool {
        let windows = window.windowScene?.windows ?? [window]
        func has(_ v: UIView) -> Bool {
            if String(describing: type(of: v)).contains("ContextMenu") && !v.isHidden && v.alpha > 0.01 { return true }
            return v.subviews.contains(where: has)
        }
        return windows.contains { !$0.isHidden && has($0) }
    }

    /// 除錯：手指剛按下時，畫布上不在待命狀態（或被關掉）的手勢。頁面捲不動時看是誰卡住
    func busyGestures() -> String {
        var out: [String] = []
        func walk(_ v: UIView) {
            for g in v.gestureRecognizers ?? [] where g !== palmBlocker {
                let off = !g.isEnabled && (g === canvas.panGestureRecognizer || g === canvas.pinchGestureRecognizer)
                if g.state != .possible || off {
                    out.append("\(type(of: g))(\(g.state.rawValue)\(g.isEnabled ? "" : ",off"))")
                }
            }
            v.subviews.forEach(walk)
        }
        walk(canvas)
        // 畫布上層（一路到視窗）的手勢：開始了就會擋住畫布的捲動
        var v = canvas.superview
        while let s = v {
            for g in s.gestureRecognizers ?? [] where g.state != .possible {
                out.append("^\(type(of: s)).\(type(of: g))(\(g.state.rawValue)\(g.isEnabled ? "" : ",off"))")
            }
            v = s.superview
        }
        let pan = canvas.panGestureRecognizer
        let draw = canvas.drawingGestureRecognizer
        out.append("pan=\(pan.state.rawValue)\(pan.isEnabled ? "" : ",off") draw=\(draw.state.rawValue)\(draw.isEnabled ? "" : ",off") touches=\(PalmBlocker.lastTouchCount) dragging=\(canvas.isDragging) tracking=\(canvas.isTracking) decel=\(canvas.isDecelerating) menu=\(view.window.map(menuOnScreen) ?? false)")
        return out.joined(separator: " ")
    }

    /// 拖曳手勢要移動一小段才會開始，這裡扣掉已移動的距離，得到筆尖剛碰到的位置
    func panTouchDownPoint(_ g: UIGestureRecognizer) -> CGPoint {
        let p = g.location(in: pagesContainer)
        guard let pan = g as? UIPanGestureRecognizer else { return p }
        let t = pan.translation(in: pagesContainer)
        return CGPoint(x: p.x - t.x, y: p.y - t.y)
    }

    @objc func handleToolPan(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: pagesContainer)
        if g.state == .began { DebugLog.add("tool pan began tool=\(tool)") }
        switch tool {
        case .capture: handleCapturePan(g, p)
        case .textSelect: handleTextPan(g, g.state == .began ? panTouchDownPoint(g) : p)
        // 選取工具選起的筆跡：和套索圈到的一樣拖曳移動、縮放
        case .select where lassoMoveStart != nil || (g.state == .began && lassoGrab(at: panTouchDownPoint(g)) != nil):
            handleLassoPan(g, g.state == .began ? panTouchDownPoint(g) : p)
        // 選著物件、從空白處拖：換回套索圈選（工具列上本來就亮著套索）
        case .select where g.state == .began && dragTarget(at: panTouchDownPoint(g)) == nil:
            select(nil)
            setTool(.lasso)
            handleLassoPan(g, panTouchDownPoint(g))
        // 貼紙工具選起來的筆跡貼紙：和套索圈到的一樣拖曳移動、縮放
        case .sticker where lassoMoveStart != nil || (g.state == .began && lassoGrab(at: panTouchDownPoint(g)) != nil):
            handleLassoPan(g, g.state == .began ? panTouchDownPoint(g) : p)
        case .select, .image, .sticker: handleElementPan(g, g.state == .began ? panTouchDownPoint(g) : p)
        case .pageResize: handlePageResizePan(g, g.state == .began ? panTouchDownPoint(g) : p)
        case .lasso: handleLassoPan(g, g.state == .began ? panTouchDownPoint(g) : p)
        case .tableDraw: handleTableDrawPan(g, p)
        case .circuit: handleCircuitPan(g, p)
        default: break
        }
    }

    @objc func handleTap(_ g: UITapGestureRecognizer) {
        let p = g.location(in: pagesContainer)
        if tapOnlyClears {
            tapOnlyClears = false
            clearSelectionByTap(at: p)
            return
        }
        if editingTextView != nil {
            // 點在空白處：一下就結束打字並取消選取（要先看，結束打字會拿掉空的文字框）
            let clears = tool == .select && isBlank(at: p)
            endTextEditing()
            if clears { clearSelectionByTap(at: p) }
            return
        }
        switch tool {
        case .lasso:
            // 套索也是選取工具：點物件選起物件（表格選那一格），點筆跡選那一筆
            if let ref = lockIconHit(at: p) {
                toggleLock(ref)
            } else if lassoSelectionHit(p) {
                presentLassoMenu()
            } else if let hit = hitElement(at: p) {
                clearLassoSelection()
                setTool(.select)
                select(hit)
                if case let (pi, ei)? = locate(hit), pages[pi].elements[ei].isTable { updateCellSelection(from: p, to: p) }
            } else if let ink = inkSelection(at: p) {
                selectInk(ink)
            } else {
                clearLassoSelection()
            }
        case .pen, .highlighter, .eraser:
            if let hit = hitElement(at: p) {
                setTool(.select)
                select(hit)
                if case let (pi, ei)? = locate(hit), pages[pi].elements[ei].isTable { updateCellSelection(from: p, to: p) }
            }
        case .select:
            if handleTablePlusTap(at: p) { return }
            // 點標頭：選整欄（整列）；已經選起來的再點一下，打開列與欄的選單
            if let h = tableHeaderHit(at: p) {
                if isTableHeaderSelected(h) {
                    presentTableHeaderMenu(h, at: p)
                } else {
                    selectTableHeaders(h)
                }
                return
            }
            if handleImageDeleteTap(at: p) { return }
            if let ref = lockIconHit(at: p) {
                toggleLock(ref)
                return
            }
            // 點在選起來的筆跡上：打開選單（和套索一樣）
            if lassoSelectionHit(p) {
                presentLassoMenu()
                return
            }
            // 點在筆跡上就選筆跡（選起來的物件、表格優先，才能繼續操作它）
            if hitElement(at: p).map({ $0 != selected }) ?? true, let ink = inkSelection(at: p) {
                selectInk(ink)
                return
            }
            clearLassoSelection()
            if let hit = hitElement(at: p) {
                if case let (pi, ei)? = locate(hit), pages[pi].elements[ei].isTable {
                    // 點在選起來的格子上：打開選單（和套索一樣）；點別格：改選那一格。打字是點兩下
                    if hit == selected, tableCellSel != nil, let sel = tableSelectionDocRect(), sel.contains(p) {
                        presentMenu(elementMenu(hit, at: p), atDocPoint: p, avoiding: sel)
                    } else {
                        if hit != selected { select(hit) }
                        updateCellSelection(from: p, to: p)
                    }
                } else if hit == selected {
                    presentMenu(elementMenu(hit, at: p), atDocPoint: p)
                } else {
                    select(hit)
                }
            } else {
                select(nil)
            }
        case .textSelect:
            // 點在選到的字上：再打開選單；點別的地方：結束選字，回到原本的工具
            if let ts = textSelection, textSelectionHit(p, ts) || textHandle(at: p) != nil {
                presentTextMenu(ts)
            } else {
                endTextSelection()
            }
        case .capture:
            if let region = captureRegion, region.bounds.contains(p) {
                finishCapture(region)
            } else {
                clearCapture()
            }
        case .pageResize:
            if let i = pageIndex(containing: p) {
                resizePageIndex = i
                updatePageResizeChrome()
            }
        case .image, .sticker:
            // 圖片、貼紙工具：點圖片選起來（可以拖曳、拉右下角調整大小），點空白處取消；左上角的鎖頭、紅色叉叉也能點
            if handleImageDeleteTap(at: p) { return }
            if let ref = lockIconHit(at: p) {
                toggleLock(ref)
                return
            }
            if tool == .sticker {
                // 筆跡貼紙（貼上的是真的筆跡）：點一下整張選起來，再點一下打開選單
                if lassoSel != nil, lassoSelectionHit(p) {
                    presentLassoMenu()
                    return
                }
                if hitElement(at: p) == nil, let sel = stickerInkSelection(at: p) {
                    selectInk(sel)
                    return
                }
                clearLassoSelection()
            }
            if let hit = hitElement(at: p), case let (pi, ei)? = locate(hit), case .image = pages[pi].elements[ei].content {
                select(hit)
            } else if tool == .sticker, let s = stickerStrip.selectedSticker, pageIndex(containing: p) != nil {
                // 選著下面那一排的貼紙：點頁面就貼在那裡
                placeSticker(s, at: p)
            } else {
                select(nil)
            }
        case .tableDraw:
            break
        case .circuit:
            handleCircuitTap(at: p)
        }
    }

    @objc func handleDoubleTap(_ g: UITapGestureRecognizer) {
        let p = g.location(in: pagesContainer)
        guard let step = stepBeforeEditTap else {
            editElement(at: p)
            return
        }
        stepBeforeEditTap = nil
        // 這時第二下還沒寫完（PencilKit 的那一筆也晚一點才送來）：等它記好，再一起收回
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }
            self.discardEdits(after: step)
            self.editElement(at: p)
        }
    }

    /// 點兩下：表格打字、電路圖切到電路工具；選取工具裡還有文字框、圖片
    private func editElement(at p: CGPoint) {
        guard tool == .select || fingerEditTarget(at: p) != nil else { return }
        guard let hit = hitElement(at: p), case let (pi, ei)? = locate(hit) else { return }
        let e = pages[pi].elements[ei]
        if tool != .select {
            if e.isCircuit {
                editCircuit(hit)
                return
            }
            setTool(.select)
        }
        select(hit)
        switch e.content {
        case let .table(t):
            let local = p - contentOrigin(pi) - e.frame.origin
            guard let cell = t.cell(at: local) else { return }
            // 先結束上一格的打字：打字中不會更新選到的格子
            endTextEditing()
            updateCellSelection(from: p, to: p)
            beginTextEditing(hit, cell: cell)
            DebugLog.add("double tap edit table r\(cell.row) c\(cell.col)")
        case .text:
            beginTextEditing(hit, cell: nil)
        case .image:
            presentMenu(elementMenu(hit, at: p), atDocPoint: p)
        case .circuit:
            editCircuit(hit)
        }
    }

    /// 切到電路工具編輯這個電路圖
    func editCircuit(_ ref: ElementRef) {
        if case let (pi, ei)? = locate(ref), pages[pi].elements[ei].locked {
            showToast(L("電路圖已鎖定，點鎖頭解除才能編輯"))
            return
        }
        setTool(.circuit)
        // 從別的電路圖換過來：選著的元件是那一張的
        if circuitTarget != ref { circuitSel = nil }
        circuitTarget = ref
        rebuildSubBar()
        updateCircuitChrome()
    }

    /// 筆模式下手指長按 PDF 文字 → 選取單字並顯示翻譯選單
    @objc func handleTextLongPress(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began else { return }
        let p = g.location(in: pagesContainer)
        if tool == .lasso, lassoSelectionHit(p) {
            presentLassoMenu()
            return
        }
        let onPDF = pageIndex(containing: p).map { session.pdfPage(for: pages[$0]) != nil } ?? false
        guard clipboardHasContent else {
            if onPDF {
                setTool(.textSelect)
                tapText(at: p)
            }
            return
        }
        var items: [UIMenuElement] = [
            UIAction(title: L("貼上"), image: UIImage(systemName: "doc.on.clipboard")) { [weak self] _ in self?.pasteFromClipboard(at: p) },
        ]
        if onPDF {
            items.append(UIAction(title: L("選取文字"), image: UIImage(systemName: "character.cursor.ibeam")) { [weak self] _ in
                self?.setTool(.textSelect)
                self?.tapText(at: p)
            })
        }
        presentMenu(UIMenu(children: items), atDocPoint: p)
    }

    /// 剪貼簿裡有可以貼上的東西（截圖、圖片、文字、套索或物件拷貝）
    var clipboardHasContent: Bool {
        let pb = UIPasteboard.general
        if let c = lassoClipboard, c.changeCount == pb.changeCount { return true }
        if let c = clipboardElement, c.changeCount == pb.changeCount { return true }
        return pb.hasImages || pb.hasStrings
    }

    @objc func handleLongPress(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began, tool == .select || tool == .image || tool == .sticker else { return }
        endTextEditing()
        let p = g.location(in: pagesContainer)
        // 長按標頭：選整欄（整列，已經選了好幾欄就不變），跳出列與欄的選單
        if let h = tableHeaderHit(at: p) {
            presentTableHeaderMenu(h, at: p)
            return
        }
        let hit = hitElement(at: p)
        if tool == .select, lassoSelectionHit(p) {
            presentLassoMenu()
        } else if tool == .select, hit.map({ $0 != selected }) ?? true, let ink = inkSelection(at: p) {
            // 長按筆跡：選起來並打開選單（和點一下一樣，選起來的物件優先）
            selectInk(ink)
            presentLassoMenu()
        } else if let hit {
            select(hit)
            presentMenu(elementMenu(hit, at: p), atDocPoint: p)
        } else {
            select(nil)
            clearLassoSelection()
            presentMenu(emptyAreaMenu(at: p), atDocPoint: p)
        }
    }

    /// avoiding：選到的範圍（文件座標），選單放在它的上面或下面
    func presentMenu(_ menu: UIMenu, atDocPoint p: CGPoint, avoiding docRect: CGRect? = nil) {
        pendingMenu = menu
        pendingMenuAvoid = docRect.map { pagesContainer.convert($0, to: canvas) }
        let pt = pagesContainer.convert(p, to: canvas)
        editMenu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: pt))
    }

    func docRectInView(_ r: CGRect) -> CGRect { pagesContainer.convert(r, to: view) }
}

extension NotebookViewController: UIEditMenuInteractionDelegate {
    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        pendingMenu
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, targetRectFor configuration: UIEditMenuConfiguration) -> CGRect {
        // 選單擺在這個範圍的上方（放不下就下方），不會蓋在中間
        if let r = pendingMenuAvoid { return r }
        return CGRect(origin: configuration.sourcePoint, size: .zero)
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, willDismissMenuFor configuration: UIEditMenuConfiguration,
                             animator: UIEditMenuInteractionAnimating) {
    }
}

// MARK: - Elements (tables, text boxes, images)

extension NotebookViewController: UITextViewDelegate, PHPickerViewControllerDelegate {
    func locate(_ ref: ElementRef) -> (Int, Int)? {
        guard let pi = pageIndex(of: ref.pageID),
              let ei = pages[pi].elements.firstIndex(where: { $0.id == ref.elementID }) else { return nil }
        return (pi, ei)
    }

    func docFrame(of e: PageElement, pageIndex pi: Int) -> CGRect {
        let o = contentOrigin(pi)
        return e.frame.offsetBy(dx: o.x, dy: o.y)
    }

    func hitElement(at p: CGPoint) -> ElementRef? {
        guard let pi = pageIndex(containing: p) ?? Optional(nearestPageIndex(to: p)), pages.indices.contains(pi) else { return nil }
        let tol = 6 / canvas.zoomScale
        // 已選取的優先（方便選取被蓋住的物件後操作）
        if let sel = selected, case let (spi, sei)? = locate(sel),
           docFrame(of: pages[spi].elements[sei], pageIndex: spi).insetBy(dx: -tol, dy: -tol).contains(p) {
            return sel
        }
        for e in pages[pi].elements.reversed() where docFrame(of: e, pageIndex: pi).insetBy(dx: -tol, dy: -tol).contains(p) {
            return ElementRef(pageID: pages[pi].id, elementID: e.id)
        }
        return nil
    }

    func select(_ ref: ElementRef?) {
        let changed = ref != selected
        // 選物件就不再選著筆跡（選取工具兩種只會選一種）
        if ref != nil { clearLassoSelection() }
        selected = ref
        if changed { tableCellSel = nil }
        updateSelectionChrome()
        if changed && tool == .select { rebuildSubBar() }
    }

    func updateSelectionChrome() {
        defer {
            updateTableHandlesChrome()
            updateTableCellChrome()
            updateLockChrome()
            updateCircuitChrome()
            updateLassoChrome()
        }
        guard let ref = selected, case let (pi, ei)? = locate(ref) else {
            overlay.showSelection(nil, locked: false, handle: nil)
            return
        }
        let e = pages[pi].elements[ei]
        let r = docFrame(of: e, pageIndex: pi)
        // 電路圖不能拉角落縮放（元件、導線照格點排），不顯示縮放把手
        let handle = e.isTable ? tableScaleHandlePoint(r) : CGPoint(x: r.maxX, y: r.maxY)
        let edges = e.locked ? [] : e.isTextBox ? Self.edgeHandlePoints(r) : e.isTable ? tableEdgeHandlePoints(r) : []
        overlay.showSelection(r, locked: e.locked, handle: e.locked || e.isCircuit ? nil : handle, edges: edges)
    }

    /// 表格的縮放把手：右下角外面斜下方。角落本身是最後一條直線、橫線的圓點（在下方、右邊）和填滿點，
    /// 放在角落上會互相搶，很難點到
    func tableScaleHandlePoint(_ r: CGRect) -> CGPoint {
        let off = 32 / canvas.zoomScale
        return CGPoint(x: r.maxX + off, y: r.maxY + off)
    }

    /// 表格的整體寬、高把手：右邊最上面（只改寬度）、下面最左邊（只改高度）。
    /// 第一條線是外框，那裡沒有格線圓點，不會和圓點疊在一起
    func tableEdgeHandlePoints(_ r: CGRect) -> [(BoxEdge, CGPoint)] {
        let off = 32 / canvas.zoomScale
        return [(.right, CGPoint(x: r.maxX + off, y: r.minY)), (.bottom, CGPoint(x: r.minX, y: r.maxY + off))]
    }

    /// 文字框的字級（工具列的放大縮小、右下角的等比例縮放）
    static let textSizeRange: ClosedRange<CGFloat> = 8...72

    /// 文字框四邊中間的把手（上、下、左、右）
    static func edgeHandlePoints(_ r: CGRect) -> [(BoxEdge, CGPoint)] {
        [(.top, CGPoint(x: r.midX, y: r.minY)), (.bottom, CGPoint(x: r.midX, y: r.maxY)),
         (.left, CGPoint(x: r.minX, y: r.midY)), (.right, CGPoint(x: r.maxX, y: r.midY))]
    }

    func dragTarget(at p: CGPoint) -> (ElementRef, DragKind)? {
        guard let ref = selected, case let (pi, ei)? = locate(ref) else { return nil }
        let e = pages[pi].elements[ei]
        let r = docFrame(of: e, pageIndex: pi)
        let tol = 16 / canvas.zoomScale
        if case let .table(t) = e.content, t.size.width > 0, t.size.height > 0 {
            // 縮放、整體寬高的把手和其他控制點分開放：按在附近（又比格線圓點近）就是它
            if !e.locked {
                let sizers = [(DragKind.resize, tableScaleHandlePoint(r))] + tableEdgeHandlePoints(r).map { (DragKind.edge($0.0), $0.1) }
                if let s = sizers.min(by: { p.distance(to: $0.1) < p.distance(to: $1.1) }), p.distance(to: s.1) < tol * 1.5,
                   p.distance(to: s.1) <= nearestTableGrip(to: p)?.distance ?? .greatestFiniteMagnitude {
                    return (ref, s.0)
                }
            }
            // 上方、左邊的標頭：拖兩個標頭的分界＝調整欄寬（列高），拖標頭本身＝選好幾欄（列）
            if let line = tableHeaderBoundary(at: p) { return (ref, line) }
            // 表格外側的格線圓點
            if let grip = tableGripTarget(at: p) { return (ref, grip) }
            if let h = tableHeaderHit(at: p) { return (ref, h.columns ? .colHeaders(h.index) : .rowHeaders(h.index)) }
            if !e.locked, let f = tableFillHandlePoint(), p.distance(to: f) < tol * 1.3 { return (ref, .fill) }
            if !e.locked {
                if let m = tableMoveHandlePoint(), p.distance(to: m) < tol * 1.4 { return (ref, .move) }
                // 外框邊緣也能拖動整個表格
                let outer = r.insetBy(dx: -tol, dy: -tol), innerArea = r.insetBy(dx: tol * 0.6, dy: tol * 0.6)
                if outer.contains(p) && !innerArea.contains(p) { return (ref, .move) }
                // 內部格線（容許範圍較小，避免和選取儲存格衝突）
                let lineTol = 7 / canvas.zoomScale
                let sx = r.width / t.size.width, sy = r.height / t.size.height
                // 只認看得到的那一段格線（被合併格蓋住的不算）
                let atRow = t.rowIndex(at: (p.y - r.minY) / sy) ?? 0
                let atCol = t.colIndex(at: (p.x - r.minX) / sx) ?? 0
                for c in 1..<max(t.cols, 1) where abs(p.x - (r.minX + t.colX(c) * sx)) < lineTol && p.y > r.minY && p.y < r.maxY
                    && t.isColLineVisible(c, atRow: atRow) {
                    return (ref, .colLine(c))
                }
                for row in 1..<max(t.rows, 1) where abs(p.y - (r.minY + t.rowY(row) * sy)) < lineTol && p.x > r.minX && p.x < r.maxX
                    && t.isRowLineVisible(row, atColumn: atCol) {
                    return (ref, .rowLine(row))
                }
            }
            // 在表格裡拖曳 → 選取多個儲存格
            if r.contains(p) { return (ref, .cells) }
            return nil
        }
        guard !e.locked else { return nil }
        if !e.isCircuit, p.distance(to: CGPoint(x: r.maxX, y: r.maxY)) < tol * 1.5 { return (ref, .resize) }
        if e.isTextBox, let edge = Self.edgeHandlePoints(r).first(where: { p.distance(to: $0.1) < tol * 1.5 })?.0 {
            return (ref, .edge(edge))
        }
        guard r.insetBy(dx: -tol, dy: -tol).contains(p) else { return nil }
        return (ref, .move)
    }

    func handleElementPan(_ g: UIPanGestureRecognizer, _ p: CGPoint) {
        switch g.state {
        case .began:
            guard case let (ref, kind)? = dragTarget(at: p), case let (pi, ei)? = locate(ref) else { return }
            dragState = DragState(ref: ref, kind: kind, start: p, original: pages[pi].elements[ei])
            if case .move = kind, pages[pi].elements[ei].isTable || pages[pi].elements[ei].isCircuit { beginInkCarry(ref) }
        case .changed:
            guard let d = dragState, case let (pi, ei)? = locate(d.ref) else { return }
            if case .cells = d.kind {
                updateCellSelection(from: d.start, to: p)
                return
            }
            if case .fill = d.kind {
                updateFillDrag(from: d.start, to: p)
                return
            }
            if case let .colHeaders(c) = d.kind {
                dragTableHeaders(columns: true, from: c, to: p)
                return
            }
            if case let .rowHeaders(r) = d.kind {
                dragTableHeaders(columns: false, from: r, to: p)
                return
            }
            let e = draggedElement(d, to: p)
            session.document.pages[pi].elements[ei] = e
            pageViews[pages[pi].id]?.liveUpdate(e)
            moveInkCarry(by: e.frame.origin - d.original.frame.origin)
            updateSelectionChrome()
        case .ended:
            if let d = dragState, case .cells = d.kind {
                updateCellSelection(from: d.start, to: p)
                dragState = nil
                return
            }
            if let d = dragState, case .fill = d.kind {
                dragState = nil
                finishFillDrag(from: d.start, to: p)
                return
            }
            if let d = dragState {
                switch d.kind {
                case let .colHeaders(c):
                    dragTableHeaders(columns: true, from: c, to: p)
                    dragState = nil
                    return
                case let .rowHeaders(r):
                    dragTableHeaders(columns: false, from: r, to: p)
                    dragState = nil
                    return
                default:
                    break
                }
            }
            finishDrag(at: p)
        default:
            if let d = dragState, case let (pi, ei)? = locate(d.ref) {
                session.document.pages[pi].elements[ei] = d.original
                pageViews[pages[pi].id]?.liveUpdate(d.original)
            }
            cancelInkCarry()
            dragState = nil
            updateSelectionChrome()
        }
    }

    private func draggedElement(_ d: DragState, to p: CGPoint) -> PageElement {
        let dx = p.x - d.start.x, dy = p.y - d.start.y
        var e = d.original
        let o = d.original.frame
        let minCell = TableData.minCell
        switch d.kind {
        case .cells, .fill, .colHeaders, .rowHeaders:
            break
        case .move:
            e.frame.origin = CGPoint(x: o.minX + dx, y: o.minY + dy)
            // 不超出頁面：推回中心所在的那一頁裡
            if case let (pi, _)? = locate(d.ref) {
                let c = contentOrigin(pi)
                e.frame = clampToPage(e.frame.offsetBy(dx: c.x, dy: c.y)).offsetBy(dx: -c.x, dy: -c.y)
            }
            // 電路圖整個移動時也對齊頁面格點，才能和其他電路圖接得上
            e.snapCircuitToGrid()
        case .resize:
            // 放大到頁面邊緣為止
            let room = pageRoom(for: d.ref, from: o.origin)
            switch e.content {
            case .image:
                let w = min(max(30, o.width + dx), room.width, room.height * o.width / max(o.height, 1))
                e.frame.size = CGSize(width: w, height: w * o.height / max(o.width, 1))
            case var .text(t):
                // 字和框一起等比例縮放（照拖的方向投影到對角線上，和縮放筆跡一樣）
                let diag = o.width * o.width + o.height * o.height
                var k = 1 + (dx * o.width + dy * o.height) / max(diag, 1)
                k = max(k, 40 / max(o.width, 1), 28 / max(o.height, 1), Self.textSizeRange.lowerBound / t.fontSize)
                k = min(k, room.width / max(o.width, 1), room.height / max(o.height, 1), Self.textSizeRange.upperBound / t.fontSize)
                e.frame.size = CGSize(width: o.width * k, height: o.height * k)
                t.fontSize = (t.fontSize * k * 2).rounded() / 2
                e.content = .text(t)
            case var .table(t):
                // 整個表格（格子和字）等比例縮放：照拖的方向投影到對角線上，和文字框一樣
                let diag = o.width * o.width + o.height * o.height
                var k = 1 + (dx * o.width + dy * o.height) / max(diag, 1)
                k = max(k, Self.textSizeRange.lowerBound / t.fontSize)
                k = min(k, room.width / max(o.width, 1), room.height / max(o.height, 1), Self.textSizeRange.upperBound / t.fontSize)
                t.scale(to: CGSize(width: o.width * k, height: o.height * k))
                t.fontSize = (t.fontSize * k * 2).rounded() / 2
                e.content = .table(t)
                e.frame.size = t.size
            case .circuit:
                break
            }
        case let .edge(side):
            // 只拉這一邊，對面那一邊不動；不超出頁面
            guard case let (pi, _)? = locate(d.ref) else { break }
            let ins = pages[pi].insets
            let room = pageRoom(for: d.ref, from: o.origin)
            if case var .table(t) = e.content {
                // 表格：所有欄一起變寬（所有列一起變高），字不變
                t.scale(to: CGSize(width: side == .right ? min(o.width + dx, room.width) : o.width,
                                   height: side == .bottom ? min(o.height + dy, room.height) : o.height))
                e.content = .table(t)
                e.frame.size = t.size
                break
            }
            switch side {
            case .top:
                let y = min(max(-ins.top, o.minY + dy), o.maxY - 28)
                e.frame = CGRect(x: o.minX, y: y, width: o.width, height: o.maxY - y)
            case .bottom:
                e.frame.size.height = min(max(28, o.height + dy), room.height)
            case .left:
                let x = min(max(-ins.left, o.minX + dx), o.maxX - 40)
                e.frame = CGRect(x: x, y: o.minY, width: o.maxX - x, height: o.height)
            case .right:
                e.frame.size.width = min(max(40, o.width + dx), room.width)
            }
        case let .colLine(c):
            if case var .table(t) = e.content {
                let k = c - 1
                if c < t.cols {
                    let total = t.colWidths[k] + t.colWidths[k + 1]
                    let left = min(max(t.colWidths[k] + dx, minCell), total - minCell)
                    t.colWidths[k] = left
                    t.colWidths[k + 1] = total - left
                } else {
                    t.colWidths[k] = max(minCell, t.colWidths[k] + dx)
                }
                e.content = .table(t)
                e.frame.size = t.size
            }
        case let .rowLine(r):
            if case var .table(t) = e.content {
                let k = r - 1
                if r < t.rows {
                    let total = t.rowHeights[k] + t.rowHeights[k + 1]
                    let top = min(max(t.rowHeights[k] + dy, minCell), total - minCell)
                    t.rowHeights[k] = top
                    t.rowHeights[k + 1] = total - top
                } else {
                    t.rowHeights[k] = max(minCell, t.rowHeights[k] + dy)
                }
                e.content = .table(t)
                e.frame.size = t.size
            }
        }
        return e
    }

    /// 物件左上角在 origin（頁面內容座標）時，往右下最多能放多大才不超出頁面
    private func pageRoom(for ref: ElementRef, from origin: CGPoint) -> CGSize {
        guard case let (pi, _)? = locate(ref) else { return CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude) }
        let ins = pages[pi].insets
        let f = pageFrames[pi]
        return CGSize(width: max(30, f.width - ins.left - origin.x), height: max(28, f.height - ins.top - origin.y))
    }

    private func finishDrag(at p: CGPoint) {
        guard let d = dragState, case let (pi, ei)? = locate(d.ref) else { dragState = nil; return }
        dragState = nil
        var e = draggedElement(d, to: p)
        session.document.pages[pi].elements[ei] = d.original   // 還原後再用 updatePage 正式提交（才能復原）

        let fromFrame = docFrame(of: d.original, pageIndex: pi)
        let toFrame = docFrame(of: e, pageIndex: pi)
        var target = pi
        if case .move = d.kind, let j = pageIndex(containing: toFrame.center), j != pi { target = j }

        // 表格、電路圖移動時，上面的手寫字（兩種筆）一起移動；物件和字算同一步，復原一次就全部回去
        var carrying = false
        if case .move = d.kind, e.isTable || e.isCircuit { carrying = true }
        if carrying {
            let delta = toFrame.origin - fromFrame.origin
            if delta == .zero && target == pi {
                cancelInkCarry()
            } else {
                let carry = inkCarry
                inkCarry = nil
                let pageIDs = [pages[pi].id, pages[target].id] + (carry?.ink.map(\.pageID) ?? [])
                recordEdit(drawing: carry.flatMap { $0.strokeIndices.isEmpty ? nil : $0.original }, pageIDs: Array(Set(pageIDs)))
                if let carry { finishInkCarry(carry, by: delta, toPage: target) }
            }
        }

        if target == pi {
            updatePage(pi, undoable: !carrying) { $0.elements[ei] = e }
        } else {
            let no = contentOrigin(target)
            e.frame.origin = CGPoint(x: toFrame.minX - no.x, y: toFrame.minY - no.y)
            e.snapCircuitToGrid()
            let moved = e
            updatePage(pi, undoable: !carrying) { $0.elements.removeAll { $0.id == moved.id } }
            updatePage(target, undoable: !carrying) { $0.elements.append(moved) }
            selected = ElementRef(pageID: pages[target].id, elementID: e.id)
        }
        updateSelectionChrome()
    }

    // MARK: Menus

    func elementMenu(_ ref: ElementRef, at p: CGPoint) -> UIMenu {
        guard case let (pi, ei)? = locate(ref) else { return UIMenu() }
        let e = pages[pi].elements[ei]
        var items: [UIMenuElement] = []
        // 圖片、電路圖左上角有鎖頭，選單就不重複放「固定位置」
        if !(e.isImage || e.isCircuit) {
            items.append(UIAction(title: e.locked ? L("解除固定") : L("固定位置"),
                                  image: UIImage(systemName: e.locked ? "lock.open" : "lock")) { [weak self] _ in
                self?.modifyElement(ref) { $0.locked.toggle() }
            })
        }
        switch e.content {
        case let .table(t):
            // 長按的格子不在選取範圍裡：改選這一格
            let cell = t.cell(at: p - contentOrigin(pi) - e.frame.origin)
            if let cell {
                if let sel = tableCellSel, cell.row >= sel.r0, cell.row <= sel.r1, cell.col >= sel.c0, cell.col <= sel.c1 {
                } else {
                    tableCellSel = t.expanded(CellRange(cell, cell))
                    updateTableCellChrome()
                }
            }
            // 表格的長按選單只放文字、拷貝、剪下、貼上（其他功能在工具列；固定位置是左上角的鎖頭）
            return UIMenu(children: tableCellMenuItems(ref, cell: cell))
        case .text:
            items.append(UIAction(title: L("編輯文字"), image: UIImage(systemName: "keyboard")) { [weak self] _ in
                self?.beginTextEditing(ref, cell: nil)
            })
            items.append(UIMenu(title: L("樣式"), image: UIImage(systemName: "textformat.size"), children: [
                UIAction(title: L("字體…"), image: UIImage(systemName: "textformat")) { [weak self] _ in self?.presentFontPicker(ref) },
                UIAction(title: L("字放大")) { [weak self] _ in self?.modifyTextBox(ref) { $0.fontSize = min($0.fontSize + 2, Self.textSizeRange.upperBound) } },
                UIAction(title: L("字縮小")) { [weak self] _ in self?.modifyTextBox(ref) { $0.fontSize = max($0.fontSize - 2, Self.textSizeRange.lowerBound) } },
                UIAction(title: L("無底色")) { [weak self] _ in self?.modifyTextBox(ref) { $0.backgroundHex = nil } },
                UIAction(title: L("黃色便利貼")) { [weak self] _ in self?.modifyTextBox(ref) { $0.backgroundHex = "#FFF59DFF" } },
                UIAction(title: L("藍色便利貼")) { [weak self] _ in self?.modifyTextBox(ref) { $0.backgroundHex = "#BBDEFBFF" } },
                UIAction(title: L("紅字")) { [weak self] _ in self?.modifyTextBox(ref) { $0.colorHex = "#D32F2FFF" } },
                UIAction(title: L("黑字")) { [weak self] _ in self?.modifyTextBox(ref) { $0.colorHex = "#1A1A1AFF" } },
            ]))
        case let .image(d):
            items.append(UIAction(title: L("釘選在畫面上"), image: UIImage(systemName: "pin")) { [weak self] _ in
                guard let self, let img = self.session.image(named: d.file) else { return }
                self.pinOverlay.addPin(image: img, near: self.docRectInView(self.docFrame(of: e, pageIndex: pi)))
            })
            // 變成貼紙：先選分類，再選裁切範圍、要不要去背
            let file = d.file
            items.append(UIAction(title: L("變成貼紙"), image: UIImage(systemName: "seal")) { [weak self] _ in
                self?.makeSticker(fromImageFile: file)
            })
        case .circuit:
            items.append(UIAction(title: L("編輯電路"), image: UIImage(systemName: "bolt")) { [weak self] _ in
                self?.editCircuit(ref)
            })
            items.append(contentsOf: circuitExportMenu(ref) { nil })
        }
        items.append(UIMenu(options: .displayInline, children: [
            UIAction(title: L("拷貝"), image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in self?.copyElement(ref) },
            UIAction(title: L("剪下"), image: UIImage(systemName: "scissors")) { [weak self] _ in self?.cutElement(ref) },
            UIAction(title: L("複製一份"), image: UIImage(systemName: "plus.square.on.square")) { [weak self] _ in self?.duplicateElement(ref) },
            UIAction(title: L("刪除"), image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in self?.deleteElement(ref) },
        ]))
        return UIMenu(children: items)
    }

    func emptyAreaMenu(at p: CGPoint) -> UIMenu {
        UIMenu(children: [
            UIAction(title: L("貼上"), image: UIImage(systemName: "doc.on.clipboard")) { [weak self] _ in self?.pasteFromClipboard(at: p) },
            UIAction(title: L("插入表格…"), image: UIImage(systemName: "tablecells")) { [weak self] _ in
                self?.presentInsertTablePanel(anchor: .doc(CGRect(x: p.x, y: p.y, width: 1, height: 1)), at: p)
            },
            UIAction(title: L("插入文字框"), image: UIImage(systemName: "character.textbox")) { [weak self] _ in self?.insertTextBox(at: p) },
        ])
    }

    func modifyElement(_ ref: ElementRef, _ change: (inout PageElement) -> Void) {
        guard case let (pi, ei)? = locate(ref) else { return }
        updatePage(pi) { change(&$0.elements[ei]) }
    }

    func modifyTable(_ ref: ElementRef, _ change: @escaping (inout TableData) -> Void) {
        modifyElement(ref) { e in
            guard case var .table(t) = e.content else { return }
            change(&t)
            t.normalizeCells()
            e.content = .table(t)
            e.frame.size = t.size
        }
    }

    /// 換字體；新的文字框沿用
    func setTextBoxFont(_ ref: ElementRef, name: String?) {
        TextFonts.lastUsed = name
        modifyTextBox(ref) { $0.fontName = name }
    }

    func modifyTextBox(_ ref: ElementRef, _ change: @escaping (inout TextBoxData) -> Void) {
        modifyElement(ref) { e in
            guard case var .text(t) = e.content else { return }
            change(&t)
            e.content = .text(t)
            e.frame.size.height = max(e.frame.height, ElementRenderer.textHeight(t, width: e.frame.width))
        }
    }

    func copyElement(_ ref: ElementRef) {
        guard case let (pi, ei)? = locate(ref) else { return }
        let e = pages[pi].elements[ei]
        let pb = UIPasteboard.general
        switch e.content {
        case let .image(d):
            if let img = session.image(named: d.file) { pb.image = img }
        case let .text(t):
            pb.string = t.text
        case let .table(t):
            pb.string = t.cells.map { $0.joined(separator: "\t") }.joined(separator: "\n")
        case .circuit:
            if let img = renderRegion(UIBezierPath(rect: docFrame(of: e, pageIndex: pi))) { pb.image = img }
        }
        clipboardElement = (e, pb.changeCount)
    }

    /// 剪下：拷貝到剪貼簿再刪掉（長按空白處可以貼上）
    func cutElement(_ ref: ElementRef) {
        copyElement(ref)
        deleteElement(ref)
    }

    func duplicateElement(_ ref: ElementRef) {
        guard case let (pi, ei)? = locate(ref) else { return }
        var e = pages[pi].elements[ei]
        e.id = UUID()
        e.locked = false
        e.refreshCircuitIDs()
        e.frame = e.frame.offsetBy(dx: 24, dy: 24)
        e.snapCircuitToGrid()
        let copy = e
        updatePage(pi) { $0.elements.append(copy) }
        select(ElementRef(pageID: pages[pi].id, elementID: copy.id))
    }

    func deleteElement(_ ref: ElementRef) {
        guard case let (pi, _)? = locate(ref) else { return }
        updatePage(pi) { $0.elements.removeAll { $0.id == ref.elementID } }
        if selected == ref { select(nil) }
    }

    // MARK: Insert

    /// 在文件座標 p（或目前畫面中央）插入物件
    func insertElement(_ content: ElementContent, size: CGSize, at p: CGPoint?) -> ElementRef? {
        guard !pages.isEmpty else { return nil }
        let point: CGPoint
        let pi: Int
        if let p {
            point = p
            pi = pageIndex(containing: p) ?? nearestPageIndex(to: p)
        } else {
            let r = visibleDocRect()
            point = CGPoint(x: r.midX, y: r.midY)
            pi = currentPageIndex
        }
        let page = pages[pi]
        let o = contentOrigin(pi)
        let full = CGRect(x: -page.insets.left, y: -page.insets.top,
                          width: pageFrames[pi].width, height: pageFrames[pi].height)
        var c = CGPoint(x: point.x - o.x, y: point.y - o.y)
        c.x = min(max(c.x, full.minX + size.width / 2), max(full.minX + size.width / 2, full.maxX - size.width / 2))
        c.y = min(max(c.y, full.minY + size.height / 2), max(full.minY + size.height / 2, full.maxY - size.height / 2))
        let e = PageElement(frame: CGRect(x: c.x - size.width / 2, y: c.y - size.height / 2, width: size.width, height: size.height),
                            content: content)
        updatePage(pi) { $0.elements.append(e) }
        let ref = ElementRef(pageID: page.id, elementID: e.id)
        // 圖片、貼紙工具：留在工具裡，可以接著加下一張；剛加的先選起來，可以馬上拖曳、調整大小
        if tool == .image || tool == .sticker {
            select(ref)
            return ref
        }
        if tool != .select { setTool(.select) }
        select(ref)
        return ref
    }

    func insertTextBox(at p: CGPoint?, text: String = "") {
        var t = TextBoxData(text: text)
        t.fontName = TextFonts.lastUsed
        let width: CGFloat = 260
        t.text = text
        let h = max(44, ElementRenderer.textHeight(t, width: width))
        if let ref = insertElement(.text(t), size: CGSize(width: width, height: h), at: p), text.isEmpty {
            beginTextEditing(ref, cell: nil)
        }
    }

    func insertImage(_ image: UIImage, jpeg: Bool, at p: CGPoint?) {
        let img = image.downscaled(maxPixel: 2400)
        guard let file = session.saveImage(img, jpeg: jpeg) else { return }
        let base = session.baseSize(of: pages[currentPageIndex])
        var size = img.size
        let s = min(1, base.width * 0.7 / max(size.width, 1), base.height * 0.6 / max(size.height, 1))
        size = CGSize(width: (size.width * s).rounded(), height: (size.height * s).rounded())
        _ = insertElement(.image(ImageData(file: file)), size: size, at: p)
    }

    /// 從下方照片列點的照片：放在畫面中央（同一頁連續加的話往右下錯開，不會疊在一起）
    func insertPhotoFromStrip(_ image: UIImage) {
        guard !pages.isEmpty else { return }
        let r = visibleDocRect()
        let pi = currentPageIndex
        let o = contentOrigin(pi)
        var c = CGPoint(x: r.midX, y: r.midY)
        let centers = pages[pi].elements.filter { if case .image = $0.content { return true }; return false }
            .map { CGPoint(x: $0.frame.midX + o.x, y: $0.frame.midY + o.y) }
        var k = 0
        while k < 12, centers.contains(where: { $0.distance(to: c) < 4 }) {
            c = CGPoint(x: c.x + 24, y: c.y + 24)
            k += 1
        }
        insertImage(image, jpeg: true, at: c)
        showToast(L("已加到第 \(pageIndex(containing: c).map { $0 + 1 } ?? pi + 1) 頁"))
    }

    func pasteFromClipboard(at p: CGPoint?) {
        let pb = UIPasteboard.general
        if let clip = lassoClipboard, clip.changeCount == pb.changeCount {
            let r = visibleDocRect()
            pasteLasso(clip, center: p ?? CGPoint(x: r.midX, y: r.midY))
            return
        }
        if let clip = clipboardElement, clip.changeCount == pb.changeCount {
            var e = clip.element
            e.id = UUID()
            e.locked = false
            e.refreshCircuitIDs()
            _ = insertElement(e.content, size: e.frame.size, at: p)
            return
        }
        if let img = pb.image {
            insertImage(img, jpeg: false, at: p)
        } else if let s = pb.string, !s.isEmpty {
            insertTextBox(at: p, text: s)
        } else {
            showMessage(L("剪貼簿是空的"))
        }
    }

    func presentPhotoPicker() {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 5
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        for r in results where r.itemProvider.canLoadObject(ofClass: UIImage.self) {
            r.itemProvider.loadObject(ofClass: UIImage.self) { [weak self] obj, _ in
                guard let img = obj as? UIImage else { return }
                DispatchQueue.main.async { self?.insertImage(img, jpeg: true, at: nil) }
            }
        }
    }

    // MARK: Text editing

    func beginTextEditing(_ ref: ElementRef, cell: (row: Int, col: Int)?) {
        endTextEditing()
        guard case let (pi, ei)? = locate(ref) else { return }
        let e = pages[pi].elements[ei]
        var rect = docFrame(of: e, pageIndex: pi)
        var text = ""
        var fontSize: CGFloat = 16
        var fontName: String?
        var color = UIColor(hex: TableData.defaultTextColor)
        switch e.content {
        case let .table(t):
            guard let c = cell, c.row < t.rows, c.col < t.cols else { return }
            let cr = t.cellRect(row: c.row, col: c.col)
            rect = CGRect(x: rect.minX + cr.minX, y: rect.minY + cr.minY, width: cr.width, height: max(cr.height, 60))
            text = t.text(row: c.row, col: c.col)
            fontSize = t.fontSize
            color = UIColor(hex: t.textColor(c.row, c.col) ?? TableData.defaultTextColor)
        case let .text(t):
            text = t.text
            fontSize = t.fontSize
            fontName = t.fontName
            color = UIColor(hex: t.colorHex)
            rect.size.height = max(rect.height, 80)
        case .image, .circuit:
            return
        }
        let z = canvas.zoomScale
        let tv = EditorTextView(frame: pagesContainer.convert(rect, to: canvas))
        tv.font = TextFonts.font(fontName, size: fontSize * z)
        tv.textColor = color
        tv.text = text
        tv.backgroundColor = UIColor.white.withAlphaComponent(0.97)
        tv.layer.borderColor = UIColor.systemBlue.cgColor
        tv.layer.borderWidth = 1.5
        tv.layer.cornerRadius = 4
        tv.textContainerInset = UIEdgeInsets(top: 4 * z, left: 2 * z, bottom: 4 * z, right: 2 * z)
        tv.delegate = self
        canvas.addSubview(tv)
        editingTextView = tv
        editingTarget = (ref, cell)
        tv.becomeFirstResponder()
    }

    func endTextEditing() {
        guard let tv = editingTextView, let target = editingTarget else { return }
        editingTextView = nil
        editingTarget = nil
        let text = tv.text ?? ""
        tv.resignFirstResponder()
        tv.removeFromSuperview()
        guard case let (pi, ei)? = locate(target.ref) else { return }
        if case .text = pages[pi].elements[ei].content, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            deleteElement(target.ref)
            return
        }
        updatePage(pi) { page in
            var e = page.elements[ei]
            switch e.content {
            case var .table(t):
                if let c = target.cell, c.row < t.rows, c.col < t.cols { t.setText(text, row: c.row, col: c.col) }
                e.content = .table(t)
            case var .text(t):
                t.text = text
                e.content = .text(t)
                e.frame.size.height = max(44, ElementRenderer.textHeight(t, width: e.frame.width))
            case .image, .circuit:
                break
            }
            page.elements[ei] = e
        }
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        if textView === editingTextView { endTextEditing() }
    }
}

// MARK: - Capture (截圖)

extension NotebookViewController {
    func handleCapturePan(_ g: UIPanGestureRecognizer, _ p: CGPoint) {
        switch g.state {
        case .began:
            // 從截好的範圍的錨點（或框裡）開始拖：調整大小（移動），不是重新截
            let down = panTouchDownPoint(g)
            if let region = captureRegion, let h = captureHandle(at: down, in: region.bounds) {
                captureDrag = (h, down, region.copy() as! UIBezierPath)
                editMenu.dismissMenu()
                updateCaptureDrag(to: p)
                return
            }
            captureRegion = nil
            capturePoints = [p]
        case .changed:
            if captureDrag != nil { updateCaptureDrag(to: p); return }
            capturePoints.append(p)
            overlay.showCapture(currentCapturePath())
        case .ended:
            if captureDrag != nil {
                updateCaptureDrag(to: p)
                captureDrag = nil
                finishCapture(captureRegion)
                return
            }
            capturePoints.append(p)
            finishCapture(currentCapturePath())
        default:
            clearCapture()
        }
    }

    /// 截圖範圍的錨點（文件座標）：四個角、四邊的中點
    static func captureHandlePoints(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY),
         CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.midY), CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.minX, y: r.midY)]
    }

    /// p 碰到哪個錨點（0…7）；在框裡但沒碰到錨點是 -1（移動）；都不是 nil
    func captureHandle(at p: CGPoint, in r: CGRect) -> Int? {
        let reach = 26 / max(canvas.zoomScale, 0.01)
        let pts = Self.captureHandlePoints(r)
        if let i = pts.indices.min(by: { pts[$0].distance(to: p) < pts[$1].distance(to: p) }), pts[i].distance(to: p) <= reach { return i }
        return r.contains(p) ? -1 : nil
    }

    /// 拉錨點：只動那個角（邊）；-1 整個移動。手繪的範圍跟著縮放
    static func resizedCaptureRect(_ r: CGRect, handle: Int, dx: CGFloat, dy: CGFloat, minSide: CGFloat = 16) -> CGRect {
        if handle < 0 { return r.offsetBy(dx: dx, dy: dy) }
        var minX = r.minX, minY = r.minY, maxX = r.maxX, maxY = r.maxY
        if [0, 3, 7].contains(handle) { minX = min(minX + dx, maxX - minSide) }
        if [1, 2, 5].contains(handle) { maxX = max(maxX + dx, minX + minSide) }
        if [0, 1, 4].contains(handle) { minY = min(minY + dy, maxY - minSide) }
        if [2, 3, 6].contains(handle) { maxY = max(maxY + dy, minY + minSide) }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func updateCaptureDrag(to p: CGPoint) {
        guard let d = captureDrag else { return }
        let old = d.path.bounds
        let new = Self.resizedCaptureRect(old, handle: d.handle, dx: p.x - d.start.x, dy: p.y - d.start.y)
        let path = d.path.copy() as! UIBezierPath
        path.apply(CGAffineTransform(translationX: new.minX, y: new.minY)
            .scaledBy(x: new.width / max(old.width, 0.01), y: new.height / max(old.height, 0.01))
            .translatedBy(x: -old.minX, y: -old.minY))
        captureRegion = path
        overlay.showCapture(path, handles: Self.captureHandlePoints(path.bounds))
    }

    func currentCapturePath() -> UIBezierPath? {
        guard let first = capturePoints.first, let last = capturePoints.last else { return nil }
        if settings.captureFreeform {
            let path = UIBezierPath()
            path.move(to: first)
            for pt in capturePoints.dropFirst() { path.addLine(to: pt) }
            path.close()
            return path
        }
        return UIBezierPath(rect: CGRect(x: min(first.x, last.x), y: min(first.y, last.y),
                                         width: abs(last.x - first.x), height: abs(last.y - first.y)))
    }

    func clearCapture() {
        capturePoints = []
        captureRegion = nil
        captureDrag = nil
        overlay.showCapture(nil)
    }

    /// 截好（或調整完）：畫出範圍和錨點，跳出選單
    func finishCapture(_ path: UIBezierPath?) {
        guard let path, path.bounds.width > 8, path.bounds.height > 8, let img = renderRegion(path) else {
            clearCapture()
            return
        }
        capturePoints = []
        captureRegion = path
        overlay.showCapture(path, handles: Self.captureHandlePoints(path.bounds))
        let rect = path.bounds
        presentMenu(captureMenu(img, viewRect: docRectInView(rect)), atDocPoint: CGPoint(x: rect.midX, y: rect.minY), avoiding: rect)
    }

    /// 分享、翻譯的小視窗指的位置：截圖範圍上緣中間（放不下就下緣）的一點，限制在畫面裡。
    /// 指著整個範圍的話，範圍很大時小視窗沒有地方放，只畫出一半
    func captureAnchor(_ viewRect: CGRect) -> CGRect {
        let safe = view.bounds.inset(by: view.safeAreaInsets).insetBy(dx: 20, dy: 20)
        guard !safe.isEmpty else { return CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1) }
        let top = viewRect.minY > safe.minY + 60 ? viewRect.minY : min(viewRect.maxY, safe.maxY)
        let x = min(max(viewRect.midX, safe.minX), safe.maxX)
        let y = min(max(top, safe.minY), safe.maxY)
        return CGRect(x: x, y: y, width: 1, height: 1)
    }

    /// 等選單收起來再跳出分享（同時進行動畫會畫壞）
    func presentShareSheet(_ items: [Any], anchor: CGRect) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.presentedViewController == nil else { return }
            let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
            if let pop = vc.popoverPresentationController {
                pop.sourceView = self.view
                pop.sourceRect = anchor
                pop.permittedArrowDirections = .any
            }
            self.present(vc, animated: true)
        }
    }

    /// 截圖的選單。選單列放不下時後面的會收到第二頁：分享放最前面，不用再翻
    func captureMenu(_ img: UIImage, viewRect: CGRect) -> UIMenu {
        UIMenu(children: [
            UIAction(title: L("分享…"), image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                guard let self else { return }
                self.presentShareSheet([img], anchor: self.captureAnchor(viewRect))
                self.clearCapture()
            },
            UIAction(title: L("釘選在畫面上"), image: UIImage(systemName: "pin")) { [weak self] _ in
                self?.pinOverlay.addPin(image: img, near: viewRect)
                self?.clearCapture()
            },
            UIAction(title: L("拷貝"), image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                UIPasteboard.general.image = img
                self?.clearCapture()
            },
            UIAction(title: L("翻譯文字"), image: UIImage(systemName: "translate")) { [weak self] _ in
                guard let self else { return }
                let anchor = self.captureAnchor(viewRect)
                self.clearCapture()
                TextServices.recognizeText(in: img) { [weak self] text in
                    guard let self else { return }
                    if text.isEmpty { self.showMessage(L("沒有辨識到文字")); return }
                    TextServices.translate(text, from: self, anchor: anchor)
                }
            },
            UIAction(title: L("拷貝文字"), image: UIImage(systemName: "text.viewfinder")) { [weak self] _ in
                self?.clearCapture()
                TextServices.recognizeText(in: img) { text in
                    if text.isEmpty { self?.showMessage(L("沒有辨識到文字")); return }
                    UIPasteboard.general.string = text
                }
            },
            UIAction(title: L("存到照片"), image: UIImage(systemName: "photo.badge.arrow.down")) { [weak self] _ in
                UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil)
                self?.clearCapture()
            },
        ])
    }

    /// 把文件座標中的區域（含 PDF、物件、筆跡）畫成圖片
    func renderRegion(_ path: UIBezierPath) -> UIImage? {
        let rect = path.bounds.integral
        guard rect.width > 4, rect.height > 4 else { return nil }
        let scale = min(3, 4096 / max(rect.width, rect.height))
        let ink = PageRenderer.inkImage(canvas.drawing, rect: rect, scale: scale)
        // 矩形截圖整張不透明；邊緣若是半透明的黑色，圖片縮放後會出現一圈細細的黑邊
        let isRect = path.cgPath.isRect(nil)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = scale
        fmt.opaque = isRect
        return UIGraphicsImageRenderer(size: rect.size, format: fmt).image { rc in
            let ctx = rc.cgContext
            ctx.translateBy(x: -rect.minX, y: -rect.minY)
            UIColor.white.setFill()
            if isRect {
                ctx.fill(rect)
            } else {
                // 自由形狀：先鋪白色，邊緣的半透明像素就是白色而不是黑色
                path.fill()
                path.addClip()
            }
            for (i, f) in pageFrames.enumerated() where f.intersects(rect) {
                ctx.saveGState()
                ctx.translateBy(x: f.minX, y: f.minY)
                PageRenderer.drawPageWithoutInk(pages[i], session: session, in: ctx)
                ctx.restoreGState()
            }
            ink.draw(in: rect)
            // 自製筆刷在 PencilKit 筆跡（螢光筆）上面，和畫面上一樣
            for (i, f) in pageFrames.enumerated() where f.intersects(rect) {
                ctx.saveGState()
                ctx.translateBy(x: f.minX, y: f.minY)
                PageRenderer.drawCustomInk(pages[i], in: ctx)
                ctx.restoreGState()
            }
        }
    }
}

// MARK: - PDF text selection (翻譯、查詢、螢光)

extension NotebookViewController {
    func pdfPoint(_ docPoint: CGPoint, pageIndex i: Int, pdfPage: PDFPage) -> CGPoint {
        let o = contentOrigin(i)
        let local = CGPoint(x: docPoint.x - o.x, y: docPoint.y - o.y)
        return local.applying(NotebookSession.displayTransform(for: pdfPage).inverted())
    }

    func docRects(for sel: PDFSelection, pageIndex i: Int, pdfPage: PDFPage) -> [CGRect] {
        let t = NotebookSession.displayTransform(for: pdfPage)
        let o = contentOrigin(i)
        return sel.selectionsByLine().compactMap { line in
            let b = line.bounds(for: pdfPage)
            guard !b.isEmpty else { return nil }
            return b.applying(t).offsetBy(dx: o.x, dy: o.y)
        }
    }

    func handleTextPan(_ g: UIPanGestureRecognizer, _ p: CGPoint) {
        switch g.state {
        case .began:
            clearTextSelection()
            textPanStart = p
        case .changed, .ended:
            guard let s = textPanStart, let i = pageIndex(containing: s) else {
                if g.state == .ended { textPanStart = nil }
                return
            }
            // 沒有文字層（掃描檔）→ 用文字辨識
            guard let pdf = session.pdfPage(for: pages[i]), pageHasPDFText(i) else {
                let r = CGRect(x: min(s.x, p.x), y: min(s.y, p.y), width: abs(p.x - s.x), height: abs(p.y - s.y))
                if g.state == .ended {
                    textPanStart = nil
                    selectRecognizedText(pageIndex: i, docRect: r)
                } else {
                    overlay.showTextRects([r])
                }
                return
            }
            let a = pdfPoint(s, pageIndex: i, pdfPage: pdf)
            let b = pdfPoint(p, pageIndex: i, pdfPage: pdf)
            if let ts = dragSelection(pdf, pageIndex: i, from: a, to: b) {
                showTextSelection(ts)
            }
            if g.state == .ended {
                textPanStart = nil
                if let ts = textSelection {
                    presentTextMenu(ts)
                } else {
                    // PDF 選字失敗 → 改用文字辨識
                    let r = CGRect(x: min(s.x, p.x), y: min(s.y, p.y), width: abs(p.x - s.x), height: abs(p.y - s.y))
                    selectRecognizedText(pageIndex: i, docRect: r)
                }
            }
        default:
            textPanStart = nil
        }
    }

    func tapText(at p: CGPoint) {
        // 點到螢光標示：一樣選取底下的字，選單裡多一個「移除螢光標示」
        let underHighlight = highlight(at: p)
        guard let i = pageIndex(containing: p) else {
            clearTextSelection()
            return
        }
        guard let pdf = session.pdfPage(for: pages[i]), pageHasPDFText(i) else {
            selectRecognizedText(pageIndex: i, docRect: CGRect(x: p.x - 2, y: p.y - 2, width: 4, height: 4))
            return
        }
        guard let sel = robustWordSelection(pdf, pageID: pages[i].id, at: pdfPoint(p, pageIndex: i, pdfPage: pdf)),
              let ts = pdfTextSelection(sel, pageIndex: i, pdfPage: pdf) else {
            // PDF 選字失敗 → 改用文字辨識
            selectRecognizedText(pageIndex: i, docRect: CGRect(x: p.x - 2, y: p.y - 2, width: 4, height: 4))
            return
        }
        showTextSelection(ts)
        presentTextMenu(ts, removableHighlight: underHighlight)
    }

    /// PDF 文字層選到的字 → 選取狀態（含字元範圍，拖控制點用）
    func pdfTextSelection(_ sel: PDFSelection, pageIndex i: Int, pdfPage: PDFPage) -> TextSelectionState? {
        guard let text = sel.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var lo = Int.max, hi = -1
        for k in 0..<sel.numberOfTextRanges(on: pdfPage) {
            let r = sel.range(at: k, on: pdfPage)
            guard r.location != NSNotFound, r.length > 0 else { continue }
            lo = min(lo, r.location)
            hi = max(hi, r.location + r.length)
        }
        return TextSelectionState(pageIndex: i, text: text, docRects: docRects(for: sel, pageIndex: i, pdfPage: pdfPage),
                                  charRange: hi > lo ? NSRange(location: lo, length: hi - lo) : nil)
    }

    func showTextSelection(_ ts: TextSelectionState) {
        textSelection = ts
        overlay.showTextRects(ts.docRects, handles: textHandles(ts).map { (bar: $0.bar, knob: $0.knob, radius: $0.radius) },
                              lineWidth: 2 / canvas.zoomScale)
    }

    // MARK: 控制點

    /// 兩端的控制點（文件座標）：開頭在第一行左邊、圓點在上；結尾在最後一行右邊、圓點在下。只有 PDF 文字層選到的才有
    func textHandles(_ ts: TextSelectionState) -> [(handle: TextHandle, bar: (CGPoint, CGPoint), knob: CGPoint, radius: CGFloat)] {
        guard ts.charRange != nil, let first = ts.docRects.first, let last = ts.docRects.last else { return [] }
        let r = 6 / canvas.zoomScale
        return [
            (.start, (CGPoint(x: first.minX, y: first.minY), CGPoint(x: first.minX, y: first.maxY)), CGPoint(x: first.minX, y: first.minY - r), r),
            (.end, (CGPoint(x: last.maxX, y: last.minY), CGPoint(x: last.maxX, y: last.maxY)), CGPoint(x: last.maxX, y: last.maxY + r), r),
        ]
    }

    /// p 按在哪一端的控制點上（圓點或直線附近，手指也按得到）
    func textHandle(at p: CGPoint) -> TextHandle? {
        guard tool == .textSelect, let ts = textSelection else { return nil }
        let tol = 22 / canvas.zoomScale
        var best: (TextHandle, CGFloat)?
        for h in textHandles(ts) {
            let top = min(h.bar.0.y, h.knob.y), bottom = max(h.bar.1.y, h.knob.y)
            let dy = p.y < top ? top - p.y : (p.y > bottom ? p.y - bottom : 0)
            let d = hypot(p.x - h.bar.0.x, dy)
            if d <= tol, d < (best?.1 ?? .greatestFiniteMagnitude) { best = (h.handle, d) }
        }
        return best?.0
    }

    /// p 在選到的字上（含一點邊界）
    func textSelectionHit(_ p: CGPoint, _ ts: TextSelectionState) -> Bool {
        let m = 8 / canvas.zoomScale
        return ts.docRects.contains { $0.insetBy(dx: -m, dy: -m).contains(p) }
    }

    @objc func handleTextHandlePan(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: pagesContainer)
        switch g.state {
        case .began:
            let down = panTouchDownPoint(g)
            guard let ts = textSelection, let r = ts.charRange, let h = textHandle(at: down),
                  let end = textHandles(ts).first(where: { $0.handle == h }) else { return }
            editMenu.dismissMenu()
            // 另一端不動：拖開頭就固定結尾後面的縫，拖結尾就固定開頭前面的縫
            textHandleFixed = h == .start ? r.location + r.length : r.location
            let mid = CGPoint(x: end.bar.0.x, y: (end.bar.0.y + end.bar.1.y) / 2)
            textHandleGrab = CGPoint(x: mid.x - down.x, y: mid.y - down.y)
            moveTextHandle(to: p)
        case .changed:
            moveTextHandle(to: p)
        case .ended:
            moveTextHandle(to: p)
            textHandleFixed = nil
            if let ts = textSelection { presentTextMenu(ts) }
        default:
            textHandleFixed = nil
        }
    }

    /// 拖著的那一端移到 p（另一端不動），重新選字
    func moveTextHandle(to p: CGPoint) {
        guard let fixed = textHandleFixed, let ts = textSelection, pages.indices.contains(ts.pageIndex),
              let pdf = session.pdfPage(for: pages[ts.pageIndex]) else { return }
        let i = ts.pageIndex
        let q = CGPoint(x: p.x + textHandleGrab.x, y: p.y + textHandleGrab.y)
        guard let moving = textCaret(pdf, pageID: pages[i].id, pdfPoint(q, pageIndex: i, pdfPage: pdf)),
              let new = caretSelection(pdf, pageIndex: i, fixed, moving) else { return }
        showTextSelection(new)
    }

    /// 兩個字縫之間的字；縫重疊時至少留一個字
    func caretSelection(_ pdf: PDFPage, pageIndex i: Int, _ a: Int, _ b: Int) -> TextSelectionState? {
        let lo = min(a, b), hi = max(a, b)
        let range = hi > lo ? NSRange(location: lo, length: hi - lo)
            : NSRange(location: min(lo, max(0, pdf.numberOfCharacters - 1)), length: 1)
        guard let sel = pdf.selection(for: range), var ts = pdfTextSelection(sel, pageIndex: i, pdfPage: pdf) else { return nil }
        ts.charRange = range
        return ts
    }

    /// 拖曳選字（a、b 是 PDF 頁面座標）：頭尾和拖控制點一樣，停在筆最近的字縫。
    /// 不用 PDFPage.selection(from:to:)：它用的字的位置在換行之後會錯開一個字，每一行最後的字選不到
    func dragSelection(_ pdf: PDFPage, pageIndex i: Int, from a: CGPoint, to b: CGPoint) -> TextSelectionState? {
        let id = pages[i].id
        guard let ca = textCaret(pdf, pageID: id, a), let cb = textCaret(pdf, pageID: id, b) else { return nil }
        return caretSelection(pdf, pageIndex: i, ca, cb)
    }

    /// 離 p（PDF 頁面座標）最近的字和字之間的縫：在字的左半邊是這個字前面，右半邊是後面。
    /// 控制點才會停在手指的位置，不會跳到字的另一邊
    func textCaret(_ pdf: PDFPage, pageID: UUID, _ p: CGPoint) -> Int? {
        guard let i = nearestCharIndex(pdf, pageID: pageID, p) else { return nil }
        return p.x > charRects(pdf, pageID: pageID)[i].midX ? i + 1 : i
    }

    /// 結束選字（拷貝、螢光標示之後，或點了別的地方），回到原本的工具
    func endTextSelection() {
        clearTextSelection()
        returnFromTemporaryTool()
    }

    /// 選 PDF 文字是自動切過去的：用完切回原本的工具
    func returnFromTemporaryTool() {
        guard tool == .textSelect, let t = toolBeforeTemporary else { return }
        setTool(t)
    }

    func highlight(at p: CGPoint) -> (Int, UUID)? {
        guard let i = pageIndex(containing: p) else { return nil }
        let o = contentOrigin(i)
        let local = CGPoint(x: p.x - o.x, y: p.y - o.y)
        for h in pages[i].highlights.reversed() where h.rects.contains(where: { $0.contains(local) }) {
            return (i, h.id)
        }
        return nil
    }

    func clearTextSelection() {
        textSelection = nil
        overlay.showTextRects([])
    }

    func presentTextMenu(_ ts: TextSelectionState, removableHighlight: (Int, UUID)? = nil) {
        let bounds = ts.docRects.reduce(CGRect.null) { $0.union($1) }
        guard !bounds.isNull else { return }
        let anchor = docRectInView(bounds)
        let text = ts.text
        let colors = Palette.highlights.map { c in
            UIAction(title: c.name, image: UIImage(systemName: "circle.fill")?.withTintColor(UIColor(hex: c.hex), renderingMode: .alwaysOriginal)) { [weak self] _ in
                self?.addHighlight(ts, colorHex: c.hex)
            }
        }
        let menu = UIMenu(children: [
            UIAction(title: L("翻譯"), image: UIImage(systemName: "translate")) { [weak self] _ in
                guard let self else { return }
                TextServices.translate(text, from: self, anchor: anchor) { [weak self] translated in
                    self?.insertTextBox(at: CGPoint(x: bounds.midX, y: bounds.maxY + 50), text: translated)
                }
            },
            UIAction(title: L("拷貝"), image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                UIPasteboard.general.string = text
                self?.endTextSelection()
            },
            UIAction(title: L("查詢"), image: UIImage(systemName: "character.book.closed")) { [weak self] _ in
                guard let self else { return }
                TextServices.lookUp(text, from: self, anchor: anchor)
            },
            UIMenu(title: L("螢光標示"), image: UIImage(systemName: "highlighter"), children: colors),
        ] + removeHighlightActions(removableHighlight))
        presentMenu(menu, atDocPoint: CGPoint(x: bounds.midX, y: bounds.minY), avoiding: bounds)
    }

    private func removeHighlightActions(_ h: (Int, UUID)?) -> [UIMenuElement] {
        guard case let (pi, hid)? = h else { return [] }
        return [UIAction(title: L("移除螢光標示"), image: UIImage(systemName: "eraser"), attributes: .destructive) { [weak self] _ in
            self?.updatePage(pi) { $0.highlights.removeAll { $0.id == hid } }
            self?.endTextSelection()
        }]
    }

    func addHighlight(_ ts: TextSelectionState, colorHex: String) {
        let o = contentOrigin(ts.pageIndex)
        let rects = ts.docRects.map { $0.offsetBy(dx: -o.x, dy: -o.y) }
        updatePage(ts.pageIndex) { $0.highlights.append(TextHighlight(rects: rects, colorHex: colorHex)) }
        endTextSelection()
    }

    /// 螢光筆畫在 PDF 文字上時，改成對齊文字、放在文字底下的螢光標示
    func snapHighlightToText(_ stroke: PKStroke) -> Bool {
        let b = stroke.renderBounds
        guard b.height < 48, b.width > 8 else { return false }
        let pts = stroke.path.map { $0.location.applying(stroke.transform) }
        guard let first = pts.first, let last = pts.last, let i = pageIndex(containing: b.center),
              let pdf = session.pdfPage(for: pages[i]) else { return false }
        let a = CGPoint(x: min(first.x, last.x), y: b.midY)
        let c = CGPoint(x: max(first.x, last.x), y: b.midY)
        guard let ts = dragSelection(pdf, pageIndex: i, from: pdfPoint(a, pageIndex: i, pdfPage: pdf), to: pdfPoint(c, pageIndex: i, pdfPage: pdf))
        else { return false }
        let rects = ts.docRects
        guard rects.contains(where: { $0.insetBy(dx: 0, dy: -8).intersects(b) }) else { return false }
        let o = contentOrigin(i)
        // 畫在文字底下，用「和白色混合」模擬透明度，深淺和一般螢光筆跡一致
        let preset = BrushStore.shared.current
        let color = preset.color.lightened(1 - preset.effectiveOpacity).hexString
        updatePage(i) { $0.highlights.append(TextHighlight(rects: rects.map { $0.offsetBy(dx: -o.x, dy: -o.y) }, colorHex: color)) }
        return true
    }
}

extension UIImage {
    func downscaled(maxPixel: CGFloat) -> UIImage {
        let px = CGSize(width: size.width * scale, height: size.height * scale)
        let longest = max(px.width, px.height)
        guard longest > maxPixel else { return self }
        let s = maxPixel / longest
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        let target = CGSize(width: (px.width * s).rounded(), height: (px.height * s).rounded())
        return UIGraphicsImageRenderer(size: target, format: fmt).image { _ in
            draw(in: CGRect(origin: .zero, size: target))
        }
    }
}
