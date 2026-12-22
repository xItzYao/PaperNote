import UIKit

/// 只有 UI 測試會裝在編輯器上：記下系統實際送來的每一個觸碰（移動幾次、放開還是被取消）。
/// 很慢的 CI 機器上，模擬器有時只送「按下」，中間的移動都沒送，最後說取消——App 沒有筆跡可以留。
/// 有這個紀錄，測試才分得出是觸碰沒送到，還是 App 把筆跡弄丟了
final class UITestTouchTrace: UIGestureRecognizer {
    /// 每個觸碰結束時的摘要，例如「3 ended moves=64 len=312」「4 cancelled moves=0 len=0」
    var onSummary: ((String) -> Void)?
    private var tracked: UITouch?
    private var count = 0, moves = 0
    private var length: CGFloat = 0
    private var last = CGPoint.zero

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    // PencilKit 或自製筆刷開始寫之後，還是要看得到同一個觸碰剩下的部分；也不能影響它們
    override func canBePrevented(by g: UIGestureRecognizer) -> Bool { false }
    override func canPrevent(_ g: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard tracked == nil, let t = touches.first else { return }
        tracked = t
        count += 1
        moves = 0
        length = 0
        last = t.location(in: nil)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracked, touches.contains(t) else { return }
        let p = t.location(in: nil)
        moves += 1
        length += p.distance(to: last)
        last = p
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { finish(touches, "ended") }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { finish(touches, "cancelled") }

    private func finish(_ touches: Set<UITouch>, _ how: String) {
        guard let t = tracked, touches.contains(t) else { return }
        let s = "\(count) \(how) moves=\(moves) len=\(Int(length))"
        DebugLog.add("touch \(s)")
        onSummary?(s)
        state = .failed
    }

    override func reset() {
        super.reset()
        tracked = nil
    }
}
