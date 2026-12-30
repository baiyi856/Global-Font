import SwiftUI

struct FontPackageDetails: View {
    @Environment(\.dismiss) private var dismiss
    let packageID: UUID
    @ObservedObject var store: FontPackageStore
    @State private var importDestination: FontImportDestination?
    @State private var pendingDelete: FontFileRemoval?
    @State private var scaleEditorFile: FontPackageFile?
    @State private var packageScaleDraft: Double = 1.0
    @State private var previewChineseDesc: CTFontDescriptor?
    @State private var previewLatinDesc: CTFontDescriptor?

    var body: some View {
        if let package = store.packages.first(where: { $0.id == packageID }) {
            details(for: package)
                .fontDocumentPicker(destination: $importDestination, store: store)
                .onAppear {
                    packageScaleDraft = FontScaler.clamped(package.fontScale ?? 1.0)
                }
                .onDisappear {
                    if abs(packageScaleDraft - FontScaler.clamped(package.fontScale ?? 1.0)) >= 0.005 {
                        store.setPackageScale(packageScaleDraft, for: package.id)
                    }
                }
                .task(id: package.revision ?? package.id) {
                    await loadPreviewFonts(for: package)
                }
                .sheet(item: $scaleEditorFile) { file in
                    FontFileScaleSheet(
                        package: package,
                        file: file,
                        packageScale: packageScaleDraft,
                        store: store
                    )
                    .presentationDetents([.height(230)])
                    .presentationDragIndicator(.visible)
                }
        }
    }

    private func previewFiles(in package: FontPackage) -> (chinese: FontPackageFile?, latin: FontPackageFile?) {
        let chinese = package.files.first { $0.part == .chinese }
            ?? package.files.first { $0.part == .other && $0.canPreview }
        let latin = package.files.first { $0.fileName.lowercased() == "sfui.ttf" }
            ?? package.files.first { $0.part == .latin }
            ?? chinese
        return (chinese, latin)
    }

    private func loadPreviewFonts(for package: FontPackage) async {
        let (chineseFile, latinFile) = previewFiles(in: package)
        previewChineseDesc = if let chineseFile {
            await store.previewDescriptor(for: package, file: chineseFile)
        } else { nil }
        previewLatinDesc = if let latinFile {
            await store.previewDescriptor(for: package, file: latinFile)
        } else { nil }
    }

