import XCTest

extension XCUIApplication {
    /// 用手指在畫布上慢慢拖一段（寫字、圈套索、捲動；座標是視窗的比例）。hold：畫完停在終點不放。
    ///
    /// 很慢的 CI 機器上，模擬器偶爾只把「按下」送進 App：中間的移動一個都沒送，最後說這個觸碰取消了
    /// （App 裡的紀錄：「cancelled moves=0 len=0」）。App 根本沒收到這一下，不能算筆跡不見、頁面捲不動，所以重來一次。
    /// 只有這一種情況重來；觸碰有移動、或是正常放開的，沒反應就是 App 的問題，照樣算失敗
    func dragOnCanvas(from a: CGVector, to b: CGVector, hold: TimeInterval = 0) {
        let w = windows.firstMatch
        var previous = ""
        for attempt in 1...3 {
            w.coordinate(withNormalizedOffset: a)
                .press(forDuration: 0.05, thenDragTo: w.coordinate(withNormalizedOffset: b), withVelocity: .slow, thenHoldForDuration: hold)
            let touch = descendants(matching: .any)["lastTouch"].label
            // 開頭是第幾個觸碰：和上一次一樣，代表這一次的紀錄還沒更新，不是又沒送到
            guard touch != previous, touch.hasSuffix("cancelled moves=0 len=0") else { return }
            previous = touch
            print("CANVASDRAG touch never moved inside the app (attempt \(attempt)): \(touch)")
        }
    }
}
