import XCTest

/// 回報的問題：大幅度縮放、手指沒放開時頁面會跳，縮放中心好像不對。
/// 頁面縮到比螢幕窄（左右留白置中）之後，用兩指在畫面左邊往回放大：
/// 縮放途中頁面要跟著手指，不能被程式拉向正中間，也不能有一格突然跳開
/// （App 記下每次縮放的摘要和每一次跳開，見 ZoomTrace.pinchMoved）
final class PinchJumpUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    /// 打開測試用的筆記本，一開始就縮到頁面寬度的 zoom 倍
    private func launch(zoomedOut zoom: Double) {
        app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "zh-Hant", "-uiTestNotebook", "-uiTestZoomedOut", String(zoom)]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["pageIndicator"].waitForExistence(timeout: 20), "要打開測試用的筆記本")
        sleep(1)
    }

    /// 兩指在畫面左邊往回放大，回傳這次縮放的摘要
    private func pinchInOnTheLeft() -> String {
        let spot = app.descendants(matching: .any)["pinchSpot"]
        XCTAssertTrue(spot.exists)
        spot.pinch(withScale: 3, velocity: 1)
        sleep(1)
        let summary = app.descendants(matching: .any)["zoomJumps"].label
        print("PINCH \(name): \(summary)")
        XCTAssertTrue(summary.contains("zoom: pinch"), "沒有縮放的摘要：\(summary)")
        return summary
    }

    /// 摘要裡的數字，例如 drift=12
    private func number(_ key: String, in s: String) -> Double {
        guard let r = s.range(of: key + "=") else { return .infinity }
        return Double(s[r.upperBound...].prefix { $0.isNumber || $0 == "." }) ?? .infinity
    }

    /// 放大後頁面還是比螢幕窄。頁面不在正中間時，系統本身會稍微拉住它（CI 上量到 55pt；
    /// 改之前程式每一格再把它往正中間拉，量到 122pt）
    func testZoomingBackInBelowThePageWidthFollowsTheFingers() {
        launch(zoomedOut: 0.55)
        let summary = pinchInOnTheLeft()
        XCTAssertTrue(summary.hasPrefix("0"), "縮放途中頁面跳開手指：\(summary)")
        XCTAssertLessThan(number("drift", in: summary), 80, "縮放途中頁面被拉離手指底下：\(summary)")
    }

    /// 放大到超過頁面寬度（左右留白收掉的那一刻）：不能跳
    func testZoomingPastThePageWidthDoesNotJump() {
        launch(zoomedOut: 0.75)
        let summary = pinchInOnTheLeft()
        XCTAssertGreaterThan(number("->", in: summary), 1, "要放大到超過頁面寬度：\(summary)")
        XCTAssertTrue(summary.hasPrefix("0"), "縮放途中頁面跳開手指：\(summary)")
        XCTAssertLessThan(number("drift", in: summary), 80, "縮放途中頁面被拉離手指底下：\(summary)")
    }
}