    private func previewLine(for package: FontPackage) -> some View {
        let (cnFile, enFile) = previewFiles(in: package)
        let cnScale = FontScaler.clamped(cnFile?.fontScale ?? packageScaleDraft)
        let enScale = FontScaler.clamped(enFile?.fontScale ?? packageScaleDraft)

        return ScaledFontPreviewLabel(
            segments: [
                ("全局字体预览 ", previewChineseDesc, CGFloat(17 * cnScale)),
                ("Abc 123", previewLatinDesc, CGFloat(17 * enScale)),
            ]
        )
        .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 44)
    }

    private func details(for package: FontPackage) -> some View {
        let packagePercent = Int((packageScaleDraft * 100).rounded())
        let hasAnyCustomScale = !FontScaler.isDefault(packageScaleDraft)
            || package.files.contains { $0.fontScale != nil }

        return FontSheetNavigation(title: package.name) {
            Form {
                if !package.files.isEmpty {
                    Section {
                        previewLine(for: package)
                            .listRowInsets(EdgeInsets(top: 8, leading: 14, bottom: 4, trailing: 14))

                        VStack(spacing: 6) {
                            HStack {
                                Text("整体大小")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(FontTheme.ink)
                                Spacer()
                                Text("\(packagePercent)%")
                                    .font(.subheadline.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(FontScaler.isDefault(packageScaleDraft) ? FontTheme.secondaryInk : FontTheme.accent)
                                if hasAnyCustomScale {
                                    Button("恢复默认") {
                                        packageScaleDraft = 1.0
                                        store.setPackageScale(nil, for: package.id)
                                        for file in package.files where file.fontScale != nil {
                                            store.setFileScale(nil, for: file, in: package.id)
                                        }
                                    }
                                    .font(.caption)
                                    .buttonStyle(.borderless)
                                    .foregroundStyle(FontTheme.accent)
                                }
                            }
                            Slider(
                                value: $packageScaleDraft,
                                in: FontScaler.minScale...FontScaler.maxScale,
                                step: 0.01
                            ) { editing in
                                if !editing {
                                    store.setPackageScale(packageScaleDraft, for: package.id)
                                }
                            }
                            .tint(FontTheme.accent)
                        }
                        .padding(.vertical, 2)
                    } footer: {
                        Text("应用字体时自动生效；点下方单个文件的百分比可单独微调。")
                    }
                }

                Section("字体文件") {
                    if package.files.isEmpty {
                        Text("暂无字体，点右上角「添加字体」即可导入。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(package.files) { file in
                        let checked = store.picks[file.selectionKey] == package.id
                        let effective = file.fontScale ?? packageScaleDraft
                        let percent = Int((FontScaler.clamped(effective) * 100).rounded())
                        let isOverridden = file.fontScale != nil

                        HStack(spacing: 0) {
                            Button {
                                store.toggle(file, in: package)
                            } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 18))
                                        .foregroundStyle(checked ? FontTheme.accent : FontTheme.tertiaryInk)
                                    Text(file.fileName)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(FontTheme.ink)
                                        .truncationMode(.middle)
                                    Text(file.usageLabel)
                                        .font(.caption)
                                        .foregroundStyle(FontTheme.accent)
                                        .fixedSize()
                                    Spacer(minLength: 4)
                                }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(file.fileName)，\(file.usageLabel)")
                            .accessibilityValue(checked ? "已勾选" : "未勾选")

                            Button {
                                scaleEditorFile = file
                            } label: {
                                Text("\(percent)%")
                                    .font(.caption2.monospacedDigit().weight(isOverridden ? .semibold : .regular))
                                    .foregroundStyle(isOverridden ? FontTheme.accent : FontTheme.secondaryInk)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 4)
                                    .background(
                                        (isOverridden ? FontTheme.accentSoft : FontTheme.background),
                                        in: Capsule()
                                    )
                                    .fixedSize()
                            }
                            .buttonStyle(.borderless)
                            .padding(.trailing, 6)
                            .accessibilityLabel("调整\(file.usageLabel)大小，当前 \(percent)%")

                            if file.isStatusBarFont {
                                ShareLink(item: store.sourceURL(for: file, in: package)) {
                                    Text("导出")
                                        .font(.caption)
                                        .frame(minWidth: 36, minHeight: 44)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("导出状态栏电池字体")
                            }
                            Text(file.formattedSize)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .fixedSize()
                            Button(role: .destructive) {
                                pendingDelete = FontFileRemoval(package: package, file: file)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.subheadline)
                                    .foregroundStyle(FontTheme.danger)
                                    .frame(width: 40, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("删除\(file.usageLabel)字体 \(file.fileName)")
                        }
                        .lineLimit(1)
                        .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 4))
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("添加字体") { importDestination = .existing(package.id) }
                }
            }
        }
        .fontFileDeletion($pendingDelete, store: store)
    }
}

private struct FontFileScaleSheet: View {
    @Environment(\.dismiss) private var dismiss
    let package: FontPackage
    let file: FontPackageFile
    let packageScale: Double
    @ObservedObject var store: FontPackageStore
    @State private var draft: Double
    @State private var previewDesc: CTFontDescriptor?

    init(package: FontPackage, file: FontPackageFile, packageScale: Double, store: FontPackageStore) {
        self.package = package
        self.file = file
        self.packageScale = packageScale
        self.store = store
        _draft = State(initialValue: FontScaler.clamped(file.fontScale ?? packageScale))
    }

    private var sampleText: String {
        switch file.part {
        case .chinese: return "全局字体预览"
        case .latin: return "Abc 123"
        case .clock: return "09:41"
        case .battery: return "100%"
        case .other:
            return file.selectionKey == "cjksymbolsfallback.ttc" ? "あいう カタカナ" : "全局字体 Abc 123"
        }
    }

