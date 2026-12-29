import SwiftUI
import UIKit

/// 編輯紙張模板：和筆記本同一個編輯畫面（筆、文字框、表格、圖片都能用），只有一頁，上面多一列「取消／完成」。
/// 按完成才存成自己的紙張（見 PaperStore.save）
final class PaperTemplateEditorController: UIViewController {
    let editor: NotebookViewController
    private let draft: PaperDraft
    private let store: PaperStore
    /// 完成：存好的紙張；取消、或內建的紙張什麼都沒畫：nil
    private let onFinish: (CustomPaper?) -> Void

    init(draft: PaperDraft, store: PaperStore = .shared, onFinish: @escaping (CustomPaper?) -> Void) {
        self.draft = draft
        self.store = store
        self.onFinish = onFinish
        let editor = NotebookViewController(session: draft.session, initialPageID: nil, onClose: {})
        editor.editsPaperTemplate = true
        self.editor = editor
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .light
        isModalInPresentation = true
        editor.navigationItem.title = L("編輯紙張「\(draft.title)」")
        editor.navigationItem.leftBarButtonItem = UIBarButtonItem(title: L("取消"), primaryAction: UIAction { [weak self] _ in self?.cancelTapped() })
        let done = UIBarButtonItem(title: L("完成"), primaryAction: UIAction { [weak self] _ in self?.doneTapped() })
        done.style = .done
        editor.navigationItem.rightBarButtonItem = done
        let nav = UINavigationController(rootViewController: editor)
        let look = UINavigationBarAppearance()
        look.configureWithOpaqueBackground()
        nav.navigationBar.standardAppearance = look
        nav.navigationBar.scrollEdgeAppearance = look
        addChild(nav)
        nav.view.frame = view.bounds
        nav.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(nav.view)
        nav.didMove(toParent: self)
    }

    /// 畫布上的筆跡、打到一半的文字先存進 draft
    private func commit() {
        editor.endTextEditing()
        editor.saveNow()
    }

    func doneTapped() {
        commit()
        do {
            onFinish(try store.save(draft))
        } catch {
            // 沒存成功（例如空間不夠）：留在這裡，畫的東西還在
            let a = UIAlertController(title: L("沒有存成功"), message: error.localizedDescription, preferredStyle: .alert)
            a.addAction(UIAlertAction(title: L("好"), style: .cancel))
            present(a, animated: true)
        }
    }

    func cancelTapped() {
        commit()
        guard draft.isChanged else { return discard() }
        let a = UIAlertController(title: L("不儲存這次的修改？"), message: nil, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: L("繼續編輯"), style: .cancel))
        a.addAction(UIAlertAction(title: L("不儲存"), style: .destructive) { [weak self] _ in self?.discard() })
        present(a, animated: true)
    }

    private func discard() {
        draft.discard()
        onFinish(nil)
    }
}

/// 選紙張的小視窗（SwiftUI）用的外殼
struct PaperTemplateEditor: UIViewControllerRepresentable {
    let draft: PaperDraft
    let onFinish: (CustomPaper?) -> Void

    func makeUIViewController(context: Context) -> PaperTemplateEditorController {
        PaperTemplateEditorController(draft: draft, onFinish: onFinish)
    }

    func updateUIViewController(_ controller: PaperTemplateEditorController, context: Context) {}
}
