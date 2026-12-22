import UIKit
import SwiftUI

/// 多分頁容器：上方分頁列（含群組），下方是目前的筆記本。每個視窗一個，用那個視窗的分頁（store）
final class TabsViewController: UIViewController {
    var onExit: (() -> Void)?

    let store: TabStore
    private let tabBar = UIView()
    private let scroll = UIScrollView()
    private let stack = UIStackView()
    private let container = UIView()
    private var editors: [UUID: NotebookViewController] = [:]
    /// 拖曳排序時的插入位置提示
    private let dropMarker = UIView()
    private weak var dropHighlighted: UIView?
    /// 所在的視窗（視窗被關掉時 view.window 可能已經沒了）
    private weak var scene: UIWindowScene?

    init(store: TabStore = .shared) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        scene = view.window?.windowScene ?? scene
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(white: 0.92, alpha: 1)
        overrideUserInterfaceStyle = .light

        tabBar.translatesAutoresizingMaskIntoConstraints = false
        tabBar.backgroundColor = UIColor(white: 0.93, alpha: 1)
        container.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tabBar)
        view.addSubview(container)

        let library = UIButton(type: .system)
        library.setImage(UIImage(systemName: "chevron.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)), for: .normal)
        library.tintColor = .label
        library.accessibilityLabel = L("資料庫")
        library.translatesAutoresizingMaskIntoConstraints = false
        library.addAction(UIAction { [weak self] _ in self?.exitToLibrary() }, for: .touchUpInside)
        tabBar.addSubview(library)

        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsHorizontalScrollIndicator = false
        tabBar.addSubview(scroll)
        stack.axis = .horizontal
        stack.spacing = 4
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        // 整條分頁列接受拖曳：放在分頁左右邊緣＝排序，放在分頁中間＝組成群組
        scroll.addInteraction(UIDropInteraction(delegate: self))
        dropMarker.backgroundColor = .systemBlue
        dropMarker.layer.cornerRadius = 1.5
        dropMarker.isHidden = true

        // 安全區頂端也塗上分頁列的底色
        let topFill = UIView()
        topFill.translatesAutoresizingMaskIntoConstraints = false
        topFill.backgroundColor = tabBar.backgroundColor
        view.addSubview(topFill)

        NSLayoutConstraint.activate([
            topFill.topAnchor.constraint(equalTo: view.topAnchor),
            topFill.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topFill.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topFill.bottomAnchor.constraint(equalTo: tabBar.topAnchor),
            tabBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tabBar.heightAnchor.constraint(equalToConstant: 40),
            library.leadingAnchor.constraint(equalTo: tabBar.leadingAnchor, constant: 10),
            library.centerYAnchor.constraint(equalTo: tabBar.centerYAnchor),
            library.widthAnchor.constraint(equalToConstant: 36),
            scroll.leadingAnchor.constraint(equalTo: library.trailingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: tabBar.trailingAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: tabBar.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: tabBar.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            container.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            container.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        // 筆記本改名了（在編輯畫面改的，或在別的視窗的資料庫改的）：分頁上的名稱跟著改
        NotificationCenter.default.addObserver(forName: .notebookRenamed, object: nil, queue: .main) { [weak self] _ in
            self?.rebuildTabs()
        }

        // 筆記本開著的時候從別的 App 分享 PDF 進來：匯入後要切到那一本（之前只改了分頁資料，畫面沒跟著換）。
        // 只聽這個視窗的分頁：別的視窗打開的不關這裡的事
        NotificationCenter.default.addObserver(self, selector: #selector(notebookTabOpened(_:)), name: .notebookTabOpened, object: store)
        // 這個視窗被關掉：存檔、更新縮圖
        NotificationCenter.default.addObserver(self, selector: #selector(sceneDidDisconnect(_:)), name: UIScene.didDisconnectNotification, object: nil)

        store.prune(existing: Set(LibraryStore.shared.visibleNotebooks.map(\.id)))
        if ProcessInfo.processInfo.arguments.contains("-uiTestNewWindow") { addWindowTestHooks() }
        if let a = store.state.active {
            show(a)
        } else {
            exitToLibrary()
        }
    }

    /// UI 測試（多視窗）：這是哪個視窗、App 現在開了幾個視窗；按鈕關掉這個視窗
    private func addWindowTestHooks() {
        let info = UILabel()
        info.font = .systemFont(ofSize: 9)
        info.textColor = .secondaryLabel
        info.accessibilityIdentifier = "uiTestWindow"
        info.isAccessibilityElement = true
        let close = UIButton(type: .system)
        close.setTitle("close window", for: .normal)
        close.titleLabel?.font = .systemFont(ofSize: 9)
        close.accessibilityIdentifier = "uiTestCloseWindow"
        close.addAction(UIAction { [weak self] _ in
            guard let session = self?.view.window?.windowScene?.session else { return }
            UIApplication.shared.requestSceneSessionDestruction(session, options: nil, errorHandler: nil)
        }, for: .touchUpInside)
        let row = UIStackView(arrangedSubviews: [info, close])
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(row)
        NSLayoutConstraint.activate([
            row.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -8),
            row.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -4),
        ])
        let kind = store.windowID == TabStore.mainWindowID ? "main" : "other"
        let update = { [weak info] in
            info?.text = "\(kind) scenes=\(UIApplication.shared.connectedScenes.count)"
            info?.accessibilityLabel = info?.text
        }
        update()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak info] t in
            if info == nil { t.invalidate() } else { update() }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    // MARK: - 切換分頁

    @objc private func notebookTabOpened(_ note: Notification) {
        guard let id = note.userInfo?["id"] as? UUID else { return }
        show(id)
    }

    @objc private func sceneDidDisconnect(_ note: Notification) {
        guard let s = note.object as? UIScene, s === (view.window?.windowScene ?? scene) else { return }
        for e in editors.values { e.prepareForClose() }
    }

    /// 現在顯示的筆記本（載入的分頁都留在畫面裡，沒在看的藏起來）
    var shownNotebookID: UUID? { shownEditor?.session.id }

    var shownEditor: NotebookViewController? {
        children.compactMap { $0 as? NotebookViewController }.first { !$0.view.isHidden }
    }

    /// 編輯畫面拿出分頁容器（關閉、釋放的時候）
    private func detach(_ e: NotebookViewController) {
        guard e.parent != nil else { return }
        e.willMove(toParent: nil)
        e.view.removeFromSuperview()
        e.removeFromParent()
    }

    private func show(_ id: UUID) {
        guard let vc = editor(for: id) else {
            store.close(id)
            if let next = store.state.active { show(next) } else { exitToLibrary() }
            return
        }
        // 除錯紀錄：切分頁每一段花多久（回報過切分頁要等一秒）
        var t = CACurrentMediaTime()
        var laps: [String] = []
        func lap(_ name: String) {
            let now = CACurrentMediaTime()
            laps.append(String(format: "%@=%.0f", name, (now - t) * 1000))
            t = now
        }
        // 切走的分頁：存檔、藏起來。不拿出畫面：放回視窗要重建整個編輯畫面（PencilKit 的畫布、每一頁），
        // 每次切回來要多花 50～70ms
        for (other, e) in editors where other != id && e.parent != nil && !e.view.isHidden {
            e.saveAndRememberPage()
            lap("save")
            e.setShownAsTab(false)
            lap("hide")
        }
        if vc.parent == nil {
            addChild(vc)
            vc.view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(vc.view)
            NSLayoutConstraint.activate([
                vc.view.topAnchor.constraint(equalTo: container.topAnchor),
                vc.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                vc.view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                vc.view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])
            vc.didMove(toParent: self)
        }
        vc.setShownAsTab(true)
        container.bringSubviewToFront(vc.view)
        lap("attach")
        if let page = store.pendingPage.removeValue(forKey: id) { vc.jump(toPageID: page) }
        vc.didBecomeActiveTab()
        lap("activate")
        store.activate(id)
        // 所有視窗加起來只留最近看過的幾本在記憶體裡
        LoadedEditors.shared.touch(id, owner: self)
        lap("evict")
        rebuildTabs()
        lap("tabs+layout")
        DebugLog.add("tab switch ms: " + laps.joined(separator: " "))
    }

    private func editor(for id: UUID) -> NotebookViewController? {
        if let e = editors[id] { return e }
        guard let session = try? NotebookSession(id: id) else { return nil }
        let page = store.pendingPage.removeValue(forKey: id) ?? TabStore.lastPage(for: id)
        let vc = NotebookViewController(session: session, initialPageID: page) { [weak self] in
            self?.exitToLibrary()
        }
        editors[id] = vc
        return vc
    }

    /// 釋放這本的編輯畫面（先存檔），分頁留著：切回來再重新載入（LoadedEditors 決定）
    func unload(_ id: UUID) {
        guard let e = editors.removeValue(forKey: id) else { return }
        e.prepareForClose()
        detach(e)
    }

    /// 載入中的這本先存檔（別的視窗要複製、匯出它）
    func saveIfLoaded(_ id: UUID) {
        editors[id]?.saveNow()
    }

    func saveAllLoaded() {
        for e in editors.values { e.saveNow() }
    }

    /// 這本搬到別的視窗了（或移到垃圾桶）：存檔、關掉這裡的分頁（全部關完就回資料庫）
    func closeTabMovedAway(_ id: UUID) {
        closeTab(id)
    }

    /// 從別的視窗拖過來的分頁：搬到這個視窗（那邊先存檔、關掉分頁），切到這本
    func adoptTab(_ id: UUID) {
        guard !store.contains(id) else { return }
        WindowRegistry.shared.takeAway(id, besides: store.windowID)
        store.open(id, page: nil)
    }

    /// 「移到新視窗」：存檔、關掉這裡的分頁，在新視窗打開
    private func moveToNewWindow(_ id: UUID) {
        closeTab(id)
        WindowRegistry.shared.openNewWindow(id, nil, store.windowID)
    }

    private func closeTab(_ id: UUID) {
        if let e = editors.removeValue(forKey: id) {
            e.prepareForClose()
            detach(e)
        }
        LoadedEditors.shared.remove(id, owner: self)
        if let next = store.close(id) {
            show(next)
        } else {
            exitToLibrary()
        }
    }

    func exitToLibrary() {
        for e in editors.values { e.prepareForClose() }
        for e in editors.values { detach(e) }
        editors = [:]
        LoadedEditors.shared.removeAll(owner: self)
        onExit?()
    }

    // MARK: - 分頁列

    private func title(_ id: UUID) -> String {
        LibraryStore.shared.notebook(id)?.title ?? L("筆記本")
    }

    private func rebuildTabs() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        hideDropFeedback()
        let s = store.state
        var shownGroups = Set<UUID>()
        var activeChip: UIView?
        for tab in s.tabs {
            if let gid = tab.groupID, let g = store.group(gid) {
                if !shownGroups.contains(gid) {
                    shownGroups.insert(gid)
                    let count = s.tabs.filter { $0.groupID == gid }.count
                    let containsActive = s.tabs.contains { $0.groupID == gid && $0.notebookID == s.active }
                    let chip = groupChip(g, count: count, highlighted: containsActive && g.collapsed)
                    stack.addArrangedSubview(chip)
                    if containsActive && g.collapsed { activeChip = chip }
                }
                if g.collapsed { continue }
                let chip = tabChip(tab.notebookID, color: UIColor(hex: g.colorHex), active: tab.notebookID == s.active)
                stack.addArrangedSubview(chip)
                if tab.notebookID == s.active { activeChip = chip }
            } else {
                let chip = tabChip(tab.notebookID, color: nil, active: tab.notebookID == s.active)
                stack.addArrangedSubview(chip)
                if tab.notebookID == s.active { activeChip = chip }
            }
        }
        if let chip = activeChip {
            view.layoutIfNeeded()
            scroll.scrollRectToVisible(chip.frame.insetBy(dx: -40, dy: 0), animated: false)
        }
    }

    private func tabChip(_ id: UUID, color: UIColor?, active: Bool) -> UIView {
        var config = UIButton.Configuration.plain()
        config.title = title(id)
        config.titleLineBreakMode = .byTruncatingTail
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var a = attrs
            a.font = UIFont.systemFont(ofSize: 13, weight: active ? .semibold : .regular)
            return a
        }
        config.baseForegroundColor = active ? .label : .secondaryLabel
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 4)
        let titleButton = UIButton(configuration: config)
        if active { titleButton.accessibilityTraits.insert(.selected) }
        titleButton.addAction(UIAction { [weak self] _ in self?.show(id) }, for: .touchUpInside)
        titleButton.widthAnchor.constraint(lessThanOrEqualToConstant: 190).isActive = true

        let close = UIButton(type: .system)
        close.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .bold)), for: .normal)
        close.tintColor = .secondaryLabel
        close.accessibilityLabel = L("關閉分頁")
        close.widthAnchor.constraint(equalToConstant: 26).isActive = true
        close.addAction(UIAction { [weak self] _ in self?.closeTab(id) }, for: .touchUpInside)

        let chip = TabChip(arrangedSubviews: [titleButton, close])
        chip.notebookID = id
        // 長按出現選單；長按後拖曳：放到別的分頁左右邊緣＝排序，放到分頁或群組中間＝組成／加入群組
        chip.addInteraction(UIContextMenuInteraction(delegate: self))
        chip.addInteraction(UIDragInteraction(delegate: self))
        chip.axis = .horizontal
        chip.alignment = .center
        chip.spacing = 0
        chip.isLayoutMarginsRelativeArrangement = true
        chip.layoutMargins = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 4)
        chip.backgroundColor = active ? .white : UIColor(white: 0.88, alpha: 1)
        chip.layer.cornerRadius = 8
        chip.heightAnchor.constraint(equalToConstant: 32).isActive = true
        if let color {
            // 群組內的分頁：底下一條群組顏色
            let bar = UIView()
            bar.backgroundColor = color
            bar.translatesAutoresizingMaskIntoConstraints = false
            chip.addSubview(bar)
            NSLayoutConstraint.activate([
                bar.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: 6),
                bar.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -6),
                bar.bottomAnchor.constraint(equalTo: chip.bottomAnchor),
                bar.heightAnchor.constraint(equalToConstant: 3),
            ])
        }
        return chip
    }

    private func groupChip(_ g: TabGroup, count: Int, highlighted: Bool) -> UIView {
        var config = UIButton.Configuration.filled()
        config.title = "\(g.name)  \(count)"
        config.image = UIImage(systemName: g.collapsed ? "chevron.right" : "chevron.down",
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .bold))
        config.imagePlacement = .trailing
        config.imagePadding = 6
        config.baseBackgroundColor = UIColor(hex: g.colorHex).withAlphaComponent(highlighted ? 1 : 0.85)
        config.baseForegroundColor = .white
        config.cornerStyle = .medium
        config.titleLineBreakMode = .byTruncatingTail
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var a = attrs
            a.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
            return a
        }
        config.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        let b = UIButton(configuration: config)
        b.widthAnchor.constraint(lessThanOrEqualToConstant: 200).isActive = true
        b.addAction(UIAction { [weak self] _ in
            self?.store.toggleCollapsed(g.id)
            self?.rebuildTabs()
        }, for: .touchUpInside)
        let wrap = TabChip(arrangedSubviews: [b])
        wrap.groupID = g.id
        wrap.layer.cornerRadius = 8
        wrap.addInteraction(UIContextMenuInteraction(delegate: self))
        return wrap
    }

    // MARK: - 選單（長按）

    private func tabMenu(_ id: UUID) -> UIMenu {
        let tab = store.state.tabs.first { $0.notebookID == id }
        var groupItems: [UIMenuElement] = store.state.groups.filter { $0.id != tab?.groupID }.map { g in
            UIAction(title: g.name, image: UIImage(systemName: "circle.fill")?.withTintColor(UIColor(hex: g.colorHex), renderingMode: .alwaysOriginal)) { [weak self] _ in
                self?.store.move(id, to: g.id)
                self?.rebuildTabs()
            }
        }
        groupItems.append(UIAction(title: L("新增群組…"), image: UIImage(systemName: "plus")) { [weak self] _ in
            self?.promptNewGroup(with: id)
        })
        var items: [UIMenuElement] = [UIMenu(title: L("加入群組"), image: UIImage(systemName: "folder.badge.plus"), children: groupItems)]
        if tab?.groupID != nil {
            items.append(UIAction(title: L("移出群組"), image: UIImage(systemName: "folder.badge.minus")) { [weak self] _ in
                self?.store.move(id, to: nil)
                self?.rebuildTabs()
            })
        }
        if UIApplication.shared.supportsMultipleScenes {
            items.append(UIAction(title: L("移到新視窗"), image: UIImage(systemName: "macwindow.badge.plus")) { [weak self] _ in
                self?.moveToNewWindow(id)
            })
        }
        items.append(UIAction(title: L("關閉其他分頁"), image: UIImage(systemName: "xmark.square")) { [weak self] _ in
            guard let self else { return }
            for (other, e) in self.editors where other != id {
                e.prepareForClose()
                self.detach(e)
                self.editors[other] = nil
                LoadedEditors.shared.remove(other, owner: self)
            }
            self.store.closeOthers(than: id)
            self.show(id)
        })
        items.append(UIAction(title: L("關閉分頁"), image: UIImage(systemName: "xmark"), attributes: .destructive) { [weak self] _ in
            self?.closeTab(id)
        })
        return UIMenu(title: title(id), children: items)
    }

    private func groupMenu(_ g: TabGroup) -> UIMenu {
        let colors = TabStore.groupColors.map { hex in
            UIAction(title: " ", image: UIImage(systemName: "circle.fill")?.withTintColor(UIColor(hex: hex), renderingMode: .alwaysOriginal)) { [weak self] _ in
                self?.store.recolorGroup(g.id, hex: hex)
                self?.rebuildTabs()
            }
        }
        return UIMenu(title: g.name, children: [
            UIAction(title: L("重新命名…"), image: UIImage(systemName: "pencil")) { [weak self] _ in self?.promptRename(g) },
            UIMenu(title: L("顏色"), image: UIImage(systemName: "paintpalette"), options: .displayInline, children: [UIMenu(options: .displayInline, children: colors)]),
            UIAction(title: L("解散群組（保留分頁）"), image: UIImage(systemName: "rectangle.stack.badge.minus")) { [weak self] _ in
                self?.store.ungroup(g.id)
                self?.rebuildTabs()
            },
            UIAction(title: L("關閉群組內所有分頁"), image: UIImage(systemName: "xmark"), attributes: .destructive) { [weak self] _ in
                guard let self else { return }
                let ids = self.store.state.tabs.filter { $0.groupID == g.id }.map(\.notebookID)
                for id in ids {
                    if let e = self.editors.removeValue(forKey: id) {
                        e.prepareForClose()
                        self.detach(e)
                    }
                    LoadedEditors.shared.remove(id, owner: self)
                }
                self.store.closeGroup(g.id)
                if let a = self.store.state.active { self.show(a) } else { self.exitToLibrary() }
            },
        ])
    }

    private func promptNewGroup(with tab: UUID) {
        let a = UIAlertController(title: L("新增群組"), message: nil, preferredStyle: .alert)
        a.addTextField { tf in tf.placeholder = L("群組名稱（例如：電子學）") }
        a.addAction(UIAlertAction(title: L("取消"), style: .cancel))
        a.addAction(UIAlertAction(title: L("建立"), style: .default) { [weak self, weak a] _ in
            self?.store.createGroup(name: a?.textFields?.first?.text ?? "", with: tab)
            self?.rebuildTabs()
        })
        present(a, animated: true)
    }

    private func promptRename(_ g: TabGroup) {
        let a = UIAlertController(title: L("重新命名群組"), message: nil, preferredStyle: .alert)
        a.addTextField { tf in tf.text = g.name }
        a.addAction(UIAlertAction(title: L("取消"), style: .cancel))
        a.addAction(UIAlertAction(title: L("確定"), style: .default) { [weak self, weak a] _ in
            self?.store.renameGroup(g.id, to: a?.textFields?.first?.text ?? "")
            self?.rebuildTabs()
        })
        present(a, animated: true)
    }
}

