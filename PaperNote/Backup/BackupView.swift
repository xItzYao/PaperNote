import SwiftUI

/// 雲端備份設定：每家雲端一個區塊，可以只連結一家，也可以一起
struct BackupView: View {
    @ObservedObject private var center: BackupCenter
    @Environment(\.dismiss) private var dismiss
    @State private var clientID = UserDefaults.standard.string(forKey: "google.clientID") ?? ""
    @State private var autoBackup: Bool
    @State private var connecting = false
    @State private var message: String?
    @State private var restoring: BackupManager?
    @State private var disconnecting: BackupManager?

    init(center: BackupCenter = .shared) {
        self.center = center
        _autoBackup = State(initialValue: center.autoBackup)
    }

    var body: some View {
        NavigationStack {
            Form {
                ForEach(center.backups) { section($0) }

                Section {
                    Toggle(L("自動備份"), isOn: $autoBackup)
                        .onChange(of: autoBackup) { _, v in center.autoBackup = v }
                } footer: {
                    Text(L("每 10 分鐘，以及關閉筆記本後，自動備份到上面連結的雲端（可以只連結一個，也可以一起）的「\(BackupManager.rootFolderName)」資料夾。備份的是原始檔，筆跡、PDF、表格、螢光標示還原後都能繼續編輯；只會上傳有變動的檔案。在 App 裡永久刪除的筆記本，雲端的備份會移到那個雲端的垃圾桶。"))
                }

                if GoogleAuth.builtInClientID.isEmpty {
                    Section {
                        TextField("xxxx.apps.googleusercontent.com", text: $clientID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.footnote.monospaced())
                            .onChange(of: clientID) { _, v in
                                UserDefaults.standard.set(v.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "google.clientID")
                            }
                    } header: {
                        Text(L("OAuth 用戶端 ID"))
                    } footer: {
                        Text(L("在 Google Cloud 建立「iOS」類型的 OAuth 用戶端後，把用戶端 ID 貼在這裡。"))
                    }
                }
            }
            .navigationTitle(L("雲端備份"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L("完成")) { dismiss() } }
            }
            .confirmationDialog(L("從 \(restoring?.cloud.name ?? "") 還原？"), isPresented: shown($restoring), titleVisibility: .visible,
                                presenting: restoring) { b in
                Button(L("還原")) { restore(b) }
                Button(L("取消"), role: .cancel) {}
            } message: { _ in
                Text(L("只會加入本機沒有的筆記本，不會覆蓋或刪除本機現有的筆記本。垃圾桶裡的項目還原後還在垃圾桶，永久刪除的不會還原。"))
            }
            .confirmationDialog(L("中斷與 \(disconnecting?.cloud.name ?? "") 的連結？"), isPresented: shown($disconnecting), titleVisibility: .visible,
                                presenting: disconnecting) { b in
                Button(L("中斷連結"), role: .destructive) { b.disconnect() }
                Button(L("取消"), role: .cancel) {}
            } message: { _ in
                Text(L("雲端已經備份的檔案會保留。"))
            }
            .alert(L("雲端備份"), isPresented: shown($message)) {
                Button(L("好"), role: .cancel) {}
            } message: {
                Text(message ?? "")
            }
        }
    }

    private func shown<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    private func section(_ b: BackupManager) -> some View {
        Section {
            if b.cloud.isConnected {
                Label(L("已連結"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                LabeledContent(L("上次備份"), value: b.lastBackup?.formatted(date: .abbreviated, time: .shortened) ?? L("尚未備份"))
                if b.isRunning || !b.status.isEmpty {
                    HStack(spacing: 10) {
                        if b.isRunning { ProgressView() }
                        Text(b.status).foregroundStyle(.secondary)
                    }
                }
                if let e = b.lastError { Text(e).font(.footnote).foregroundStyle(.red) }
                Button { b.backupNow() } label: { Label(L("立即備份"), systemImage: "icloud.and.arrow.up") }
                    .disabled(b.isRunning || center.isRestoring)
                Button { restoring = b } label: { Label(L("從 \(b.cloud.name) 還原…"), systemImage: "icloud.and.arrow.down") }
                    .disabled(center.isBusy)
                Button(role: .destructive) { disconnecting = b } label: { Label(L("中斷連結"), systemImage: "link.badge.plus") }
            } else {
                Button { connect(b) } label: { Label(L("連結 \(b.cloud.name)"), systemImage: "link") }
                    .disabled(connecting)
            }
        } header: {
            Text(b.cloud.name).textCase(nil)
        } footer: {
            if let note = b.cloud.note { Text(note) }
        }
    }

    private func connect(_ b: BackupManager) {
        connecting = true
        Task { @MainActor in
            do {
                try await b.connect()
            } catch {
                message = error.localizedDescription
            }
            connecting = false
        }
    }

    private func restore(_ b: BackupManager) {
        Task { @MainActor in
            do {
                let r = try await b.restore()
                if r.notebooks == 0 {
                    message = L("本機已經有全部的筆記本。")
                } else if r.trashed == 0 {
                    message = L("已還原 \(r.notebooks) 本筆記本。")
                } else {
                    message = L("已還原 \(r.notebooks) 本筆記本，其中 \(r.trashed) 本在垃圾桶裡。")
                }
            } catch {
                message = L("還原失敗：\(error.localizedDescription)")
            }
        }
    }
}
