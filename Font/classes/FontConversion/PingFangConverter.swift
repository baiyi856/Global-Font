import CoreText
import Foundation

nonisolated enum PingFangConverter {
    static let filename = "PingFangUI.ttc"
    static let legacyFilename = "PingFang.ttc"
    static let cjkSymbolsFilename = "CJKSymbolsFallback.ttc"
    static let statusBarFilename = URL(fileURLWithPath:
        "/System/Library/PrivateFrameworks/UIKitCore.framework/SFProRoundedStatusBar.ttf"
    ).lastPathComponent

    static func outputFilename(for systemMajor: Int) -> String {
        systemMajor >= 18 ? filename : legacyFilename
    }

    enum ImportAction { case original, convert, existingUI }

    private static let separateFonts: Set<String> = [
        "sfui.ttf", "sfuiitalic.ttf", "sfuimono.ttf", "sfuimonoitalic.ttf", "sfuirounded.ttf",
        statusBarFilename.lowercased(),
        cjkSymbolsFilename.lowercased(),
        "applecoloremoji.ttc", "applecoloremoji-160px.ttc",
        "keycaps.ttc", "keycapspad.ttc", "phonekeycaps.ttf", "phonepadtwo.ttf", "adtnumeric.ttc"
    ]

    static func storedFilename(for original: String) -> String {
        let ns = original as NSString
        let base = ns.deletingPathExtension.lowercased()
        let ext = ns.pathExtension.lowercased()
        if base.hasPrefix("adtnumeric"), ["ttf", "ttc"].contains(ext) {
            return "ADTNumeric.ttc"
        }
        if base.hasPrefix("cjksymbolsfallback"), ["ttf", "ttc"].contains(ext) {
            return cjkSymbolsFilename
        }
        return original
    }

    static func importAction(for url: URL, systemMajor: Int) throws -> ImportAction {
        let ext = url.pathExtension.lowercased()
        guard systemMajor >= 17, ["ttf", "ttc"].contains(ext) else { return .original }
        let name = storedFilename(for: url.lastPathComponent).lowercased()
        if separateFonts.contains(name) { return .original }
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let first = descriptors.first else { throw FontConversionError.invalid }
        if systemMajor >= 18 {
            if name == "pingfangui.ttc" { return .existingUI }
            if ext == "ttc" {
                let names = descriptors.compactMap {
                    (CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String)?.lowercased()
                }
                if names.contains(where: { $0.hasPrefix(".pingfangui") }) { return .existingUI }

                guard name == "pingfang.ttc" || names.contains(where: {
                    $0.hasPrefix("pingfang") || $0.hasPrefix(".pingfang")
                }) else { return .original }
            }
        } else {
            if name == "pingfang.ttc" { return .existingUI }
            if ext == "ttc" {
                let names = descriptors.compactMap {
                    (CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String)?.lowercased()
                }
                let hasUI = names.contains(where: { $0.hasPrefix(".pingfangui") })
                let hasLegacy = names.contains(where: {
                    ($0.hasPrefix("pingfang") || $0.hasPrefix(".pingfang")) && !$0.hasPrefix(".pingfangui")
                })
                if hasLegacy && !hasUI { return .existingUI }
                guard hasUI || name == "pingfangui.ttc" else { return .original }
            }
        }
        let font = CTFontCreateWithFontDescriptor(first, 18, nil)
        guard !isSpecialPurpose(font), hasChineseCoverage(font) else { return .original }
        return .convert
    }

    private static func isSpecialPurpose(_ font: CTFont) -> Bool {
        let names = [CTFontCopyPostScriptName(font), CTFontCopyFamilyName(font), CTFontCopyFullName(font)]
        let markers = ["keycap", "keyboard", "phonepad", "numeric", "digits", "numbers",
                       "emoji", "symbol", "iconfont", "键盘", "鍵盤", "数字", "數字", "表情", "图标", "圖標"]
        return names.contains { name in
            let key = (name as String).lowercased().filter { $0.isLetter || $0.isNumber }
            return key.hasPrefix("sfui") || key.hasPrefix("sfns") || key.hasPrefix("sfpro")
                || markers.contains(where: { key.contains($0) })
        }
    }

    private static let common = Array("的中是我人有在不能大天上日月生好行你想看手文出入本用名年工小子心".utf16)
    private static let simplified = Array("汉语这国时们会为发对开关车门书长东见网风体听说爱话变动来学机".utf16)
    private static let traditional = Array("漢語這國時們會為發對開關車門書長東見網風體聽說愛話變動來學機".utf16)
    private static let hiragana = Array("あいうえおかきくけこさしすせそたちつてとなにぬねのはひふへほまみむめもやゆよらりるれろわをん".utf16)
    private static let katakana = Array("アイウエオカキクケコサシスセソタチツテトナニヌネノハヒフヘホマミムメモヤユヨラリルレロワヲン".utf16)
    private static let han = Array(UniChar(0x4E00)...UniChar(0x9FFF))

    private static func glyphs(_ characters: [UniChar], in font: CTFont) -> [CGGlyph] {
        var mapped = [CGGlyph](repeating: 0, count: characters.count)

        _ = CTFontGetGlyphsForCharacters(font, characters, &mapped, characters.count)
        return mapped
    }

    private static func covers(_ characters: [UniChar], in font: CTFont, atLeast count: Int) -> Bool {
        var seen = Set<CGGlyph>()
        for glyph in glyphs(characters, in: font) where glyph != 0 {
            seen.insert(glyph)
            if seen.count >= count { return true }
        }
        return false
    }

    private static func hasChineseCoverage(_ font: CTFont) -> Bool {
        let minimum = 1_000
        guard CTFontGetGlyphCount(font) > minimum else { return false }
        guard covers(common, in: font, atLeast: 24),
              covers(simplified, in: font, atLeast: 20) || covers(traditional, in: font, atLeast: 20) else {
            return false
        }
        let languages = CTFontCopySupportedLanguages(font) as? [String] ?? []
        if !languages.contains(where: { $0.hasPrefix("zh") }),
           languages.contains(where: { $0.hasPrefix("ja") || $0.hasPrefix("ko") }) { return false }
        return covers(han, in: font, atLeast: minimum)
    }

    static func hasJapaneseCoverage(at url: URL) -> Bool {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let first = descriptors.first else { return false }
        let font = CTFontCreateWithFontDescriptor(first, 18, nil)
        return covers(hiragana, in: font, atLeast: 40) && covers(katakana, in: font, atLeast: 40)
    }

    static func convert(_ url: URL, in directory: URL, systemMajor: Int) throws -> Int64 {
        let source = try TrueTypeFile(url: url, readingUI: systemMajor < 18)
        guard url.pathExtension.lowercased() == (source.isCollection ? "ttc" : "ttf") else {
            throw FontConversionError.unsupported
        }
        let axes = try weightAxes(in: source)
        let targets = PingFangFace.layout(systemMajor: systemMajor)
        let metrics = cachedMetrics(systemMajor: systemMajor)
        var writer = TrueTypeWriter(faceCount: targets.count, sourceSize: source.bytes.count)
        let punctuation = PingFangPunctuation(url: url)
        var expectedNames = Set<String>()
        var fittedCache = [String: (ui: [String: Data], fullHmtx: Data?)]()
        for target in targets {
            let face = target.sourceFace(in: source)
            let identity = try target.tables(for: face, in: source, axes: axes,
                                             updatedMaxp: nil, expectedNames: &expectedNames)

            let cacheKey = "\(face.tables["glyf"]?.lowerBound ?? -1)|\(face.tables["head"]?.lowerBound ?? -1)|\(face.names[6] ?? "")"
            let prepared: (ui: [String: Data], fullHmtx: Data?)
            if let cached = fittedCache[cacheKey] {
                prepared = cached
            } else {
                let excluded: Set<String> = axes.isEmpty
                    ? ["DSIG", "fvar", "STAT", "avar", "HVAR", "VVAR", "MVAR", "cvar"]
                    : ["DSIG"]
                var working = [String: Data]()
                for (tag, range) in face.tables where !excluded.contains(tag) {
                    working[tag] = Data(source.bytes[range])
                }
                if axes.isEmpty, FontLineBoxFitter.fitTables(
                    &working,
                    targetUPM: metrics.upm,
                    cachedAscent: metrics.ascent,
                    cachedDescent: metrics.descent
                ) == nil {
                    print("[fonts] line-box fit skipped for \(target.postScript)")
                }
                let fullHmtx = punctuation.descriptor(for: face).flatMap {
                    PingFangPunctuation.applyInPlace(&working, descriptor: $0)
                }
                prepared = (working, fullHmtx)
                fittedCache[cacheKey] = prepared
            }
            var tables = prepared.ui
            if !target.prefix.hasPrefix("."), let fullHmtx = prepared.fullHmtx {
                tables["hmtx"] = fullHmtx
            }

            if var head = tables["head"], head.count >= 54 {
                head.put32(0, at: 8)
                head[45] &= 0xFC
                tables["head"] = head
            }
            if var os2 = tables["OS/2"], os2.count >= 64 {
                if source.isCollection, os2.count >= 6 { os2.put16(500, at: 4) }
                os2[63] = (os2[63] & ~0x21) | 0x40
                tables["OS/2"] = os2
            }
            for (tag, value) in identity where tag != "head" && tag != "OS/2" {
                tables[tag] = value
            }
            try writer.append(face, in: source.bytes, replacing: tables, preservingAxes: !axes.isEmpty)
        }

        let output = directory.appendingPathComponent(outputFilename(for: systemMajor))
        try writer.save(to: output)
        var byteCount = Int64(writer.byteCount)
        var merged = false
        let targetPath = FontTargetResolver.targetPath(for: outputFilename(for: systemMajor))
        if let template = FontBackupStore.originalData(for: targetPath),
           let converted = try? Data(contentsOf: output, options: .mappedIfSafe),
           let filled = try? TrueTypeSubset.fillMissing(in: converted, from: template, compact: true),
           filled.count <= template.count {
            try filled.write(to: output, options: .atomic)
            byteCount = Int64(filled.count)
            merged = true
        }
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(output as CFURL) as? [CTFontDescriptor],
              !descriptors.isEmpty,
              merged ? descriptors.count >= targets.count : Set(descriptors.compactMap({ CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String })) == expectedNames,
              let first = descriptors.first else { throw FontConversionError.unreadable }
        let font = CTFontCreateWithFontDescriptor(first, 18, nil)
        guard glyphs(common, in: font).contains(where: {
            $0 != 0 && CTFontCreatePathForGlyph(font, $0, nil) != nil
        }) else { throw FontConversionError.unreadable }
        return byteCount
    }

    private static func cachedMetrics(systemMajor: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion) -> (upm: Int, ascent: Double, descent: Double) {
        let fallback = (upm: 1028, ascent: 884.0, descent: 144.0)
        let target = FontTargetResolver.targetPath(for: outputFilename(for: systemMajor))
        guard let original = FontBackupStore.originalData(for: target),
              let metrics = FontLineBoxFitter.verticalMetrics(in: original),
              metrics.unitsPerEm > 0, metrics.ascent > 0, metrics.descent < 0 else {
            return fallback
        }
        return (metrics.unitsPerEm, Double(metrics.ascent), Double(-metrics.descent))
    }

    static func repairUI(_ url: URL, to output: URL) throws -> Int64? {
        let source = try TrueTypeFile(url: url, readingUI: true)
        guard source.isCollection, source.faces.contains(where: {
            $0.names[6]?.lowercased().hasPrefix(".pingfangui") == true
        }) else { return nil }
        let punctuation = PingFangPunctuation(url: url)
        let metrics = cachedMetrics()
        struct RepairKey: Hashable {
            let glyf: Range<Int>?
            let hmtx: Range<Int>?
            let head: Range<Int>?
        }
        var cache = [RepairKey: (edits: [String: Data], fullHmtx: Data?)]()
        let changes = source.faces.map { face -> [String: Data] in
            let isDotUI = face.names[6]?.hasPrefix(".") != false
            let key = RepairKey(glyf: face.tables["glyf"], hmtx: face.tables["hmtx"], head: face.tables["head"])
            let entry: (edits: [String: Data], fullHmtx: Data?)
            if let cached = cache[key] {
                entry = cached
            } else {
                var working = [String: Data]()
                for (tag, range) in face.tables where tag != "DSIG" {
                    working[tag] = Data(source.bytes[range])
                }
                var modified = Set<String>()
                let currentUPM = (face.tables["head"]).flatMap { try? source.bytes.fontUInt16($0.lowerBound + 18) } ?? 0
                let canFit = face.tables["HVAR"] == nil && face.tables["VVAR"] == nil &&
                    (face.tables["gvar"].map { isEmptyVariations(Data(source.bytes[$0])) } ?? true)
                if canFit, currentUPM > 0, currentUPM != metrics.upm,
                   FontLineBoxFitter.fitTables(&working, targetUPM: metrics.upm,
                                               cachedAscent: metrics.ascent, cachedDescent: metrics.descent) != nil {
                    if var head = working["head"], head.count >= 54 {
                        head.put32(0, at: 8)
                        head[45] &= 0xFC
                        working["head"] = head
                    }
                    modified.formUnion(["glyf", "loca", "head", "hhea", "hmtx", "OS/2", "post"].filter { working[$0] != nil })
                }
                var fullHmtx: Data?
                if let desc = punctuation.descriptor(for: face),
                   let full = PingFangPunctuation.applyInPlace(&working, descriptor: desc) {
                    fullHmtx = full
                    modified.formUnion(["hhea", "hmtx", "glyf", "loca", "head", "hdmx"].filter { working[$0] != nil })
                }
                var edits = [String: Data]()
                for tag in modified {
                    if let updated = working[tag],
                       let origRange = face.tables[tag],
                       updated != Data(source.bytes[origRange]) {
                        edits[tag] = updated
                    }
                }
                entry = (edits, fullHmtx)
                cache[key] = entry
            }
            guard !entry.edits.isEmpty else { return [:] }
            var faceEdits = entry.edits
            if !isDotUI, let fullHmtx = entry.fullHmtx {
                if let origRange = face.tables["hmtx"], fullHmtx == Data(source.bytes[origRange]) {
                    faceEdits.removeValue(forKey: "hmtx")
                } else {
                    faceEdits["hmtx"] = fullHmtx
                }
            }
            return faceEdits
        }
        guard changes.contains(where: { !$0.isEmpty }) else { return nil }
        var writer = TrueTypeWriter(faceCount: source.faces.count, sourceSize: source.bytes.count)
        for (face, edits) in zip(source.faces, changes) {
            try writer.append(face, in: source.bytes, replacing: edits, preservingAxes: true)
        }
        try writer.save(to: output)
        guard let faces = CTFontManagerCreateFontDescriptorsFromURL(output as CFURL),
              CFArrayGetCount(faces) >= source.faces.count else {
            try FileManager.default.removeItem(at: output)
            return nil
        }
        return Int64(writer.byteCount)
    }

    private static func isEmptyVariations(_ table: Data) -> Bool {
        guard table.count >= 22,
              let major = try? table.fontUInt16(0), major == 1,
              let minor = try? table.fontUInt16(2), minor == 0,
              let count = try? table.fontUInt16(12),
              let flags = try? table.fontUInt16(14) else { return false }
        let stride = (flags & 1) != 0 ? 4 : 2
        let end = 20 + (count + 1) * stride
        guard end <= table.count else { return false }
        return table[20..<(20 + stride)] == table[(end - stride)..<end]
    }

    private static func weightAxes(in source: TrueTypeFile) throws -> [Data] {
        let face = source.faces[0]
        guard let range = face.tables["gvar"] else { return [] }
        let data = source.bytes
        let start = range.lowerBound
        guard range.count >= 22, let fvar = face.tables["fvar"], fvar.count >= 16, let maxp = face.tables["maxp"],
              try data.fontUInt16(start + 12) == data.fontUInt16(maxp.lowerBound + 4) else {
            throw FontConversionError.invalid
        }
        if try data.fontUInt32(start + 16) == range.count,
           data[(start + 20)..<range.upperBound].allSatisfy({ $0 == 0 }) { return [] }
        let count = try data.fontUInt16(start + 4)
        let offset = try fvar.lowerBound + data.fontUInt16(fvar.lowerBound + 4)
        guard offset >= fvar.lowerBound + 16, (1...64).contains(count), try data.fontUInt16(fvar.lowerBound + 8) == count,
              try data.fontUInt16(fvar.lowerBound + 10) == 20, offset + 20 * count <= fvar.upperBound else {
            throw FontConversionError.invalid
        }
        let axes = stride(from: offset, to: offset + 20 * count, by: 20).map { data.subdata(in: $0..<($0 + 20)) }
        guard axes.contains(where: { $0.starts(with: "wght".utf8) }) else { throw FontConversionError.unsupported }
        return axes
    }

    fileprivate static func emptyVariations(count: Int, axes: Int) -> Data {
        let end = 20 + (count + 1) * 2
        var gvar = Data()
        gvar.append16(1, 0, axes, 0)
        gvar.append32(end)
        gvar.append16(count, 0)
        gvar.append32(end)
        gvar.append(Data(count: end - 20))
        return gvar
    }
}

