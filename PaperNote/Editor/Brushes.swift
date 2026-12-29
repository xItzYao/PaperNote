import UIKit
import PencilKit
import SwiftUI

enum InkStyle: String, Codable, CaseIterable, Identifiable {
    case pen, monoline, fountainPen, pencil, marker, crayon, watercolor

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pen: return L("鋼筆")
        case .monoline: return L("原子筆")
        case .fountainPen: return L("毛筆／沾水筆")
        case .pencil: return L("鉛筆")
        case .marker: return L("螢光筆")
        case .crayon: return L("蠟筆")
        case .watercolor: return L("水彩")
        }
    }

    var inkType: PKInk.InkType {
        switch self {
        case .pen: return .pen
        case .monoline: return .monoline
        case .fountainPen: return .fountainPen
        case .pencil: return .pencil
        case .marker: return .monoline   // 螢光筆：固定粗細、整條同一個顏色
        case .crayon: return .crayon
        case .watercolor: return .watercolor
        }
    }

    /// 筆工具列的「細、中、粗」（PencilKit 畫的筆不會比它畫得出來的最細值更細，見 pencilKitWidthRange）
    var styleWidths: [CGFloat] {
        switch self {
        case .monoline: return [0.8, 2, 4]
        case .pen: return [1, 2.5, 5]
        case .fountainPen: return [1.5, 4, 8]
        case .pencil: return [2.4, 4, 8]
        case .marker: return [10, 18, 30]
        case .crayon: return [6, 12, 24]
        case .watercolor: return [6, 16, 30]
        }
    }

    /// 自製筆刷只畫原子筆。其他筆要和 PencilKit 一模一樣（寫的時候、放開後都是），交給 PencilKit 畫
    var usesCustomInk: Bool { self == .monoline }

    /// 這種筆實際可以調的粗細（自製筆刷可以更細）
    var usableWidthRange: ClosedRange<CGFloat> {
        usesCustomInk && EditorSettings.shared.customInk ? widthRange : pencilKitWidthRange
    }

    /// 自製筆刷最細可以到多細
    static let finestWidth: CGFloat = 0.3

    /// 自製筆刷可以調的粗細（上限不照 PencilKit 宣稱的範圍：螢光筆 18pt 用的就是宣稱上限 4pt 的墨水，照樣畫得出來）
    var widthRange: ClosedRange<CGFloat> {
        switch self {
        case .pen, .monoline: return Self.finestWidth...20
        case .fountainPen: return Self.finestWidth...26
        case .pencil: return Self.finestWidth...16
        case .marker: return 4...40
        case .crayon: return Self.finestWidth...40
        case .watercolor: return Self.finestWidth...60
        }
    }

    /// PencilKit 的筆可以調的粗細：下限是這種筆真正畫得出來的最細值（再細會完全畫不出來）
    var pencilKitWidthRange: ClosedRange<CGFloat> {
        let lower = max(0.1, (inkType.validWidthRange.lowerBound * 10 - 0.01).rounded(.up) / 10)
        return max(lower, widthRange.lowerBound)...widthRange.upperBound
    }

    /// 之前自製筆刷畫的鉛筆、蠟筆、水彩的質感。現在這些筆交給 PencilKit 畫，已經存下來的筆跡照這個畫
    var look: InkLook? {
        switch self {
        case .pencil: return InkLook(alpha: 0.55, grain: 0.55, gapRatio: 0.7)
        case .crayon: return InkLook(alpha: 0.7, grain: 0.4, gapRatio: 1.4)
        case .watercolor: return InkLook(alpha: 0.32, halo: 0.16)
        default: return nil
        }
    }

    /// 預覽用的一筆的形狀
    static func samplePath(in size: CGSize) -> [CGPoint] {
        (0...60).map { i in
            let t = CGFloat(i) / 60
            return CGPoint(x: 12 + (size.width - 24) * t, y: size.height / 2 - sin(t * .pi * 2) * size.height * 0.28)
        }
    }
}

