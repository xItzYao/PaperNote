import XCTest
@testable import PaperNote

/// 防誤觸：寫完字馬上用手指滑頁面要能捲動，壓在筆尖旁的手掌要擋住
final class PalmRejectionTests: XCTestCase {
    private var window: UIWindow!
    private var editor: NotebookViewController!
    private var notebookID: UUID!
    private var modeBefore = "right"

    override func setUpWithError() throws {
        modeBefore = EditorSettings.shared.palmRejection
        EditorSettings.shared.palmRejection = "right"
        let meta = LibraryStore.shared.createNotebook(title: "PalmTest", folder: nil, paper: .blank, landscape: false)
        notebookID = meta.id
        editor = NotebookViewController(session: try NotebookSession(id: meta.id), initialPageID: nil, onClose: {})
        window = try TestWindow.make()
        window.rootViewController = editor
        window.makeKeyAndVisible()
        editor.view.layoutIfNeeded()
    }

    override func tearDown() {
        EditorSettings.shared.palmRejection = modeBefore
        window.isHidden = true
        window = nil
        editor = nil
        LibraryStore.shared.deleteNotebook(notebookID)
        super.tearDown()
    }

    /// 筆剛在 (500, 600) 離開螢幕 seconds 秒
    private func pencilLifted(_ seconds: CFTimeInterval, at p: CGPoint = CGPoint(x: 500, y: 600)) {
        editor.pencilDown = false
        editor.lastPencilPoint = p
        editor.lastPencilTime = CACurrentMediaTime() - seconds
    }

    /// 回報的問題：開右手防誤觸，寫完字用手指滑很多下才捲得動。
    /// 使用者的手指觸碰大小（除錯紀錄裡的 r）有 31.3、41.7、52.1，常常在筆尖右下方滑
    func testUsersFingerRightAfterWritingIsNotAPalm() {
        for r in [31.3, 41.7, 52.1] as [CGFloat] {
            for t in [0.1, 0.5, 1.2] {
                pencilLifted(t)
                let finger = FakeTouch(type: .direct, radius: r, location: CGPoint(x: 620, y: 700))
                XCTAssertFalse(editor.isPalmTouch(finger), "筆離開 \(t) 秒後、半徑 \(r) 的手指被當成手掌")
            }
        }
    }

    func testPalmNextToThePenIsStillBlocked() {
        // 寫字中：手掌一定擋
        editor.pencilDown = true
        editor.lastPencilTime = CACurrentMediaTime()
        XCTAssertTrue(editor.isPalmTouch(FakeTouch(type: .direct, radius: 31.3, location: CGPoint(x: 620, y: 700))))
        // 剛寫完：筆尖右下方的大面積觸碰（手掌）
        pencilLifted(0.5)
        XCTAssertTrue(editor.isPalmTouch(FakeTouch(type: .direct, radius: 72.9, location: CGPoint(x: 620, y: 700))))
        // 很大的觸碰不管什麼時候都算手掌
        pencilLifted(100)
        XCTAssertTrue(editor.isPalmTouch(FakeTouch(type: .direct, radius: 93.8, location: CGPoint(x: 100, y: 100))))
    }

    func testOffMeansNothingIsAPalm() {
        EditorSettings.shared.palmRejection = "off"
        editor.pencilDown = true
        editor.lastPencilTime = CACurrentMediaTime()
        XCTAssertFalse(editor.isPalmTouch(FakeTouch(type: .direct, radius: 93.8)))
    }

    /// 回報的問題（11/20）：開右手防誤觸，右手放上去頁面會快速跑掉。實機的除錯紀錄（筆尖在 (500, 600)）：
    /// 手掌的觸碰半徑常常只有 31～62，跟手指差不多，但手放下去是好幾個觸碰一起出現
    func testAHandPutDownIsAPalmEvenWhenItsTouchesAreFingerSized() {
        // 寫完 6 秒後手放下：41.7、52.1、62.6 三個一起（62.6 比手指最大的 52.1 大一格）
        pencilLifted(6.0)
        XCTAssertTrue(editor.isPalmTouch(FakeTouch(type: .direct, radius: 62.6, location: CGPoint(x: 498, y: 674))), "比手指大一格")
        XCTAssertTrue(editor.isPalmTouch(FakeTouch(type: .direct, radius: 41.7, location: CGPoint(x: 583, y: 756)), together: 3), "三個一起按下")
        // 寫完 0.9 秒：三個 52.1 一起
        pencilLifted(0.9)
        XCTAssertTrue(editor.isPalmTouch(FakeTouch(type: .direct, radius: 52.1, location: CGPoint(x: 764, y: 614)), together: 3))
    }