    var body: some View {
        let percent = Int((draft * 100).rounded())
        let isCustom = store.packages
            .first(where: { $0.id == package.id })?
            .files.first(where: { $0.id == file.id })?
            .fontScale != nil || abs(draft - packageScale) >= 0.005

        VStack(spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(file.usageLabel)大小")
                        .font(.headline)
                        .foregroundStyle(FontTheme.ink)
                    Text(file.fileName)
                        .font(.caption)
                        .foregroundStyle(FontTheme.secondaryInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Text("\(percent)%")
                    .font(.title3.monospacedDigit().weight(.semibold))
                    .foregroundStyle(FontTheme.accent)
            }

            ScaledFontPreviewLabel(
                segments: [(sampleText, previewDesc, CGFloat(18 * draft))]
            )
            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 48)
            .background(FontTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            Slider(
                value: $draft,
                in: FontScaler.minScale...FontScaler.maxScale,
                step: 0.01
            ) { editing in
                if !editing {
                    store.setFileScale(draft, for: file, in: package.id)
                }
            }
            .tint(FontTheme.accent)

            HStack {
                if isCustom {
                    Button("跟随整体（\(Int((packageScale * 100).rounded()))%）") {
                        store.setFileScale(nil, for: file, in: package.id)
                        draft = packageScale
                        dismiss()
                    }
                    .font(.subheadline)
                    .foregroundStyle(FontTheme.accent)
                }
                Spacer()
                Button("完成") {
                    if abs(draft - packageScale) >= 0.005 || file.fontScale != nil {
                        store.setFileScale(draft, for: file, in: package.id)
                    }
                    dismiss()
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(FontTheme.ink)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(FontTheme.background.ignoresSafeArea())
        .task {
            if file.canPreview {
                previewDesc = await store.previewDescriptor(for: package, file: file)
            }
        }
    }
}

private struct ScaledFontPreviewLabel: UIViewRepresentable {
    let segments: [(text: String, descriptor: CTFontDescriptor?, size: CGFloat)]

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.textAlignment = .center
        label.numberOfLines = 1
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        label.backgroundColor = .clear
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        let color = UIColor(FontTheme.ink)
        let attr = NSMutableAttributedString()
        for segment in segments {
            let font: UIFont
            if let desc = segment.descriptor {
                font = CTFontCreateWithFontDescriptor(desc, segment.size, nil) as UIFont
            } else {
                font = .systemFont(ofSize: segment.size)
            }
            attr.append(NSAttributedString(
                string: segment.text,
                attributes: [.font: font, .foregroundColor: color]
            ))
        }
        label.attributedText = attr
    }
}

struct FontFileRemoval {
    let package: FontPackage
    let file: FontPackageFile
}

extension View {
    func fontFileDeletion(_ request: Binding<FontFileRemoval?>, store: FontPackageStore) -> some View {
        modifier(FontFileDeletion(pendingDelete: request, store: store))
    }
}

private struct FontFileDeletion: ViewModifier {
    @Binding var pendingDelete: FontFileRemoval?
    let store: FontPackageStore
    @State private var failure: String?

    func body(content: Content) -> some View {
        content
            .alert("删除字体文件？", isPresented: Binding(
                get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
            ), presenting: pendingDelete) { request in
                Button("删除", role: .destructive) {
                    do { try store.removeFile(request.file, from: request.package) }
                    catch { failure = error.localizedDescription }
                }
                Button("取消", role: .cancel) {}
            } message: { request in
                Text("将从「\(request.package.name)」中移除「\(request.file.fileName)」。已应用的字体不会随文件删除而自动还原。")
            }
            .alert("删除失败", isPresented: Binding(
                get: { failure != nil }, set: { if !$0 { failure = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
    }
}

private struct FontSheetNavigation<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        NavigationStack {
            content()
                .scrollContentBackground(.hidden)
                .background(FontTheme.background)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(FontTheme.background, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
        }
        .background(FontTheme.background)
    }
}

struct FontAboutSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    private static let repoURL = URL(string: "https://github.com/baiyi856/Global-Font")!

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.0.5"
    }

    var body: some View {
        FontSheetNavigation(title: "关于") {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("全局字体")
                                .font(.headline)
                                .foregroundStyle(FontTheme.ink)
                            Text("v\(appVersion)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(FontTheme.secondaryInk)
                        }
                        Text("本 App 完全免费开源（AGPL-3.0），严禁任何形式的倒卖与收费。如为付费购买请立即申请退款谨防受骗。")
                            .font(.footnote)
                            .foregroundStyle(FontTheme.secondaryInk)
                        Text("公众号：「白衣的美化」")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(FontTheme.accent)
                    }
                    .padding(.vertical, 4)

                    Button {
                        openURL(Self.repoURL)
                    } label: {
                        HStack {
                            Label("GitHub 开源仓库", systemImage: "chevron.left.forwardslash.chevron.right")
                                .foregroundStyle(FontTheme.ink)
                            Spacer()
                            Text("baiyi856/Global-Font")
                                .font(.caption)
                                .foregroundStyle(FontTheme.accent)
                            Image(systemName: "arrow.up.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(FontTheme.tertiaryInk)
                        }
                    }
                } header: {
                    Text("开源说明")
                }

                Section("致谢与上游项目") {
                    Text("基于 lara-f2 精简二次开发，感谢 Terminus、Cyanide、Facet、ChOma、XPF、libgrabkernel2、RootHideManagerApp 等开源项目与贡献者。")
                        .font(.footnote)
                        .foregroundStyle(FontTheme.secondaryInk)
                }

                Section {
                    Text("本工具仅供学习、研究与个人使用。使用前请做好重要数据备份，因不当操作导致的任何问题需由使用者自行承担。")
                        .font(.caption)
                        .foregroundStyle(FontTheme.tertiaryInk)
                }
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