/// 分頁列上的一格（分頁或群組）
final class TabChip: UIStackView {
    var notebookID: UUID?
    var groupID: UUID?
}

// MARK: - 長按選單、拖曳分頁組成群組

extension TabsViewController: UIContextMenuInteractionDelegate, UIDragInteractionDelegate, UIDropInteractionDelegate {
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let chip = interaction.view as? TabChip else { return nil }
        if let id = chip.notebookID {
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in self?.tabMenu(id) }
        }
        if let gid = chip.groupID, let g = store.group(gid) {
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in self?.groupMenu(g) }
        }
        return nil
    }

    func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem] {
        guard let chip = interaction.view as? TabChip, let id = chip.notebookID else { return [] }
        let provider = NSItemProvider(object: id.uuidString as NSString)
        // 拖到畫面邊緣放開：開新視窗打開這本（iPad 多視窗）
        if UIApplication.shared.supportsMultipleScenes {
            provider.registerObject(OpenNotebookActivity.make(id, page: nil), visibility: .all)
        }
        let item = UIDragItem(itemProvider: provider)
        item.localObject = id
        return [item]
    }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        session.localDragSession != nil
    }

    /// 放開時會怎樣：加入群組、插到某個分頁前後、或沒有變化
    private enum TabDrop {
        case join(TabChip)
        case insert(anchor: UUID?, after: Bool, markerX: CGFloat)
        case none
    }

    private func dropPlan(_ session: UIDropSession) -> TabDrop {
        guard let dragged = session.localDragSession?.items.first?.localObject as? UUID else { return .none }
        let chips = stack.arrangedSubviews.compactMap { $0 as? TabChip }
        guard let first = chips.first, let last = chips.last else { return .none }
        let x = session.location(in: stack).x
        let half = stack.spacing / 2
        if x > last.frame.maxX + half { return .insert(anchor: nil, after: false, markerX: last.frame.maxX + half) }
        guard let chip = chips.first(where: { x >= $0.frame.minX - half && x <= $0.frame.maxX + half }) ?? (x < first.frame.minX ? first : nil)
        else { return .none }
        if chip.notebookID == dragged { return .none }
        let f = (x - chip.frame.minX) / max(chip.frame.width, 1)
        let before = chip.frame.minX - half, after = chip.frame.maxX + half
        if let id = chip.notebookID {
            if f < 0.3 { return .insert(anchor: id, after: false, markerX: before) }
            if f > 0.7 { return .insert(anchor: id, after: true, markerX: after) }
            return .join(chip)
        }
        if let gid = chip.groupID, let g = store.group(gid) {
            let ids = store.state.tabs.filter { $0.groupID == gid }.map(\.notebookID)
            if f < 0.3, let firstID = ids.first { return .insert(anchor: firstID, after: false, markerX: before) }
            // 收合的群組：右邊緣放到整個群組後面；展開的群組右邊緊接著群組裡的分頁，所以算加入
            if g.collapsed, f > 0.7, let lastID = ids.last { return .insert(anchor: lastID, after: true, markerX: after) }
            return .join(chip)
        }
        return .none
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
        autoScrollTabs(session)
        hideDropFeedback()
        switch dropPlan(session) {
        case let .join(chip):
            chip.layer.borderWidth = 2
            chip.layer.borderColor = UIColor.systemBlue.cgColor
            dropHighlighted = chip
        case let .insert(_, _, x):
            if dropMarker.superview !== stack { stack.addSubview(dropMarker) }
            dropMarker.frame = CGRect(x: x - 1.5, y: (stack.bounds.height - 28) / 2, width: 3, height: 28)
            dropMarker.isHidden = false
        case .none:
            return UIDropProposal(operation: .cancel)
        }
        return UIDropProposal(operation: .move)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: UIDropSession) {
        hideDropFeedback()
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: UIDropSession) {
        hideDropFeedback()
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
        guard let dragged = session.localDragSession?.items.first?.localObject as? UUID else { return }
        let plan = dropPlan(session)
        if case .none = plan { return }
        // 從別的視窗的分頁列拖過來的：先搬到這個視窗，再放到放開的位置
        adoptTab(dragged)
        switch plan {
        case let .join(chip):
            if let gid = chip.groupID {
                // 拖到群組上 → 加入群組
                store.move(dragged, to: gid)
            } else if let target = chip.notebookID {
                if let gid = store.state.tabs.first(where: { $0.notebookID == target })?.groupID {
                    store.move(dragged, to: gid)
                } else {
                    // 拖到另一個分頁中間 → 兩個組成新群組
                    let g = store.createGroup(name: "", with: target)
                    store.move(dragged, to: g.id)
                }
            }
        case let .insert(anchor, after, _):
            store.reorder(dragged, next: anchor, after: after)
        case .none:
            return
        }
        rebuildTabs()
    }

    private func hideDropFeedback() {
        dropHighlighted?.layer.borderWidth = 0
        dropHighlighted = nil
        dropMarker.isHidden = true
    }

    /// 拖到分頁列左右兩端時自動捲動，才能排到畫面外的位置
    private func autoScrollTabs(_ session: UIDropSession) {
        let x = session.location(in: scroll).x - scroll.contentOffset.x
        let maxX = max(0, scroll.contentSize.width - scroll.bounds.width)
        var off = scroll.contentOffset.x
        if x < 36 { off -= 12 } else if x > scroll.bounds.width - 36 { off += 12 }
        off = min(max(off, 0), maxX)
        if off != scroll.contentOffset.x { scroll.contentOffset.x = off }
    }
}

struct TabsHost: UIViewControllerRepresentable {
    let window: AppWindow
    let onExit: () -> Void

    func makeUIViewController(context: Context) -> TabsViewController {
        let vc = TabsViewController(store: window.tabs)
        vc.onExit = onExit
        window.tabsController = vc
        return vc
    }

    func updateUIViewController(_ vc: TabsViewController, context: Context) {}
}
