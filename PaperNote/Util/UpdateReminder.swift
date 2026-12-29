import UIKit

/// App Store 有新版時提醒更新。向 Apple 的公開查詢問最新的版本（只送出 App 的識別碼和地區），
/// 問不到（沒網路、還沒上架）就什麼都不做
enum UpdateReminder {
    struct Release: Equatable {
        let version: String
        let page: URL
    }

    static let remindedKey = "update.remindedAt"

    /// App 啟動時呼叫一次：現在看一次（now），之後每次從背景回來再看。按了「稍後」，隔天才會再提醒
    @MainActor static func start(now: Bool) {
        guard !ReviewPrompt.isTestRun else { return }
        if now { Task { await check() } }
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            Task { await check() }
        }
    }

    @MainActor private static func check() async {
        guard isDue() else { return }
        // 等畫面出來
        try? await Task.sleep(for: .seconds(2))
        guard let release = await latest(system: UIDevice.current.systemVersion) else { return }
        remind(release)
    }

    static func isDue(_ defaults: UserDefaults = .standard, now: Date = Date()) -> Bool {
        now.timeIntervalSince1970 - defaults.double(forKey: remindedKey) >= 24 * 60 * 60
    }

    private static func latest(system: String) async -> Release? {
        guard let app = Bundle.main.bundleIdentifier,
              let installed = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String else { return nil }
        // 先查這台 iPad 的地區，那裡沒上架再查美國
        for country in [Locale.current.region?.identifier, "US"].compactMap({ $0 }) {
            var url = URLComponents(string: "https://itunes.apple.com/lookup")!
            url.queryItems = [URLQueryItem(name: "bundleId", value: app), URLQueryItem(name: "country", value: country)]
            let request = URLRequest(url: url.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            guard let (data, _) = try? await URLSession.shared.data(for: request), let found = Listing(data) else { continue }
            return found.release(newerThan: installed, on: system)
        }
        return nil
    }

    /// App Store 上的那一版
    struct Listing: Equatable {
        let version: String
        let page: URL
        let minimumSystem: String

        init?(_ json: Data) {
            struct Answer: Decodable {
                struct App: Decodable { let version: String; let trackViewUrl: URL; let minimumOsVersion: String? }
                let results: [App]
            }
            guard let app = (try? JSONDecoder().decode(Answer.self, from: json))?.results.first else { return nil }
            version = app.version
            page = app.trackViewUrl
            minimumSystem = app.minimumOsVersion ?? "0"
        }

        /// 比裝著的新，而且這台 iPad 裝得了
        func release(newerThan installed: String, on system: String) -> Release? {
            isVersion(version, newerThan: installed) && !isVersion(minimumSystem, newerThan: system) ? Release(version: version, page: page) : nil
        }
    }

    /// 一段一段比數字：1.0.10 比 1.0.9 新，1.1 和 1.1.0 一樣
    static func isVersion(_ a: String, newerThan b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    @MainActor static func alert(for release: Release) -> UIAlertController {
        let a = UIAlertController(title: L("有新版本"), message: L("PaperNote \(release.version) 已經在 App Store 上架。"), preferredStyle: .alert)
        a.addAction(UIAlertAction(title: L("稍後"), style: .cancel))
        let update = UIAlertAction(title: L("前往更新"), style: .default) { _ in UIApplication.shared.open(release.page) }
        a.addAction(update)
        a.preferredAction = update
        return a
    }

    /// 在使用中的視窗最上面跳出來。正在跳別的視窗就不打斷，下次再提醒
    @MainActor private static func remind(_ release: Release) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard var top = scenes.first(where: { $0.activationState == .foregroundActive })?.keyWindow?.rootViewController else { return }
        while let next = top.presentedViewController, next.modalPresentationStyle == .fullScreen || next.modalPresentationStyle == .overFullScreen {
            top = next
        }
        guard top.presentedViewController == nil, !top.isBeingDismissed else { return }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: remindedKey)
        top.present(alert(for: release), animated: true)
    }
}
