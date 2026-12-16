import XCTest

/// 使用者要求（12/16）：可以開好幾個 PaperNote 視窗。「在新視窗打開」真的開出第二個視窗，筆記本開在那個視窗
final class MultiWindowUITests: XCTestCase {
    func testOpenInNewWindowShowsTheNotebookInASecondWindow() {
        let app = XCUIApplication()
        // -uiTestNewWindow：建好測試用的筆記本後，從第一個視窗按「在新視窗打開」
        app.launchArguments = ["-appLanguage", "zh-Hant", "-uiTestNotebook", "-uiTestNewWindow"]
        app.launch()
        let info = app.descendants(matching: .any)["uiTestWindow"]
        guard info.waitForExistence(timeout: 30) else { return XCTFail("要開出第二個視窗、打開筆記本") }
        XCTAssertTrue(info.label.hasPrefix("other"), "筆記本開在新的視窗，不是原本的視窗｜\(info.label)")
        XCTAssertTrue(info.label.contains("scenes=2"), "App 有兩個視窗｜\(info.label)")
        XCTAssertTrue(app.buttons["套索"].exists, "新視窗裡是筆記本的畫面")
    }
}