    /// 回報的問題（11/26）：手一拿開就兩指縮放，常常縮放不了。縮放的地方通常就是剛寫完的字，
    /// 兩根手指一前一後放下，第二根放下時「兩個一起、剛寫完、在筆尖右下方」就被當成手掌。
    /// 防誤觸不看筆離開多久：筆離開螢幕之後才放下的兩根手指，一律可以捲動、縮放
    func testPinchingRightWhereYouJustWroteZooms() {
        for t in [0.05, 0.3, 0.58, 1.0, 1.4] {
            pencilLifted(t)
            // 第一根在筆尖右下方，第二根再右下一點（兩指張開）
            XCTAssertFalse(editor.isPalmTouch(FakeTouch(type: .direct, radius: 41.7, location: CGPoint(x: 560, y: 650))),
                           "筆離開 \(t) 秒：第一根手指")
            XCTAssertFalse(editor.isPalmTouch(FakeTouch(type: .direct, radius: 52.1, location: CGPoint(x: 680, y: 760)), together: 2),
                           "筆離開 \(t) 秒：第二根手指")
        }
    }

    /// 寫字時就壓在螢幕上的手：筆抬起來換下一個字，手還壓著，一直算手掌到手離開為止
    func testAHandRestingWhileWritingStaysAPalmAfterThePencilLifts() {
        editor.pencilDown = true
        editor.lastPencilTime = CACurrentMediaTime()
        let hand = FakeTouch(type: .direct, radius: 41.7, location: CGPoint(x: 620, y: 720))
        editor.palmBlocker.touchesBegan([hand], with: FakeEvent([hand]))
        XCTAssertTrue(editor.palmBlocker.holdingPalm)
        pencilLifted(0.2)
        let other = FakeTouch(type: .direct, radius: 41.7, location: CGPoint(x: 700, y: 760))
        editor.palmBlocker.touchesBegan([other], with: FakeEvent([hand, other]))
        XCTAssertTrue(editor.palmBlocker.holdingPalm, "手還壓著，頁面不能被捲動、縮放")
        XCTAssertEqual(editor.palmBlocker.state, .began)
        editor.palmBlocker.touchesEnded([hand, other], with: FakeEvent([hand, other]))
    }

    func testFingersStillScrollAndZoom() {
        // 寫完馬上一個手指滑（之前的需求）
        pencilLifted(0.5)
        XCTAssertFalse(editor.isPalmTouch(FakeTouch(type: .direct, radius: 52.1, location: CGPoint(x: 620, y: 700))))
        // 紀錄裡真的兩指縮放：很久沒寫字；寫完 1.7 秒在右邊縮放
        pencilLifted(80)
        XCTAssertFalse(editor.isPalmTouch(FakeTouch(type: .direct, radius: 52.1, location: CGPoint(x: 620, y: 700)), together: 2))
        XCTAssertFalse(editor.isPalmTouch(FakeTouch(type: .direct, radius: 41.7, location: CGPoint(x: 478, y: 592)), together: 2))
        pencilLifted(1.73)
        XCTAssertFalse(editor.isPalmTouch(FakeTouch(type: .direct, radius: 31.3, location: CGPoint(x: 1008, y: 766)), together: 2))
        // 寫完 0.58 秒，在筆尖的另一邊（左手）兩指縮放
        pencilLifted(0.58)
        XCTAssertFalse(editor.isPalmTouch(FakeTouch(type: .direct, radius: 41.7, location: CGPoint(x: 250, y: 700)), together: 2))
    }

    func testThreeTouchesLandingTogetherKeepThePageStill() {
        // 擋住捲動、縮放的辨識器：三個一起按下（手放下去）就開始，頁面不會跟著滑
        pencilLifted(6.0)
        let hand = Set([41.7, 52.1, 52.1].enumerated().map { i, r in
            FakeTouch(type: .direct, radius: r, location: CGPoint(x: 580 + CGFloat(i) * 30, y: 760)) as UITouch
        })
        editor.palmBlocker.touchesBegan(hand, with: FakeEvent(hand))
        XCTAssertEqual(editor.palmBlocker.state, .began)
        XCTAssertTrue(editor.palmBlocker.holdingPalm)
        editor.palmBlocker.touchesEnded(hand, with: FakeEvent(hand))
    }

    /// 回報的問題（12/1）：加了「剛寫完、在筆右邊 200pt 外、41.7 以上算手掌」之後更常滑不動：
    /// 寫完字馬上在右邊用手指滑，正是最常見的捲動
    func testScrollingOnTheRightRightAfterWritingIsNotBlocked() {
        let pen = CGPoint(x: 500, y: 600)
        for r in [41.7, 52.1] as [CGFloat] {
            for since in [0.3, 1.0, 4.0] {
                for dx in [250, 400, 600] as [CGFloat] {
                    pencilLifted(since, at: pen)
                    let finger = FakeTouch(type: .direct, radius: r, location: CGPoint(x: pen.x + dx, y: pen.y - 100))
                    XCTAssertFalse(editor.isPalmTouch(finger), "筆離開 \(since) 秒、在筆右邊 \(dx)、半徑 \(r) 的手指被當成手掌")
                }
            }
        }
    }

