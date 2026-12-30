import SwiftUI

struct FontPackageSection: View {
    @ObservedObject var store: FontPackageStore
    let importAction: () -> Void
    let addFiles: (FontPackage) -> Void
    let showPreview: (FontPreviewRequest) -> Void
    let showDetails: (FontPackage) -> Void
    let rename: (FontPackage) -> Void
    let delete: (FontPackage) -> Void
    @State private var searchText = ""
    @FocusState private var searchFocused: Bool

    var body: some View {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let packages = filteredPackages(for: query)
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("字体包")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(FontTheme.ink)
                Spacer()
                Text(store.packages.isEmpty ? "尚未导入" : query.isEmpty
                     ? "\(packages.count) 个" : "\(packages.count) / \(store.packages.count) 个")
                    .font(.caption)
                    .foregroundStyle(FontTheme.tertiaryInk)
            }

            if store.packages.isEmpty {
                EmptyFontPackagesView(importAction: importAction)
            } else {
                searchField
                if !query.isEmpty, let id = store.picks.values.first, !packages.contains(where: { $0.id == id }) {
                    Text("当前勾选的字体包不在搜索结果中")
                        .font(.caption)
                        .foregroundStyle(FontTheme.secondaryInk)
                }
                if packages.isEmpty {
                    Text("没有找到匹配的字体")
                        .font(.subheadline)
                        .foregroundStyle(FontTheme.secondaryInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                }
                LazyVStack(spacing: 8) {
                    ForEach(packages) { package in
                        FontPackageRow(
                            package: package,
                            store: store,
                            matchingFile: query.isEmpty ? nil : package.files.first {
                                $0.fileName.localizedStandardContains(query)
                            }?.fileName,
                            select: {
                                searchFocused = false
                                store.select(package)
                            },
                            addFiles: { addFiles(package) },
                            showPreview: {
                                searchFocused = false
                                showPreview($0)
                            },
                            showDetails: { showDetails(package) },
                            rename: { rename(package) },
                            delete: { delete(package) }
                        )
                    }
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "info.circle")
                    .foregroundStyle(FontTheme.accent)
                    .accessibilityHidden(true)
                Text("iOS 18 起，中文 TTF 和旧版 PingFang.ttc 会转为 PingFangUI.ttc。直接导入 PingFangUI.ttc 也会补齐缺少的英文、锁屏和电池字体。手动导入的成品优先。")
                    .foregroundStyle(FontTheme.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.caption)
            .padding(.horizontal, 4)

            Divider()
            FontSupportInfo()
                .padding(.horizontal, 4)
        }
        .padding(.top, 20)
        .onChange(of: store.packages.count) { count in
            if count == 0 { searchText = "" }
        }
    }

    private func filteredPackages(for query: String) -> [FontPackage] {
        guard !query.isEmpty else { return store.packages }
        return store.packages.filter { package in
            package.name.localizedStandardContains(query) ||
                package.files.contains { $0.fileName.localizedStandardContains(query) }
        }
    }

    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(FontTheme.secondaryInk)
                .accessibilityHidden(true)
            TextField("搜索字体包或文件名", text: $searchText)
                .textFieldStyle(.plain)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($searchFocused)
                .onSubmit { searchFocused = false }
            if !searchText.isEmpty {
                Button { searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(FontTheme.tertiaryInk)
                        .frame(width: 36, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            }
        }
        .font(.subheadline)
        .foregroundStyle(FontTheme.ink)
        .padding(.leading, 13)
        .padding(.trailing, 5)
        .frame(minHeight: 44)
        .background(FontTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(searchFocused ? FontTheme.accent : FontTheme.border, lineWidth: 1)
        }
    }
}