/// 自製筆刷的質感：底色的透明度＋顆粒（一樣的顏色，斷斷續續疊上去）＋水彩的外暈
struct InkLook: Equatable {
    var alpha: CGFloat
    /// 顆粒的透明度；0＝沒有顆粒
    var grain: CGFloat = 0
    /// 顆粒的間隔（線寬的幾倍）
    var gapRatio: CGFloat = 1
    /// 外暈的透明度；0＝沒有
    var halo: CGFloat = 0

    /// 外暈比線寬寬多少
    static let haloSpread: CGFloat = 1.35
    var spread: CGFloat { halo > 0 ? Self.haloSpread : 1 }
    /// 放大很多時改用向量，只有一個透明度
    var flatOpacity: CGFloat { min(1, alpha + grain * 0.4 + halo * 0.5) }
}

/// 可以加進調色盤的喜歡的顏色（接在固定的 12 色後面），存在這台裝置
enum FavoriteColors {
    private static let key = "favoriteColors"
    static let limit = 36

    static var all: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
    /// 每改一次就加一（見 NotebookViewController.toolInputs）
    private(set) static var revision = 0 { didSet { NotificationCenter.default.post(name: .toolInputsChanged, object: nil) } }

    /// 已經有了（或滿了）回傳 false
    @discardableResult
    static func add(_ hex: String, besides fixed: [String] = BrushSettingsView.swatches) -> Bool {
        var list = all
        guard !list.contains(hex), !fixed.contains(hex), list.count < limit else { return false }
        list.append(hex)
        UserDefaults.standard.set(list, forKey: key)
        revision += 1
        return true
    }

    static func remove(_ hex: String) {
        UserDefaults.standard.set(all.filter { $0 != hex }, forKey: key)
        revision += 1
    }
}

/// 線條的粗細和虛線：整個 App 共用，不跟著哪一支常用筆刷走（換顏色時不會變）
struct LineSettings: Codable, Equatable {
    /// 筆、螢光筆各選哪一格：細（0）、中（1）、粗（2）。每種筆型的那一格是幾 pt 見 BrushStore.styleWidths
    var penSlot = 1
    var highlighterSlot = 1
    /// 虛線（只有筆有）
    var dashed = false
    /// 虛線每段長度、間距（pt；nil 依粗細自動決定）
    var dashLength: CGFloat?
    var gapLength: CGFloat?

    func slot(_ c: BrushCategory) -> Int { min(max(c == .pen ? penSlot : highlighterSlot, 0), 2) }

    mutating func setSlot(_ slot: Int, _ c: BrushCategory) {
        if c == .pen { penSlot = slot } else { highlighterSlot = slot }
    }
}

struct BrushPreset: Codable, Identifiable, Equatable {
    var id = UUID()
    var style: InkStyle
    var colorHex: String
    /// 粗細和下面的虛線：BrushStore 拿出來的筆刷已經換成共用的設定（見 LineSettings），存檔裡的是舊版各自記的
    var width: CGFloat
    /// 螢光筆的不透明度（nil 用預設 35%）
    var opacity: CGFloat? = nil
    /// 虛線（螢光筆不支援；舊存檔沒有這個欄位＝實線）
    var dashed: Bool? = nil
    /// 虛線每段長度、間距（pt；nil 依粗細自動決定）
    var dashLength: CGFloat? = nil
    var gapLength: CGFloat? = nil

    static let defaultMarkerOpacity: CGFloat = 0.35

    var color: UIColor { UIColor(hex: colorHex) }
    var effectiveOpacity: CGFloat { style == .marker ? (opacity ?? Self.defaultMarkerOpacity) : 1 }
    var inkColor: UIColor { style == .marker ? color.withAlphaComponent(effectiveOpacity) : color }
    /// 交給 PencilKit 的筆。粗細不低於這種筆畫得出來的最細值（舊設定可能更細）；上限不限制
    var tool: PKInkingTool { PKInkingTool(style.inkType, color: inkColor, width: max(width, style.pencilKitWidthRange.lowerBound)) }
    var isDashed: Bool { dashed == true && style != .marker }