    /// 手勢標記資料裡會讓頁面跑掉的手掌：按下時 52.1（跟手指一樣），移動中變成 73、114.7。
    /// 變大的那一刻就是手掌：停下捲動，頁面放回按下時的位置，手還壓著的時候也不能再捲動
    func testATouchThatGrowsIntoAPalmPutsThePageBack() {
        pencilLifted(1.9)
        editor.canvas.contentOffset = CGPoint(x: 0, y: 100)
        let start = editor.canvas.contentOffset
        let hand = FakeTouch(type: .direct, radius: 52.1, location: CGPoint(x: 700, y: 700))
        editor.palmBlocker.touchesBegan([hand], with: FakeEvent([hand]))
        XCTAssertFalse(editor.palmBlocker.holdingPalm, "按下時跟手指一樣大：先當手指")
        // 頁面跟著捲了一段
        editor.canvas.contentOffset = CGPoint(x: 0, y: 167)
        hand.point = CGPoint(x: 700, y: 633)
        hand.radius = 73.0
        hand.fakePhase = .moved
        editor.palmBlocker.touchesMoved([hand], with: FakeEvent([hand]))
        XCTAssertTrue(editor.palmBlocker.holdingPalm, "變大到 73：手掌")
        XCTAssertEqual(editor.canvas.contentOffset, start, "頁面放回手掌按下時的位置")
        XCTAssertEqual(editor.palmBlocker.state, .began, "手還壓著：擋住捲動、縮放")
        hand.fakePhase = .ended
        editor.palmBlocker.touchesEnded([hand], with: FakeEvent([hand]))
        XCTAssertFalse(editor.palmBlocker.holdingPalm)
    }

    /// 手指壓得用力會變扁一點（標記資料裡手指最大 62.6）：照樣是手指，頁面不動
    func testAFingerPressingHarderKeepsScrolling() {
        pencilLifted(0.5)
        editor.canvas.contentOffset = CGPoint(x: 0, y: 100)
        let finger = FakeTouch(type: .direct, radius: 41.7, location: CGPoint(x: 700, y: 700))
        editor.palmBlocker.touchesBegan([finger], with: FakeEvent([finger]))
        editor.canvas.contentOffset = CGPoint(x: 0, y: 300)
        finger.point = CGPoint(x: 700, y: 500)
        finger.radius = 62.6
        finger.fakePhase = .moved
        editor.palmBlocker.touchesMoved([finger], with: FakeEvent([finger]))
        XCTAssertFalse(editor.palmBlocker.holdingPalm)
        XCTAssertEqual(editor.canvas.contentOffset, CGPoint(x: 0, y: 300), "手指捲動的位置不能被拉回去")
        finger.fakePhase = .ended
        editor.palmBlocker.touchesEnded([finger], with: FakeEvent([finger]))
        XCTAssertEqual(editor.palmBlocker.state, .failed, "沒有手掌：不擋任何東西")
    }

    /// 關掉防誤觸：變大的觸碰也照樣捲動
    func testOffMeansAGrowingTouchStillScrolls() {
        EditorSettings.shared.palmRejection = "off"
        editor.canvas.contentOffset = CGPoint(x: 0, y: 100)
        let t = FakeTouch(type: .direct, radius: 52.1, location: CGPoint(x: 700, y: 700))
        editor.palmBlocker.touchesBegan([t], with: FakeEvent([t]))
        editor.canvas.contentOffset = CGPoint(x: 0, y: 200)
        t.radius = 93.9
        t.fakePhase = .moved
        editor.palmBlocker.touchesMoved([t], with: FakeEvent([t]))
        XCTAssertFalse(editor.palmBlocker.holdingPalm)
        XCTAssertEqual(editor.canvas.contentOffset, CGPoint(x: 0, y: 200))
        t.fakePhase = .ended
        editor.palmBlocker.touchesEnded([t], with: FakeEvent([t]))
    }

    /// 手勢標記資料裡半徑 41.7 以上的手指（剛寫完、在筆的左右、很久沒寫）：都要照樣捲動、縮放
    func testFingersInTheLabeledDataStillScroll() {
        let fingers: [(CGFloat, CFTimeInterval, CGPoint, Int)] = [
            (41.7, 14.0, CGPoint(x: 581, y: 50.5), 2),     // 右邊很遠，但已經 14 秒沒寫
            (41.7, 0.4, CGPoint(x: -244.5, y: 331), 2),    // 剛寫完，在筆的左邊
            (41.7, 2.6, CGPoint(x: -156, y: 349.5), 1),
            (41.7, 12.8, CGPoint(x: 121, y: 230.5), 2),
            (52.1, 58.7, CGPoint(x: 239.5, y: 171.5), 2),
            (41.7, 57.6, CGPoint(x: 497.5, y: -44), 1),
            (31.3, 0.5, CGPoint(x: 400, y: 100), 1),       // 手指常見的 31.3：右邊也照樣是手指
        ]
        let pen = CGPoint(x: 500, y: 600)
        for (r, since, d, together) in fingers {
            pencilLifted(since, at: pen)
            let finger = FakeTouch(type: .direct, radius: r, location: CGPoint(x: pen.x + d.x, y: pen.y + d.y))
            XCTAssertFalse(editor.isPalmTouch(finger, together: together), "筆離開 \(since) 秒、在筆尖 \(d)、半徑 \(r) 的手指被當成手掌")
        }
    }

}