private struct FontSupportInfo: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("iPhone 机型与系统版本")
                .font(.caption.weight(.semibold))
                .foregroundStyle(FontTheme.ink)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                supportRow("iOS 16.7.2", "仅 iPhone XS Max 已实测")
                supportRow("iOS 17.x", "iPhone XR、XS 系列至 15 系列")
                supportRow("iOS 18.0–18.7.1", "iPhone XR、XS 系列至 16 系列（含 16e）")
                supportRow("iOS 26.0–26.0.1", "iPhone 11 至 16 系列（含 16e，17 系列及 Air 除外）")
                supportRow("iOS 27.0–27.2.1", "iPhone 11 至 17 系列、iPhone 18 Pro、iPhone 18 Pro Max、iPhone Air 和 iPhone Duo")
            }
            .fixedSize(horizontal: false, vertical: true)
            Text("以上 iOS 17 起的机型范围均含 iPhone SE 第 2、3 代。iOS 27 需联网确认本机能否应用字体。")
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption2)
        .foregroundStyle(FontTheme.secondaryInk)
    }

    private func supportRow(_ versions: String, _ devices: String) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(versions)
                .fontWeight(.medium)
                .monospacedDigit()
                .layoutPriority(1)
            Text(devices)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct FontPackageRow: View {
    let package: FontPackage
    @ObservedObject var store: FontPackageStore
    private var isSelected: Bool { store.picks.values.contains(package.id) }
    let matchingFile: String?
    @State private var previewFont: Font?
    let select: () -> Void
    let addFiles: () -> Void
    let showPreview: (FontPreviewRequest) -> Void
    let showDetails: () -> Void
    let rename: () -> Void
    let delete: () -> Void

    private var subtitle: String {
        if let matchingFile { return matchingFile }
        if package.files.count == 1, package.files.first?.fileName == PingFangConverter.filename {
            return PingFangConverter.filename
        }
        return "\(package.files.count) 个字体文件"
    }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: select) {
                HStack(spacing: 10) {
                    Text("Aa")
                        .font(previewFont ?? .system(size: 16, weight: .medium, design: .rounded))
                        .task(id: package.revision) {
                            guard let file = package.files.first(where: \.canPreview) else {
                                previewFont = nil
                                return
                            }
                            let font = await store.previewFont(for: package, file: file, size: 18)
                            if !Task.isCancelled { previewFont = font.map { Font($0) } }
                        }
                        .foregroundStyle(FontTheme.ink)
                        .frame(width: 36, height: 36)
                        .background(isSelected ? FontTheme.accentSoft : FontTheme.background, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(package.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(FontTheme.ink)
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.caption2)
                            .foregroundStyle(FontTheme.secondaryInk)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(package.files.isEmpty)
            .accessibilityHint(isSelected ? "保留当前勾选" : "选择这个字体包的全部文件")

            if package.files.contains(where: \.canPreview) {
                GeometryReader { geometry in
                    Button {
                        let frame = geometry.frame(in: .global)
                        showPreview(FontPreviewRequest(package: package, origin: CGPoint(x: frame.midX, y: frame.midY)))
                    } label: {
                        Image("PreviewFocus")
                            .resizable()
                            .frame(width: 16, height: 16)
                            .foregroundStyle(FontTheme.accent)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressButtonStyle())
                    .accessibilityLabel("预览 \(package.name)")
                }
                .frame(width: 44, height: 44)
            }

            Menu {
                Button("添加字体", systemImage: "plus", action: addFiles)
                Button("字体详情", systemImage: "doc.text", action: showDetails)
                Button("重命名", systemImage: "pencil", action: rename)
                Button("删除字体", systemImage: "trash", role: .destructive, action: delete)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(FontTheme.secondaryInk)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("管理 \(package.name)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(FontTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(isSelected ? FontTheme.accent.opacity(0.5) : FontTheme.border, lineWidth: 1)
        }
    }
}

private struct EmptyFontPackagesView: View {
    let importAction: () -> Void

    var body: some View {
        VStack(spacing: 11) {
            Image(systemName: "textformat")
                .font(.system(size: 23))
                .foregroundStyle(FontTheme.accent)
            Text("还没有字体包")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(FontTheme.ink)
            Text("选择一个或多个 TTF、TTC、OTF 文件")
                .font(.caption)
                .foregroundStyle(FontTheme.secondaryInk)
            Button("选择字体文件", action: importAction)
                .font(.caption.weight(.semibold))
                .foregroundStyle(FontTheme.accent)
                .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .background(FontTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(FontTheme.border, lineWidth: 1) }
    }
}
