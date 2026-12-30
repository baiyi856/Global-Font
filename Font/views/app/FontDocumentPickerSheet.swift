import SwiftUI
import UIKit

enum FontImportDestination: Identifiable, Equatable {
    case newPackage
    case existing(UUID)

    var id: String {
        switch self {
        case .newPackage: return "new"
        case .existing(let id): return id.uuidString
        }
    }
}

private struct FontImportModifier: ViewModifier {
    @Binding var destination: FontImportDestination?
    let store: FontPackageStore
    let handleExternalOpenURL: Bool
    @State private var importing = false
    @State private var pendingImport: FontPackageStorage.ImportPlan?
    @State private var packageName = ""
    @State private var notice: String?

    func body(content: Content) -> some View {
        content
            .disabled(importing)
            .interactiveDismissDisabled(importing)
            .overlay { if importing { FontImportOverlay() } }
            .onChange(of: destination) { target in
                guard let target else { return }
                destination = nil
                presentPicker(for: target)
            }
            .onOpenURL { url in
                guard handleExternalOpenURL, url.isFileURL, !importing else { return }
                let ext = url.pathExtension.lowercased()
                guard ["ttf", "ttc", "otf"].contains(ext) else {
                    notice = "“\(url.lastPathComponent)”格式不支持，请选择 TTF、TTC 或 OTF 文件。"
                    return
                }
                do {
                    let staged = try FontDocumentPicker.stageFileURL(url)
                    handlePickedURLs([staged], for: .newPackage)
                } catch {
                    notice = error.localizedDescription
                }
            }
            .alert("保存字体包", isPresented: Binding(
                get: { pendingImport != nil },
                set: { if !$0 { cancelPendingImport() } }
            ), presenting: pendingImport) { plan in
                TextField("字体包名称", text: $packageName)
                Button("取消", role: .cancel) {
                    FontDocumentPicker.cleanupStagedURLs(plan.urls)
                }
                Button("导入") {
                    let name = packageName
                    pendingImport = nil
                    performImport(cleanup: plan.urls) {
                        try await store.importFiles(plan, named: name)
                    }
                }
            } message: { plan in
                Text("已选择 \(plan.urls.count) 个字体文件")
            }
            .alert("导入字体", isPresented: Binding(
                get: { notice != nil }, set: { if !$0 { notice = nil } }
            )) {
                Button("好", role: .cancel) { }
            } message: {
                Text(notice ?? "")
            }
    }

    private func presentPicker(for target: FontImportDestination) {
        FontDocumentPicker.present(multiple: true) { urls, error in
            if let error {
                notice = error.localizedDescription
            } else if !urls.isEmpty && !importing {
                handlePickedURLs(urls, for: target)
            }
        }
    }

    private func handlePickedURLs(_ urls: [URL], for target: FontImportDestination) {
        performImport {
            var keepStaged = false
            defer {
                if !keepStaged {
                    FontDocumentPicker.cleanupStagedURLs(urls)
                }
            }
            switch target {
            case .newPackage:
                let plan = try await store.prepareImport(urls)
                if plan.isSinglePackage {
                    packageName = plan.suggestedName
                    pendingImport = plan
                    keepStaged = true
                } else {
                    try await store.importFiles(plan)
                }
            case .existing(let id):
                try await store.appendFiles(urls, to: id)
            }
        }
    }

    private func cancelPendingImport() {
        if let plan = pendingImport {
            FontDocumentPicker.cleanupStagedURLs(plan.urls)
            pendingImport = nil
        }
    }

    private func performImport(
        cleanup urlsToClean: [URL] = [],
        _ operation: @escaping @MainActor () async throws -> Void
    ) {
        importing = true
        Task {
            defer {
                importing = false
                if !urlsToClean.isEmpty {
                    FontDocumentPicker.cleanupStagedURLs(urlsToClean)
                }
            }
            do {
                try await operation()
            } catch {
                notice = error.localizedDescription
            }
        }
    }
}

extension View {
    func fontDocumentPicker(
        destination: Binding<FontImportDestination?>,
        store: FontPackageStore,
        handleExternalOpenURL: Bool = false
    ) -> some View {
        modifier(FontImportModifier(
            destination: destination,
            store: store,
            handleExternalOpenURL: handleExternalOpenURL
        ))
    }
}