    /// 預設的虛線每一段長度與間隔，依粗細決定
    static func defaultDashPattern(lineWidth w: CGFloat) -> (dash: CGFloat, gap: CGFloat) {
        (max(1, w * 3.5), max(1, w * 2.5))
    }

    /// 這支筆的虛線長度與間隔（有自訂就用自訂的 pt）
    func dashPattern(lineWidth w: CGFloat) -> (dash: CGFloat, gap: CGFloat) {
        let d = Self.defaultDashPattern(lineWidth: w)
        return (max(0.1, dashLength ?? d.dash), max(0.1, gapLength ?? d.gap))
    }
}

enum BrushCategory: String {
    case pen, highlighter
}

extension BrushPreset {
    var category: BrushCategory { style == .marker ? .highlighter : .pen }
}

/// 常用筆刷（收藏），存在 UserDefaults。筆和螢光筆分開，各自記住目前選的那支。
final class BrushStore {
    static let shared = BrushStore()

    private(set) var allPresets: [BrushPreset]
    private var currentIDs: [BrushCategory: UUID] = [:]
    /// 最近換工具的那本用筆還是螢光筆（presets、current 看這個；沒有編輯器的地方、測試用）。
    /// 編輯器自己看 brushCategory：iPad 兩個視窗可以一個用筆、一個用螢光筆
    var activeCategory: BrushCategory = .pen
    /// 筆刷、各類目前選的那支、共用的粗細和虛線，每改一次就加一（見 NotebookViewController.toolInputs）
    private(set) var revision = 0 { didSet { NotificationCenter.default.post(name: .toolInputsChanged, object: nil) } }
    private let key = "brushPresets.v1"

    /// 粗細和虛線（整個 App 共用）
    static let lineKey = "lineSettings.v1"
    private var _line = LineSettings()
    var line: LineSettings {
        get { _line }
        set {
            guard newValue != _line else { return }
            _line = newValue
            persistLine()
            revision += 1
        }
    }

    private func persistLine() {
        if let data = try? JSONEncoder().encode(_line) { UserDefaults.standard.set(data, forKey: Self.lineKey) }
    }

    /// 換上共用的粗細和虛線
    private func withLine(_ preset: BrushPreset) -> BrushPreset {
        var p = preset
        p.width = styleWidths(p.style)[_line.slot(p.category)]
        p.dashed = _line.dashed
        p.dashLength = _line.dashLength
        p.gapLength = _line.gapLength
        return p
    }

    var presets: [BrushPreset] { presets(activeCategory) }
    var currentID: UUID { current.id }
    var current: BrushPreset { current(activeCategory) }

    func presets(_ c: BrushCategory) -> [BrushPreset] { allPresets.filter { $0.category == c }.map(withLine) }

    func current(_ c: BrushCategory) -> BrushPreset {
        let list = presets(c)
        return list.first { $0.id == currentIDs[c] } ?? list.first ?? withLine(Self.defaults(c)[0])
    }

    private static func defaults(_ c: BrushCategory) -> [BrushPreset] {
        switch c {
        case .pen:
            return [
                BrushPreset(style: .monoline, colorHex: "#1A1A1AFF", width: 2.5),
                BrushPreset(style: .monoline, colorHex: "#1E5BD8FF", width: 2.5),
                BrushPreset(style: .monoline, colorHex: "#D32F2FFF", width: 2.5),
                BrushPreset(style: .pencil, colorHex: "#555555FF", width: 3),
                BrushPreset(style: .fountainPen, colorHex: "#1A1A1AFF", width: 4),
            ]
        case .highlighter:
            return [
                BrushPreset(style: .marker, colorHex: "#FFE14DFF", width: 18),
                BrushPreset(style: .marker, colorHex: "#8BE38BFF", width: 18),
                BrushPreset(style: .marker, colorHex: "#FF9EC4FF", width: 18),
                BrushPreset(style: .marker, colorHex: "#8FD3FFFF", width: 18),
            ]
        }
    }

    private init() {
        allPresets = []
        load()
    }