private nonisolated struct PingFangFace {
    let prefix: String
    let region: String
    let modern: Bool

    static func layout(systemMajor: Int) -> [Self] {
        let regions = ["SC", "TC", "HK", "MO"]
        let ui = [".PingFang UI Text", ".PingFang UI Display", ".PingFang UI Watch Text", ".PingFang UI Watch Display"]
        let legacy = ["PingFang", ".PingFang", ".PingFang Watch"]
        let modern = systemMajor >= 26
        let prefixes = systemMajor >= 18 ? (ui + legacy) : legacy
        return prefixes.flatMap { prefix in
            let locales = modern && ui.contains(prefix) ? regions + ["JA"] : regions
            return locales.map { Self(prefix: prefix, region: $0, modern: modern) }
        }
    }

    func sourceFace(in source: TrueTypeFile) -> TrueTypeFile.Face {
        if !source.isCollection { return source.faces[0] }

        let regions = [region, region == "MO" ? "HK" : "SC", "SC", "TC", "HK"]
        let families = prefix == "PingFang" ? ["PingFang", ".PingFang"] : [".PingFang", "PingFang"]
        for locale in regions {
            for style in ["Regular", "Medium", "Light", "Semibold", "Thin", "Ultralight"] {
                for family in families {
                    let name = family + locale + "-" + style
                    if let face = source.faces.first(where: { $0.names[6] == name }) { return face }
                }
            }
        }

        return source.faces[0]
    }

    private var isUI: Bool { prefix.contains(" UI ") }
    private var fullName: String { prefix + " " + region }
    var postScript: String { fullName.replacingOccurrences(of: " ", with: "") }
    private var defaultWeight: Int { isUI ? (prefix.hasSuffix("Text") ? 501 : 499) : 500 }

    struct Instance {
        let name: String
        let weight: Int
        let id: Int

        init(_ name: String, _ weight: Int, _ id: Int) {
            self.name = name
            self.weight = weight
            self.id = id
        }
    }

    var instances: [Instance] {
        var list = [Instance("Regular", 400, 512), Instance("Ultralight", 100, 514),
                    Instance("Thin", 200, 516), Instance("Light", 300, 518),
                    Instance("Medium", 500, 520), Instance("Semibold", 600, 522)]
        if prefix != "PingFang" {
            list += [Instance("Bold", 700, 524), Instance("Heavy", 800, 526)]
        }
        if isUI { list.append(Instance("Default", defaultWeight, 532)) }
        return list
    }

    func tables(for face: TrueTypeFile.Face, in source: TrueTypeFile, axes: [Data], updatedMaxp: Data?,
                expectedNames: inout Set<String>) throws -> [String: Data] {
        let data = source.bytes
        guard let headRange = face.tables["head"], let osRange = face.tables["OS/2"],
              let maxp = face.tables["maxp"] else { throw FontConversionError.invalid }
        var head = data.subdata(in: headRange)
        head.put32(0, at: 8)
        head[45] &= 0xFC
        var os = data.subdata(in: osRange)
        if source.isCollection { os.put16(500, at: 4) }
        os[63] = (os[63] & ~0x21) | 0x40

        var result = ["head": head, "OS/2": os]
        var records = axes
        if records.isEmpty {

            let count = try updatedMaxp?.fontUInt16(4) ?? data.fontUInt16(maxp.lowerBound + 4)
            result["gvar"] = PingFangConverter.emptyVariations(count: count, axes: 3)
            for tag in ["WDTH", "wght", "HGHT"] {
                let weight = tag == "wght"
                var axis = Data(tag.utf8)
                axis.append32((weight ? 100 : 1) << 16)
                axis.append32((weight ? defaultWeight : 500) << 16)
                axis.append32((weight ? (prefix == "PingFang" ? 600 : 900) : 1000) << 16)
                axis.append16(weight ? 0 : 1, 0)
                records.append(axis)
            }
        }
        let styles = instances
        var style = isUI ? "Default" : "Medium"
        var weightBounds: (low: Int, base: Int, high: Int)?
        if let weight = axes.first(where: { $0.starts(with: "wght".utf8) }) {
            let low = try weight.fontUInt32(4), base = try weight.fontUInt32(8), high = try weight.fontUInt32(12)
            guard low <= base, base <= high, high <= 1000 << 16 else { throw FontConversionError.invalid }
            weightBounds = (low, base, high)

            style = styles.first { $0.name != "Default" && ($0.weight << 16) == base }?.name
                ?? (isUI ? "Default" : "Medium")
        }
        expectedNames.formUnion(styles.map { postScript + "-" + $0.name })
        var names = face.names
        var stat = Data(), fvar = Data()
        stat.append16(1, 2, 8, records.count)
        stat.append32(20)
        stat.append32(0)
        stat.append32(0)
        stat.append16(2)
        fvar.append16(1, 0, 16, 2, records.count, 20, styles.count, 6 + 4 * records.count)
        for (index, var axis) in records.enumerated() {
            let tag = String(decoding: axis.prefix(4), as: UTF8.self)
            names[256 + index] = ["WDTH": "Width", "wght": "Weight", "HGHT": "Height"][tag] ?? tag
            axis.put16(256 + index, at: 18)
            stat.append(axis.prefix(4))
            stat.append16(256 + index, index)
            fvar.append(axis)
        }
        var usedWeights = Set<Int>()
        for instance in styles {
            fvar.append16(instance.id, 0)
            for axis in records {
                if axis.starts(with: "wght".utf8) {
                    var coord: Int
                    if instance.name == style {
                        coord = try axis.fontUInt32(8)
                    } else if let bounds = weightBounds {
                        let target = instance.weight << 16
                        coord = min(bounds.high, max(bounds.low, target))
                        let step = target >= bounds.high ? -1 : 1
                        while usedWeights.contains(coord) {
                            let next = coord + step
                            if next < bounds.low || next > bounds.high { break }
                            coord = next
                        }
                    } else {
                        coord = instance.weight << 16
                    }
                    usedWeights.insert(coord)
                    fvar.append32(coord)
                } else {
                    fvar.append32(try axis.fontUInt32(8))
                }
            }
            fvar.append16(instance.id + 1)
        }
        result["name"] = try nameTable(from: names, style: style, styles: styles)
        result["STAT"] = stat
        result["fvar"] = fvar
        return result
    }

    private func nameTable(from original: [Int: String], style: String, styles: [Instance]) throws -> Data {
        var names = original
        let grouped = modern && isUI
        let variant = prefix.hasSuffix("Text") ? "Text" : "Display"
        names[1] = grouped ? String(prefix.dropLast(variant.count)) + region : fullName
        names[2] = grouped ? style + variant : style
        names[3] = postScript + "-" + style + ";" + (original[6] ?? "")
        names[4] = fullName
        names[5] = original[5] ?? "Version 1.0"
        names[6] = postScript + "-" + style
        for instance in styles {
            names[instance.id] = instance.name
            names[instance.id + 1] = postScript + "-" + instance.name
        }
        var table = Data()
        var strings = Data()
        table.append16(0, names.count, 6 + 12 * names.count)
        for (id, value) in names.sorted(by: { $0.key < $1.key }) {
            let length = value.utf16.count * 2
            guard strings.count + length <= 65535 else { throw FontConversionError.invalid }
            table.append16(3, 1, 0x409, id, length, strings.count)
            for unit in value.utf16 { strings.append16(Int(unit)) }
        }
        table.append(strings)
        return table
    }
}
