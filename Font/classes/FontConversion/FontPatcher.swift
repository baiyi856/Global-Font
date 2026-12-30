import CoreText
import Foundation

nonisolated enum FontPatcher {
    enum Preparation {
        case unchanged
        case adapted(Data, note: String)
        case failed(String)
    }

    private static let excludedTargetNames: Set<String> = [
        "pingfang.ttc", "pingfangui.ttc",
        "applecoloremoji.ttc", "applecoloremoji-160px.ttc"
    ]

    private static let latinUITargetNames: Set<String> = [
        "sfui.ttf", "sfuiitalic.ttf", "sfuimono.ttf", "sfuimonoitalic.ttf", "sfuirounded.ttf"
    ]

    static func isLatinUITarget(_ path: String) -> Bool {
        latinUITargetNames.contains((path as NSString).lastPathComponent.lowercased())
    }

    static func isEligibleTarget(_ path: String) -> Bool {
        let lower = path.lowercased()
        let blocked = ["applecoloremoji", "lastresort"]
        if blocked.contains(where: { lower.contains($0) }) { return false }
        return !excludedTargetNames.contains((path as NSString).lastPathComponent.lowercased())
    }

    static func prepare(target: Data, source: Data, glyphs: TrueTypeSubset.GlyphSet = .all) -> Preparation {
        var reason: NSString?
        guard fontpatch_source_usable(target, source, &reason) else {
            return .failed(reason as String? ?? "无法解析字体。")
        }
        let collection = target.starts(with: "ttcf".utf8)
        let fromCollection = source.starts(with: "ttcf".utf8)
        let excludeCJK = glyphs == .latin || glyphs == .nonCJK
        let needsCJKStrip = excludeCJK && (TrueTypeSubset.hasCJKOrFullWidth(source) || TrueTypeSubset.hasCJKOrFullWidth(target))
        if !needsCJKStrip && collection && fromCollection && isCompleteCollection(target: target, source: source) {
            return .unchanged
        }
        if !needsCJKStrip {
            guard glyphs == .latin || glyphs == .battery || collection || fromCollection || fontpatch_needed(target, source) else {
                return .unchanged
            }
        }

        do {
            let selection: TrueTypeSubset.GlyphSet = glyphs == .all && fromCollection && !collection ? .latin : glyphs
            let limited = try TrueTypeSubset.subset(from: source, matching: target, glyphs: selection)
            var note: NSString?
            guard let adapted = fontpatch_adapt(target, limited, &reason, &note) else {
                return .failed(reason as String? ?? "字体适配失败。")
            }
            let result = try TrueTypeSubset.fillMissing(
                in: adapted,
                from: target,
                excludingCJK: selection == .latin || selection == .nonCJK
            )
            return .adapted(result, note: note as String? ?? "已适配为系统字体")
        } catch TrueTypeSubset.SubsetError.noGlyphs {
            return .failed("源字体没有可用的目标字形。")
        } catch {
            return .failed("无法完整保留目标字体的字形，已停止转换。")
        }
    }

    static func clockTemplate(live: Data?, backup: @autoclosure () -> Data?, systemMajor: Int) -> Data? {
        var required: Set<String> = systemMajor >= 18 ? [
            ".adtslabnumeric-light", ".newyorknumeric-light", ".sfcompactsoft-black",
            ".sfnumeric-regular", ".sfrailnumeric-black", ".sfroundednumeric-regular",
            ".sfsoftnumeric-regular", ".sfstencilnumeric-regular"
        ] : []

        if systemMajor >= 27 {
            required.formUnion([".adtslabsoftnumeric-light", ".newyorksoftnumeric-light",
                                ".sfadaptivenumeric-regular", ".sfadaptivesoftnumeric-regular",
                                ".sfrailroundednumeric-black"])
        }
        func compatible(_ data: Data?) -> Data? {
            guard let data, let names = clockNames(in: data), !names.isEmpty,
                  required.isSubset(of: names.map { $0.lowercased() }) else { return nil }
            return data
        }

        func isAdapted(_ data: Data) -> Bool {
            guard let first = try? data.fontUInt32(12),
                  let tables = try? data.fontTableRanges(at: first) else { return false }
            return tables["CYAN"] != nil
        }
        if let saved = compatible(backup()), !isAdapted(saved) { return saved }
        if let live = compatible(live), !isAdapted(live) { return live }

        return compatible(backup()) ?? compatible(live)
    }

    static func isReadableFontFile(at url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), !data.isEmpty else {
            return false
        }
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] else {
            return false
        }
        return !descriptors.isEmpty
    }

    static func validateLockScreenFile(at url: URL, matching template: Data?) -> String? {
        guard let template, let reference = clockNames(in: template) else {
            return "无法读取本机锁屏字体，暂时无法确认兼容性。"
        }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let names = clockNames(in: data) else {
            return "无法读取 ADTNumeric.ttc，请检查文件是否为锁屏字体合集。"
        }
        let required = Set(reference.map { $0.lowercased() })
        let missing = required.subtracting(names.map { $0.lowercased() })
        guard missing.isEmpty else {
            let first = reference.first { missing.contains($0.lowercased()) } ?? ""
            let detail = missing.count == 1 ? first : "\(first) 等 \(missing.count) 款"
            return "锁屏样式与本机匹配 \(required.count - missing.count)/\(required.count) 款，未匹配到 \(detail)。"
        }
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] else {
            return "系统无法读取锁屏字体。"
        }
        let characters = Array("0123456789:".utf16)
        var pending = required
        for descriptor in descriptors {
            guard let name = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String,
                  pending.remove(name.lowercased()) != nil else { continue }
            let font = CTFontCreateWithFontDescriptor(descriptor, 16, nil)
            var glyphs = [CGGlyph](repeating: 0, count: characters.count)
            guard CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count),
                  glyphs.allSatisfy({ $0 != 0 && CTFontCreatePathForGlyph(font, $0, nil)?.isEmpty == false }) else {
                return "锁屏样式「\(name)」缺少可用的数字或冒号。"
            }
            if pending.isEmpty { return nil }
        }
        return "系统无法读取其中 \(pending.count) 款锁屏样式。"
    }

    private static func clockNames(in data: Data) -> [String]? {
        guard data.starts(with: "ttcf".utf8), let names = facePostScriptNames(data),
              !names.isEmpty else { return nil }
        return names
    }

    private static func facePostScriptNames(_ data: Data) -> [String]? {
        try? data.fontFaceOffsets(limit: 511).map { base in
            let tables = try data.fontTableRanges(at: base, limit: 65535)
            guard let range = tables["name"],
                  let name = try TrueTypeFile.readNames(data[range], postScriptOnly: true)[6] else {
                throw FontConversionError.invalid
            }
            return name
        }
    }

    private static func isCompleteCollection(target: Data, source: Data) -> Bool {
        guard let targetNames = facePostScriptNames(target),
              let sourceNames = facePostScriptNames(source),
              targetNames.count > 1, targetNames.count == sourceNames.count else { return false }
        return zip(targetNames, sourceNames).allSatisfy {
            $0.caseInsensitiveCompare($1) == .orderedSame
        }
    }
}