    /// 從雲端還原（合併進偏好設定）之後重新讀
    func reload() {
        load()
    }

    private func load() {
        revision += 1
        currentIDs = [:]
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([BrushPreset].self, from: data), !saved.isEmpty {
            allPresets = saved
        } else {
            allPresets = Self.defaults(.pen) + Self.defaults(.highlighter)
        }
        // 每一類至少要有一支
        for c in [BrushCategory.pen, .highlighter] where presets(c).isEmpty {
            allPresets.append(contentsOf: Self.defaults(c))
        }
        for c in [BrushCategory.pen, .highlighter] {
            if let s = UserDefaults.standard.string(forKey: "brushPresets.current.\(c.rawValue)"), let id = UUID(uuidString: s) {
                currentIDs[c] = id
            }
        }
        loadLine()
    }

    /// 共用的粗細和虛線。之前是每支筆刷各自記：第一次照目前那支筆、那支螢光筆的，寫起來才不會突然變粗變細
    private func loadLine() {
        if let data = UserDefaults.standard.data(forKey: Self.lineKey), let saved = try? JSONDecoder().decode(LineSettings.self, from: data) {
            _line = saved
            return
        }
        _line = LineSettings()
        // 全新的 App：用預設的，先不存（還原雲端備份時才會用雲端的）
        guard UserDefaults.standard.data(forKey: key) != nil else { return }
        for c in [BrushCategory.pen, .highlighter] {
            let mine = allPresets.filter { $0.category == c }
            guard let p = mine.first(where: { $0.id == currentIDs[c] }) ?? mine.first else { continue }
            let widths = styleWidths(p.style)
            let slot = widths.indices.min { abs(widths[$0] - p.width) < abs(widths[$1] - p.width) } ?? 1
            _line.setSlot(slot, c)
            // 自己調過的粗細不在三格裡：最接近的那一格改成它
            if abs(widths[slot] - p.width) > 0.01 { setStyleWidth(p.width, slot: slot, style: p.style) }
            if c == .pen {
                _line.dashed = p.isDashed
                _line.dashLength = p.dashLength
                _line.gapLength = p.gapLength
            }
        }
        persistLine()
    }

    private func persist() {
        // 粗細和虛線一起存：之後打開才不會又照筆刷裡的舊值換算一次
        persistLine()
        revision += 1
        if let data = try? JSONEncoder().encode(allPresets) {
            UserDefaults.standard.set(data, forKey: key)
        }
        for (c, id) in currentIDs {
            UserDefaults.standard.set(id.uuidString, forKey: "brushPresets.current.\(c.rawValue)")
        }
    }

    func select(_ id: UUID) {
        guard let p = allPresets.first(where: { $0.id == id }) else { return }
        currentIDs[p.category] = id
        persist()
    }

    // MARK: 細、中、粗（每種筆型各自記住，可以自訂 pt）

    func styleWidths(_ style: InkStyle) -> [CGFloat] {
        let saved = (UserDefaults.standard.array(forKey: "styleWidths.\(style.rawValue)") as? [Double])?.map { CGFloat($0) }
        guard let saved, saved.count == 3 else { return style.styleWidths }
        return saved
    }

    /// 換筆型：粗細留在同一格（細、中、粗），顏色不變
    func restyled(_ preset: BrushPreset, to style: InkStyle) -> BrushPreset {
        guard preset.style != style, preset.style != .marker, style != .marker else { return preset }
        let old = styleWidths(preset.style)
        let slot = old.indices.min { abs(old[$0] - preset.width) < abs(old[$1] - preset.width) } ?? 1
        var p = preset
        p.style = style
        p.width = styleWidths(style)[slot]
        return p
    }

    func setStyleWidth(_ width: CGFloat, slot: Int, style: InkStyle) {
        var widths = styleWidths(style)
        guard widths.indices.contains(slot) else { return }
        widths[slot] = min(max(width, style.widthRange.lowerBound), style.widthRange.upperBound)
        UserDefaults.standard.set(widths.map { Double($0) }, forKey: "styleWidths.\(style.rawValue)")
        revision += 1
    }

