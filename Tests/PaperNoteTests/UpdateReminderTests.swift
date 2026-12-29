import XCTest
@testable import PaperNote

@MainActor
final class UpdateReminderTests: XCTestCase {
    private func listing(_ version: String, minimum: String = "18.0") throws -> UpdateReminder.Listing {
        // App Store 查詢回傳的樣子（還有很多用不到的欄位）
        let json = #"{"resultCount":1,"results":[{"wrapperType":"software","trackName":"PaperNote","minimumOsVersion":"\#(minimum)","#
            + #""version":"\#(version)","trackViewUrl":"https://apps.apple.com/tw/app/papernote/id1?uo=4","price":0.0}]}"#
        return try XCTUnwrap(UpdateReminder.Listing(Data(json.utf8)))
    }

    func testOnlyNewerVersionsAreOffered() throws {
        let release = try XCTUnwrap(listing("1.1.0").release(newerThan: "1.0.3", on: "18.2"))
        XCTAssertEqual(release.version, "1.1.0")
        XCTAssertEqual(release.page.absoluteString, "https://apps.apple.com/tw/app/papernote/id1?uo=4")
        XCTAssertNil(try listing("1.0.3").release(newerThan: "1.0.3", on: "18.2"), "已經是最新的")
        XCTAssertNil(try listing("1.0.3").release(newerThan: "1.0.4", on: "18.2"), "TestFlight 的比 App Store 新")
        XCTAssertNil(try listing("1.1.0", minimum: "26.0").release(newerThan: "1.0.3", on: "18.2"), "這台 iPad 裝不了的不要提醒")
    }

    func testVersionsAreComparedAsNumbers() {
        XCTAssertTrue(UpdateReminder.isVersion("1.0.10", newerThan: "1.0.9"))
        XCTAssertTrue(UpdateReminder.isVersion("2", newerThan: "1.9.9"))
        XCTAssertTrue(UpdateReminder.isVersion("1.0.3.1", newerThan: "1.0.3"))
        XCTAssertFalse(UpdateReminder.isVersion("1.1", newerThan: "1.1.0"))
        XCTAssertFalse(UpdateReminder.isVersion("1.0.9", newerThan: "1.0.10"))
    }

    /// 還沒上架、回傳的不是預期的東西：什麼都不做
    func testUnusableAnswersAreIgnored() {
        for answer in [#"{"resultCount":0,"results":[]}"#, #"{"errorMessage":"Invalid value(s) for key(s): [country]"}"#, "<html></html>", ""] {
            XCTAssertNil(UpdateReminder.Listing(Data(answer.utf8)), answer)
        }
    }

    func testRemindsAtMostOnceADay() throws {
        let suite = "UpdateReminderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let now = Date()
        XCTAssertTrue(UpdateReminder.isDue(defaults, now: now))
        defaults.set(now.timeIntervalSince1970, forKey: UpdateReminder.remindedKey)
        XCTAssertFalse(UpdateReminder.isDue(defaults, now: now.addingTimeInterval(23 * 3600)))
        XCTAssertTrue(UpdateReminder.isDue(defaults, now: now.addingTimeInterval(24 * 3600)))
    }

    func testAlert() throws {
        let page = try XCTUnwrap(URL(string: "https://apps.apple.com/app/id1"))
        let alert = UpdateReminder.alert(for: UpdateReminder.Release(version: "1.1.0", page: page))
        XCTAssertEqual(alert.title, "有新版本")
        XCTAssertEqual(alert.message, "PaperNote 1.1.0 已經在 App Store 上架。")
        XCTAssertEqual(alert.actions.map(\.title), ["稍後", "前往更新"])
        XCTAssertEqual(alert.preferredAction?.title, "前往更新")
    }
}
