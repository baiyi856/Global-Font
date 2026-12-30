import SwiftUI

struct ContentView: View {
    @StateObject private var store = FontPackageStore()
    @StateObject private var model = FontAppModel(manager: .shared)

    @State private var importDestination: FontImportDestination?
    @State private var detailPackage: FontPackage?
    @State private var packageToRename: FontPackage?
    @State private var renameDraft = ""
    @State private var preview: FontPreviewRequest?
    @State private var showRespringConfirmation = false
    @State private var showRestoreConfirmation = false
    @State private var showAbout = false
    @State private var packageToDelete: FontPackage?

    var body: some View {
        ZStack {
            FontTheme.background.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    FontHomeHeader { importDestination = .newPackage }
                    FontActivationCard(model: model)
                    FontPackageSection(
                        store: store,
                        importAction: { importDestination = .newPackage },
                        addFiles: { importDestination = .existing($0.id) },
                        showPreview: { preview = $0 },
                        showDetails: { detailPackage = $0 },
                        rename: { package in
                            renameDraft = package.name
                            packageToRename = package
                        },
                        delete: { packageToDelete = $0 }
                    )
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
            }
            .scrollIndicators(.hidden)

            if model.isBusy && model.activationState != .activating {
                FontOperationOverlay(model: model)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            FontActionDock(
                isBusy: model.isBusy,
                hasSelection: store.selectedPackage != nil,
                apply: applySelectedPackage,
                restore: { showRestoreConfirmation = true },
                respring: { showRespringConfirmation = true },
                about: { showAbout = true }
            )
            .accessibilityHidden(preview != nil)
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .accessibilityHidden(preview != nil)
        .overlay { FontPreviewOverlay(request: $preview, store: store) }
        .tint(FontTheme.accent)
        .task { model.prepare() }
        .fontDocumentPicker(destination: $importDestination, store: store, handleExternalOpenURL: true)
        .sheet(item: $detailPackage) { package in
            FontPackageDetails(packageID: package.id, store: store)
                .presentationDetents([.fraction(0.8)])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showAbout) {
            FontAboutSheet()
                .presentationDetents([.fraction(0.75), .large])
                .presentationDragIndicator(.visible)
        }
        .alert(
            "重命名字体",
            isPresented: Binding(
                get: { packageToRename != nil },
                set: { if !$0 { packageToRename = nil } }
            ),
            presenting: packageToRename
        ) { package in
            TextField("字体包名称", text: $renameDraft)
                .submitLabel(.done)
            Button("取消", role: .cancel) {}
            Button("保存") {
                let name = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, name != package.name else { return }
                rename(package, to: name)
            }
            .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert("注销设备", isPresented: $showRespringConfirmation) {
            Button("注销设备") { model.respring() }
            Button("取消", role: .cancel) { }
        } message: {
            Text("注销后新字体才会生效。确定继续吗？")
        }
        .alert("还原字体", isPresented: $showRestoreConfirmation) {
            Button("还原字体") { model.restoreOriginalFonts() }
            Button("取消", role: .cancel) { }
        } message: {
            let count = FontBackupStore.backupCount
            Text(count == 0
                 ? "还没有原机字体备份。应用字体时会自动备份。"
                 : "将把已备份的 \(count) 个原机字体写回系统。确定继续吗？")
        }
        .alert(
            "删除字体",
            isPresented: Binding(
                get: { packageToDelete != nil },
                set: { if !$0 { packageToDelete = nil } }
            ),
            presenting: packageToDelete
        ) { package in
            Button("删除", role: .destructive) { delete(package) }
            Button("取消", role: .cancel) { packageToDelete = nil }
        } message: { package in
            Text("「\(package.name)」将被删除。")
        }
        .alert(item: $model.notice) { notice in
            if notice.offersRespring {
                return Alert(
                    title: Text(notice.title),
                    message: Text(notice.message),
                    primaryButton: .default(Text("注销设备"), action: model.respring),
                    secondaryButton: .cancel(Text("稍后"))
                )
            }
            if notice.title == "激活失败" {
                return Alert(
                    title: Text(notice.title),
                    message: Text(notice.message),
                    dismissButton: .default(Text("重试"), action: model.activate)
                )
            }
            return Alert(
                title: Text(notice.title),
                message: Text(notice.message),
                dismissButton: .default(Text("完成"))
            )
        }
    }

    private func applySelectedPackage() {
        do {
            guard let package = try store.refreshSelectedPackage() else { return }
            model.apply(package, from: store)
        } catch {
            showError("无法读取字体包", error)
        }
    }

    private func showError(_ title: String, _ error: Error) {
        model.notice = FontAppNotice(title: title, message: error.localizedDescription, offersRespring: false)
    }

    private func rename(_ package: FontPackage, to name: String) {
        do {
            try store.rename(package, to: name)
        } catch {
            showError("无法重命名", error)
        }
    }

    private func delete(_ package: FontPackage) {
        do {
            try store.delete(package)
        } catch {
            showError("删除失败", error)
        }
        packageToDelete = nil
    }
}

#Preview { ContentView() }