    func update(_ preset: BrushPreset) {
        guard let i = allPresets.firstIndex(where: { $0.id == preset.id }) else { return }
        allPresets[i] = preset
        persist()
    }

    @discardableResult
    func add(basedOn preset: BrushPreset) -> BrushPreset {
        var p = preset
        p.id = UUID()
        allPresets.append(p)
        currentIDs[p.category] = p.id
        persist()
        return p
    }

    func remove(_ id: UUID) {
        guard let p = allPresets.first(where: { $0.id == id }), presets(p.category).count > 1 else { return }
        allPresets.removeAll { $0.id == id }
        if currentIDs[p.category] == id { currentIDs[p.category] = presets(p.category).first?.id }
        persist()
    }

    /// 重新排列某一類的順序（另一類維持原樣）
    func setOrder(_ c: BrushCategory, ids: [UUID]) {
        let others = allPresets.filter { $0.category != c }
        let mine = ids.compactMap { id in allPresets.first { $0.id == id } }
        let rest = allPresets.filter { $0.category == c && !ids.contains($0.id) }
        allPresets = (c == .pen ? mine + rest + others : others + mine + rest)
        persist()
    }

    /// 和同一類的前一支交換位置
    func moveLeft(_ id: UUID) {
        guard let i = allPresets.firstIndex(where: { $0.id == id }) else { return }
        let c = allPresets[i].category
        guard let j = allPresets[..<i].lastIndex(where: { $0.category == c }) else { return }
        allPresets.swapAt(i, j)
        persist()
    }
}

struct BrushSettingsView: View {
    @State var preset: BrushPreset
    let onChange: (BrushPreset) -> Void
    /// 刪除這支筆刷；nil＝不能刪（這一類只剩這一支）
    var onDelete: (() -> Void)? = nil

    static let swatches = ["#1A1A1AFF", "#555555FF", "#1E5BD8FF", "#0F8A7EFF", "#2E7D32FF", "#D32F2FFF",
                           "#E65100FF", "#8E24AAFF", "#FFE14DFF", "#8BE38BFF", "#FF9EC4FF", "#8FD3FFFF"]
    @State private var favorites = FavoriteColors.all

    private func swatch(_ hex: String) -> some View {
        Circle()
            .fill(Color(uiColor: UIColor(hex: hex)))
            .frame(width: 30, height: 30)
            .overlay(Circle().stroke(Color.primary.opacity(preset.colorHex == hex ? 0.9 : 0.15),
                                     lineWidth: preset.colorHex == hex ? 3 : 1))
            .onTapGesture { preset.colorHex = hex }
    }

