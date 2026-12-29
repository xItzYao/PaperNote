import XCTest
import PencilKit
@testable import PaperNote

/// 要求（12/30）：虛線和筆的粗細是全域的設定，不要每個顏色各自記；顏色中間表示粗細的點點拿掉
final class SharedLineSettingsTests: XCTestCase {
    private var window: UIWindow!
    private var editor: NotebookViewController!
    private var notebookID: UUID!
    private var savedDefaults: [String: Any?] = [:]
    private let keys = ["brushPresets.v1", "brushPresets.current.pen", "brushPresets.current.highlighter", BrushStore.lineKey,
                        "styleWidths.monoline", "styleWidths.marker"]
    private var store: BrushStore { .shared }

    override func setUpWithError() throws {
        for k in keys { savedDefaults[k] = UserDefaults.standard.object(forKey: k) }
        // 從預設的筆刷開始（別的測試可能加過、改過）
        for k in keys { UserDefaults.standard.removeObject(forKey: k) }
        store.reload()
        let meta = LibraryStore.shared.createNotebook(title: "SharedLine", folder: nil, paper: .blank, landscape: false)
        notebookID = meta.id
        editor = NotebookViewController(session: try NotebookSession(id: meta.id), initialPageID: nil, onClose: {})
        window = try TestWindow.make()
        window.rootViewController = editor
        window.makeKeyAndVisible()
        editor.view.layoutIfNeeded()
        editor.setTool(.pen)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    }

    override func tearDown() {
        for (k, v) in savedDefaults { UserDefaults.standard.set(v, forKey: k) }
        store.reload()
        window.isHidden = true
        window = nil
        editor = nil
        LibraryStore.shared.deleteNotebook(notebookID)
        super.tearDown()
    }

    private func write(y: CGFloat) -> InkStroke? {
        let o = editor.contentOrigin(0)
        editor.inkBegan(.init(point: CGPoint(x: o.x + 100, y: o.y + y), force: 0.5))
        editor.inkMoved([.init(point: CGPoint(x: o.x + 200, y: o.y + y), force: 0.5), .init(point: CGPoint(x: o.x + 300, y: o.y + y), force: 0.5)])
        editor.inkEnded(cancelled: false)
        return editor.pages[0].ink.last
    }

    /// 選「粗」之後換別的顏色：還是粗的，寫出來也是
    func testTheWidthStaysWhenChangingColors() throws {
        let pens = store.presets(.pen).filter { $0.style == .monoline }
        XCTAssertGreaterThan(pens.count, 1, "測試的前提：有兩個顏色的原子筆")
        let thick = store.styleWidths(.monoline)[2]
        editor.penWidthButtons[2].sendActions(for: .touchUpInside)
        for (i, p) in pens.enumerated() {
            if p.id != editor.currentBrush.id { editor.selectPreset(p.id) } // 已經選著的再點一次會打開設定
            XCTAssertEqual(editor.currentBrush.width, thick, "\(p.colorHex)：也是粗的")
            let stroke = try XCTUnwrap(write(y: 200 + CGFloat(i) * 40))
            XCTAssertEqual(stroke.colorHex, p.colorHex)
            XCTAssertEqual(stroke.points[0].width, thick, accuracy: 0.001, "寫出來的線是粗的")
        }
        // 換成別種筆：一樣是「粗」，幾 pt 照那種筆自己的
        let pencil = try XCTUnwrap(store.presets(.pen).first { $0.style == .pencil })
        editor.selectPreset(pencil.id)
        XCTAssertEqual(editor.currentBrush.width, store.styleWidths(.pencil)[2])
        XCTAssertEqual((editor.canvas.tool as? PKInkingTool)?.width, store.styleWidths(.pencil)[2])
        // 螢光筆自己一組
        XCTAssertEqual(store.current(.highlighter).width, store.styleWidths(.marker)[1], "螢光筆的粗細不跟著筆變")
    }

    /// 開了虛線之後換顏色：還是虛線
    func testTheDashStaysWhenChangingColors() throws {
        let pens = store.presets(.pen).filter { $0.style == .monoline }
        try XCTUnwrap(editor.penDashButton).sendActions(for: .touchUpInside)
        editor.selectPreset(pens[1].id)
        XCTAssertTrue(editor.currentBrush.isDashed)
        _ = write(y: 200)
        XCTAssertGreaterThan(editor.pages[0].ink.count, 3, "另一個顏色寫出來也是虛線")
        try XCTUnwrap(editor.penDashButton).sendActions(for: .touchUpInside)
        editor.selectPreset(pens[0].id)
        XCTAssertFalse(editor.currentBrush.isDashed, "關掉也是全部一起關")
        XCTAssertFalse(store.current(.highlighter).isDashed)
    }

    /// 顏色就是一整塊顏色：中間沒有點點，粗細、虛線怎麼改都一樣
    func testTheColorSwatchHasNoWidthDot() throws {
        let p = try XCTUnwrap(store.presets(.pen).first { $0.style == .monoline })
        let before = editor.presetImage(p, selected: false)
        let cg = try XCTUnwrap(before.cgImage)
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = try XCTUnwrap(CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(cg, in: CGRect(x: -cg.width / 2, y: -cg.height / 2, width: cg.width, height: cg.height))
        XCTAssertLessThan(px[0], 60, "黑筆的正中間是黑的，不是白點：\(px)")
        store.line = LineSettings(penSlot: 2, highlighterSlot: 2, dashed: true)
        let after = editor.presetImage(try XCTUnwrap(store.presets(.pen).first { $0.id == p.id }), selected: false)
        XCTAssertEqual(before.pngData(), after.pngData(), "粗細、虛線不畫在顏色上")
    }

    /// 更新 App 之後第一次打開：之前是每支筆各自記的，照手上那支的，寫起來不會突然變粗變細
    func testUpgradingKeepsTheLookOfThePenInHand() throws {
        var a = BrushPreset(style: .monoline, colorHex: "#1A1A1AFF", width: 0.8)
        a.dashed = false
        var b = BrushPreset(style: .monoline, colorHex: "#D32F2FFF", width: 2.7)
        b.dashed = true
        b.dashLength = 6
        let m = BrushPreset(style: .marker, colorHex: "#FFE14DFF", width: 30)
        let d = UserDefaults.standard
        d.set(try JSONEncoder().encode([a, b, m]), forKey: "brushPresets.v1")
        d.set(b.id.uuidString, forKey: "brushPresets.current.pen")
        d.removeObject(forKey: BrushStore.lineKey)
        store.reload()
        XCTAssertEqual(store.current(.pen).id, b.id)
        XCTAssertEqual(store.current(.pen).width, 2.7, accuracy: 0.001, "手上那支筆一樣粗")
        XCTAssertTrue(store.current(.pen).isDashed)
        XCTAssertEqual(store.current(.pen).dashLength, 6)
        XCTAssertEqual(store.line.penSlot, 1, "2.7 最接近「中」")
        XCTAssertEqual(store.styleWidths(.monoline)[1], 2.7, accuracy: 0.001)
        XCTAssertEqual(store.line.highlighterSlot, 2, "30pt 是螢光筆的「粗」")

        // 之後換顏色、再重開：不會又照那支筆的舊值換算
        store.select(a.id)
        XCTAssertEqual(store.current(.pen).width, 2.7, accuracy: 0.001)
        store.reload()
        XCTAssertEqual(store.current(.pen).id, a.id)
        XCTAssertEqual(store.current(.pen).width, 2.7, accuracy: 0.001)
        XCTAssertTrue(store.current(.pen).isDashed)
    }
}
