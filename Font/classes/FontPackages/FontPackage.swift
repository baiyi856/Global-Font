import Foundation

nonisolated enum FontPart: String, CaseIterable, Codable {
    case chinese, latin, clock, battery, other

    var title: String {
        switch self {
        case .chinese: return "中文"
        case .latin: return "英数"
        case .clock: return "锁屏"
        case .battery: return "电池"
        case .other: return "其他"
        }
    }
}

nonisolated struct FontPackageFile: Identifiable, Codable, Hashable {
    var id: String { relativePath }
    let relativePath: String
    let fileName: String
    let byteCount: Int64

    var generated: Bool?
    var fontScale: Double? = nil

    var selectionKey: String {
        PingFangConverter.storedFilename(for: fileName).lowercased()
    }

    var isStatusBarFont: Bool {
        fileName.caseInsensitiveCompare(PingFangConverter.statusBarFilename) == .orderedSame
    }

    var part: FontPart {
        if isStatusBarFont { return .battery }
        let name = fileName.lowercased()
        if name.hasPrefix("adtnumeric") { return .clock }
        switch name {
        case "pingfangui.ttc", "pingfang.ttc": return .chinese
        case "sfuirounded.ttf": return .battery
        case "sfui.ttf", "sfuiitalic.ttf", "sfuimono.ttf", "sfuimonoitalic.ttf": return .latin
        default: return .other
        }
    }

    var usageLabel: String {
        switch part {
        case .chinese: return "中文"
        case .latin: return "英文"
        case .clock: return "锁屏"
        case .battery: return "电池"
        case .other:
            switch selectionKey {
            case "cjksymbolsfallback.ttc": return "日文"
            case "keycaps.ttc", "keycapspad.ttc": return "键盘"
            case "phonekeycaps.ttf", "phonepadtwo.ttf": return "拨号"
            case "applecoloremoji.ttc", "applecoloremoji-160px.ttc": return "表情"
            default: return "其他"
            }
        }
    }

    var targetPaths: [String] { FontTargetResolver.targetPaths(for: fileName) }
    var formattedSize: String { ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file) }
}

nonisolated struct FontPackage: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    let importedAt: Date
    var files: [FontPackageFile]
    var directoryName: String?
    var revision: UUID?
    var clockRemoved: Bool? = nil
    var fontScale: Double? = nil

    var storageName: String { directoryName ?? id.uuidString }

    func effectiveScale(for file: FontPackageFile) -> Double {
        FontScaler.clamped(file.fontScale ?? fontScale ?? 1.0)
    }
}

nonisolated enum FontPackageImportError: LocalizedError {
    case noFontFiles(String)
    case packageChanged
    case generation(String, String)

    var errorDescription: String? {
        switch self {
        case .generation(let file, let reason):
            return "无法生成「\(file)」。\(reason)"
        case .packageChanged:
            return "字体包已更改，请重新选择要添加的字体包。"
        case .noFontFiles(let name):
            return "“\(name)”中没有找到可用的 TTF、TTC 或 OTF 字体。"
        }
    }
}