    private func styleTile(_ s: InkStyle) -> some View {
        let on = s == preset.style
        return Button { preset = BrushStore.shared.restyled(preset, to: s) } label: {
            VStack(spacing: 2) {
                Image(uiImage: s.previewImage(color: preset.colorHex, size: CGSize(width: 64, height: 22)))
                Text(s.title).font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(on ? Color.accentColor.opacity(0.18) : Color(uiColor: .secondarySystemFill)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(on ? Color.accentColor : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }
        // 同一列有好幾個按鈕：plain 才會各自點
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(s.title)
        .accessibilityIdentifier("penStyle.\(s.rawValue)")
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    var body: some View {
        Form {
            // 筆型和顏色在同一個選單：直接點格子換，不另外開下拉選單
            if preset.style != .marker {
                Section(L("筆型")) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                        ForEach(InkStyle.allCases.filter { $0 != .marker }) { styleTile($0) }
                    }
                }
            }
            Section(L("色票")) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 10), count: 6), spacing: 10) {
                    ForEach(Self.swatches, id: \.self) { swatch($0) }
                    // 喜歡的顏色：長按可以拿掉
                    ForEach(favorites, id: \.self) { hex in
                        swatch(hex).contextMenu {
                            Button(L("從色票移除"), systemImage: "trash", role: .destructive) {
                                FavoriteColors.remove(hex)
                                favorites = FavoriteColors.all
                            }
                        }
                    }
                }
                ColorPicker(L("自訂顏色"), selection: Binding(
                    get: { Color(uiColor: preset.color) },
                    set: { preset.colorHex = UIColor($0).hexString }
                ))
                Button(L("把這個顏色加進色票"), systemImage: "plus.circle") {
                    FavoriteColors.add(preset.colorHex)
                    favorites = FavoriteColors.all
                }
                .disabled(favorites.contains(preset.colorHex) || Self.swatches.contains(preset.colorHex) || favorites.count >= FavoriteColors.limit)
            }
            if preset.style == .marker {
                Section(L("不透明度：\(Int((preset.opacity ?? BrushPreset.defaultMarkerOpacity) * 100))%")) {
                    Slider(value: Binding(
                        get: { preset.opacity ?? BrushPreset.defaultMarkerOpacity },
                        set: { preset.opacity = $0 }
                    ), in: 0.1...0.9)
                }
            }
            // 粗細在工具列的細、中、粗調整（所有顏色共用），這裡只留預覽
            Section(L("預覽")) {
                StrokePreview(preset: preset)
                    .frame(height: 44)
            }
            if let onDelete {
                Section {
                    Button(L("刪除這支筆刷"), systemImage: "trash", role: .destructive, action: onDelete)
                }
            }
        }
        .onChange(of: preset) { _, newValue in
            var v = newValue
            let range = v.style.widthRange
            v.width = min(max(v.width, range.lowerBound), range.upperBound)
            if v != preset { preset = v }
            onChange(v)
        }
    }
}

extension InkStyle {
    /// 這種筆型用這個顏色畫的一筆（中等粗細）
    func previewImage(color: String, size: CGSize) -> UIImage {
        let path = (0...40).map { i -> CGPoint in
            let t = CGFloat(i) / 40
            return CGPoint(x: 4 + (size.width - 8) * t, y: size.height / 2 - sin(t * .pi * 2) * size.height * 0.25)
        }
        let width = min(max(styleWidths[1], 1.5), 4)
        return BrushPreset(style: self, colorHex: color, width: width)
            .strokePreview(path, in: size, scale: UIScreen.main.scale)
            .withRenderingMode(.alwaysOriginal)
    }
}

extension BrushPreset {
    /// 用這支筆畫一筆：和真正寫出來的一樣（原子筆用自製筆刷畫，其他筆是 PencilKit 畫）
    func strokePreview(_ path: [CGPoint], in size: CGSize, scale: CGFloat) -> UIImage {
        let rect = CGRect(origin: .zero, size: size)
        if style.usesCustomInk && EditorSettings.shared.customInk {
            let stroke = InkStroke(colorHex: colorHex, points: path.map { InkPoint($0, width: width) })
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            return UIGraphicsImageRenderer(size: size, format: format).image { InkRenderer.draw([stroke], in: $0.cgContext) }
        }
        let t = tool
        let stroke = ShapeRecognizer.makeStroke(points: path, ink: t.ink, width: t.width, sample: nil)
        return PKDrawing(strokes: [stroke]).image(from: rect, scale: scale)
    }
}

private struct StrokePreview: View {
    let preset: BrushPreset
    var body: some View {
        Canvas { ctx, size in
            if preset.style != .marker {
                let image = preset.strokePreview(InkStyle.samplePath(in: size), in: size, scale: ctx.environment.displayScale)
                ctx.draw(Image(uiImage: image), in: CGRect(origin: .zero, size: size))
                return
            }
            var path = Path()
            path.move(to: CGPoint(x: 12, y: size.height * 0.65))
            path.addCurve(to: CGPoint(x: size.width - 12, y: size.height * 0.35),
                          control1: CGPoint(x: size.width * 0.35, y: 0),
                          control2: CGPoint(x: size.width * 0.65, y: size.height))
            ctx.stroke(path, with: .color(Color(uiColor: preset.color).opacity(Double(preset.effectiveOpacity))),
                       style: StrokeStyle(lineWidth: preset.width, lineCap: .round))
        }
    }
}
