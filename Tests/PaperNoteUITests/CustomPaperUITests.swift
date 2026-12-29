import XCTest
import UIKit

/// 2026-12-30 要求：點紙張左下角的筆，直接在模板上畫。用手指從頭到尾真的點一遍（每一段的內容在 CustomPaperTests 測）：
/// 新增筆記本（預設空白紙）→ 點「橫線」左下角的筆 → 畫一筆 → 完成，剛畫的紙張已經選好 → 建立 → 第一頁就是那張紙。
/// 再從筆記本裡新增頁面：打開模板又取消，頁面照樣加得進去、寫得出來
final class CustomPaperUITests: XCTestCase {
    private var app: XCUIApplication!
    private var isRecording = false

    func testDrawingAPaperAndUsingIt() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "zh-Hant", "-fingerDrawing", "<true/>"]
        app.launch()

        // 資料庫左上角的「＋」：圖示的名稱跟著系統語言，也用圖示的代號找
        let add = app.buttons.matching(NSPredicate(format: "identifier == 'plus' OR label IN {'Add', '加入', '新增'}")).firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 30), "找不到資料庫的＋")
        tap(add)
        tap(button("新增筆記本"))
        XCTAssertTrue(button("紙張 空白").isSelected, "新筆記本預設是空白紙")

        tap(button("編輯紙張 橫線"))
        let done = app.navigationBars.buttons["完成"]
        XCTAssertTrue(done.waitForExistence(timeout: 20), "要打開編輯紙張的畫面")
        tap(button("筆"))
        try drawLine("在模板上")
        save("paper-ui-editor")
        tap(done)

        XCTAssertTrue(waitForMyPaperSelected(), "剛畫的紙張在清單裡，而且選好了")
        sleep(1)
        save("paper-ui-picker")
        tap(button("建立"))

        let page = app.descendants(matching: .any)["pageIndicator"]
        XCTAssertTrue(page.waitForExistence(timeout: 20), "要打開新的筆記本")
        XCTAssertEqual(page.label, "1 / 1")
        sleep(2)
        save("paper-ui-notebook")
        let onFirstPage = try inkPixels()
        XCTAssertGreaterThan(onFirstPage, 500, "第一頁就是剛畫的紙張")

        tap(button("頁面"))
        tap(button("在此頁後新增頁面…"))
        tap(button("編輯紙張 空白"))
        let cancel = app.navigationBars.buttons["取消"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 20), "從筆記本裡也打得開編輯紙張的畫面")
        sleep(1)
        tap(cancel)
        tap(button("紙張 方格"))
        tap(button("新增"))
        let added = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == '2 / 2'"), object: page)
        let result = XCTWaiter().wait(for: [added], timeout: 15)
        XCTAssertEqual(result, .completed, "要多一頁：\(page.label)")
        sleep(2)
        tap(button("筆"))
        try drawLine("在新的一頁上")
        save("paper-ui-added-page")
    }

    // MARK: 工具

    /// 沒過的時候留下當時的畫面和元件
    override func record(_ issue: XCTIssue) {
        if !isRecording, let app {
            isRecording = true
            save("paper-ui-failed")
            print("PAPERUI \(app.debugDescription)")
            isRecording = false
        }
        super.record(issue)
    }

    private func button(_ label: String, line: UInt = #line) -> XCUIElement {
        let b = app.buttons[label]
        XCTAssertTrue(b.waitForExistence(timeout: 15), "要有「\(label)」", line: line)
        return b
    }

    /// 點元件的正中間。導覽列上的選單，系統說點不到（isHittable 一直是 false），手指其實點得到
    private func tap(_ element: XCUIElement) {
        let deadline = Date().addingTimeInterval(2)
        while !element.isHittable, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        if element.isHittable {
            element.tap()
        } else {
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
    }

    /// 畫好的紙張出現在清單裡，而且是選著的（模擬器裡可能還有之前測試留下的，所以名稱只看開頭）
    private func waitForMyPaperSelected() -> Bool {
        let papers = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '紙張 我的紙張'"))
        let deadline = Date().addingTimeInterval(15)
        repeat {
            if papers.allElementsBoundByIndex.contains(where: { $0.isSelected }) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        } while Date() < deadline
        return false
    }

    /// 在頁面中間畫一筆，看得到才回來。這裡測的是紙張，不是寫字：很慢的 CI 上模擬器偶爾整個觸碰
    /// 沒送進 App（見 CanvasDrag），沒畫上去就再畫一次
    private func drawLine(_ what: String) throws {
        let before = try inkPixels()
        XCTAssertLessThan(before, 50, "\(what)：還沒畫，格線是淺色的不算")
        let window = app.windows.firstMatch
        for _ in 0..<3 {
            let from = window.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.45))
            let to = window.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0)
            sleep(1)
            let now = try inkPixels()
            if now > before + 500 { return }
        }
        XCTFail("\(what)：畫不出來")
    }

    /// 畫面中間（畫了一筆的地方）有幾個深色的像素
    private func inkPixels() throws -> Int {
        let screen = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
        let w = CGFloat(screen.width), h = CGFloat(screen.height)
        let area = CGRect(x: w * 0.3, y: h * 0.3, width: w * 0.35, height: h * 0.35).integral
        let part = try XCTUnwrap(screen.cropping(to: area))
        let columns = part.width, rows = part.height
        var px = [UInt8](repeating: 255, count: columns * rows * 4)
        px.withUnsafeMutableBytes { buffer in
            let ctx = CGContext(data: buffer.baseAddress, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: columns * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            ctx?.draw(part, in: CGRect(x: 0, y: 0, width: columns, height: rows))
        }
        var dark = 0
        var i = 0
        while i < px.count {
            let r = Int(px[i])
            let g = Int(px[i + 1])
            let b = Int(px[i + 2])
            let sum: Int = r + g + b
            if sum < 300 { dark += 1 }
            i += 4
        }
        return dark
    }

    /// 截圖存到電腦的 ~/toolbar-shots（CI 上傳成 artifact，用看的）
    private func save(_ name: String) {
        guard let home = ProcessInfo.processInfo.environment["SIMULATOR_HOST_HOME"] else { return }
        let dir = URL(fileURLWithPath: home).appendingPathComponent("toolbar-shots")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent(name + ".png"))
    }
}
