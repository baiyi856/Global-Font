import CoreText
import Foundation

nonisolated enum TrueTypeSubset {
    enum SubsetError: Error {
        case invalid
        case noGlyphs
    }

    enum GlyphSet { case all, latin, clock, nonCJK, battery }

    private static func isLatin(_ cp: UInt32) -> Bool {
        (0x21...0x7E).contains(cp) || (0xC0...0x24F).contains(cp) || (0x1E00...0x1EFF).contains(cp)
    }

    static func isCJKOrFullWidth(_ cp: UInt32) -> Bool {
        switch cp {
        case 0x2E80...0x2FFF,
             0x3000...0x3002, 0x3004...0x303F,
             0x3040...0x33FF,
             0x3400...0x9FFF,
             0xF900...0xFAFF,
             0xFE10...0xFE6F,
             0xFF01...0xFF65, 0xFFE0...0xFFEE,
             0x20000...0x323AF:
            return true
        default:
            return false
        }
    }

    static func hasCJKOrFullWidth(_ data: Data) -> Bool {
        guard let first = try? data.fontFaceOffsets().first,
              let tables = try? data.fontTableRanges(at: first),
              let cmap = tables["cmap"] else { return false }
        let cmapBytes = [UInt8](data[cmap])
        return cmapMapping(cmapBytes, 0..<cmapBytes.count).keys.contains(where: isCJKOrFullWidth)
    }

    static func subset(from data: Data, matching target: Data, glyphs: GlyphSet) throws -> Data {
        let bytes = [UInt8](data)
        let source = try face(bytes, at: bytes.fontFaceOffsets()[0])
        let template = [UInt8](target)
        let excludeCJK = glyphs == .latin || glyphs == .nonCJK
        var wanted = Set<UInt32>()
        for base in try template.fontFaceOffsets() {
            let tables = try template.fontTableRanges(at: base)
            guard let cmap = tables["cmap"] else { throw SubsetError.invalid }
            for cp in cmapMapping(template, cmap).keys where !excludeCJK || !isCJKOrFullWidth(cp) {
                wanted.insert(cp)
            }
        }
        let selected = source.mapping.filter { cp, gid in
            guard wanted.contains(cp), source.hasOutline(gid) else { return false }
            switch glyphs {
            case .all: return true
            case .clock: return (0x30...0x39).contains(cp) || cp == 0x3A
            case .battery: return (0x30...0x39).contains(cp) || cp == 0x25 || cp == 0x2B
            case .latin: return isLatin(cp)
            case .nonCJK: return !isCJKOrFullWidth(cp)
            }
        }
        guard !selected.isEmpty else { throw SubsetError.noGlyphs }
        let tables = try rebuild(source, selected: selected, fallback: nil)
        guard let result = fontpatch_pack([tables], false) else { throw SubsetError.invalid }
        return result
    }

    static func latinOutlines(at url: URL, matching target: Data) throws -> Data {
        let template = try face([UInt8](target), at: 0)
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let first = descriptors.first else { throw FontConversionError.unreadable }
        let font = CTFontCreateWithFontDescriptor(first, CGFloat(template.units), nil)
        var glyf = Data(), loca = Data(count: 4), hmtx = Data(count: 4)
        var mapping = [UInt32: Int]()
        var maxPoints = 0, maxContours = 0

        func appendCubic(_ p0: CGPoint, _ c1: CGPoint, _ c2: CGPoint, _ p3: CGPoint,
                         depth: Int, points: inout [CGPoint], flags: inout [UInt8]) {
            let ex = p3.x - 3 * c2.x + 3 * c1.x - p0.x
            let ey = p3.y - 3 * c2.y + 3 * c1.y - p0.y
            let err = hypot(ex, ey) / 20.7846
            if err <= 1.0 || depth >= 4 {
                let q = CGPoint(
                    x: (3 * (c1.x + c2.x) - (p0.x + p3.x)) * 0.25,
                    y: (3 * (c1.y + c2.y) - (p0.y + p3.y)) * 0.25
                )
                points.append(contentsOf: [q, p3])
                flags.append(contentsOf: [0, 1])
                return
            }
            func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
                CGPoint(x: (a.x + b.x) * 0.5, y: (a.y + b.y) * 0.5)
            }
            let l1 = mid(p0, c1), c12 = mid(c1, c2), r2 = mid(c2, p3)
            let l2 = mid(l1, c12), r1 = mid(c12, r2), m = mid(l2, r1)
            appendCubic(p0, l1, l2, m, depth: depth + 1, points: &points, flags: &flags)
            appendCubic(m, r1, r2, p3, depth: depth + 1, points: &points, flags: &flags)
        }

        for cp in template.mapping.keys.sorted() where isLatin(cp) {
            var char = UniChar(cp), glyph = CGGlyph()
            guard CTFontGetGlyphsForCharacters(font, &char, &glyph, 1), glyph != 0,
                  let path = CTFontCreatePathForGlyph(font, glyph, nil), !path.isEmpty else { continue }
            var points = [CGPoint](), flags = [UInt8](), ends = [Int]()
            var contourStart = 0
            path.applyWithBlock { element in
                let p = element.pointee
                switch p.type {
                case .moveToPoint:
                    if points.count > contourStart {
                        ends.append(points.count - 1)
                    }
                    contourStart = points.count
                    points.append(p.points[0]); flags.append(1)
                case .addLineToPoint:
                    points.append(p.points[0]); flags.append(1)
                case .addQuadCurveToPoint:
                    points.append(contentsOf: [p.points[0], p.points[1]])
                    flags.append(contentsOf: [0, 1])
                case .addCurveToPoint:
                    let start = points.last ?? p.points[0]
                    appendCubic(start, p.points[0], p.points[1], p.points[2],
                                depth: 0, points: &points, flags: &flags)
                case .closeSubpath:
                    if points.count > contourStart {
                        ends.append(points.count - 1)
                        contourStart = points.count
                    }
                @unknown default:
                    break
                }
            }
            if points.count > contourStart {
                ends.append(points.count - 1)
            }
            guard !points.isEmpty, !ends.isEmpty, points.count <= 65535, ends.count <= 32767,
                  ends.last == points.count - 1 else { continue }
            let xs = points.compactMap { Int16(exactly: $0.x.rounded()) }
            let ys = points.compactMap { Int16(exactly: $0.y.rounded()) }
            let width = CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, nil, 1)
            guard xs.count == points.count, ys.count == points.count,
                  let advance = UInt16(exactly: width.rounded()), let left = xs.min(),
                  let bottom = ys.min(), let right = xs.max(), let top = ys.max() else { continue }
            mapping[cp] = mapping.count + 1
            maxPoints = max(maxPoints, points.count)
            maxContours = max(maxContours, ends.count)
            loca.append32(glyf.count)
            hmtx.append16(Int(advance), Int(left))
            glyf.append16(ends.count, Int(left), Int(bottom), Int(right), Int(top))
            for end in ends { glyf.append16(end) }
            glyf.append16(0)
            glyf.append(contentsOf: flags)
            for axis in [xs, ys] {
                var previous = 0
                for value in axis {
                    let delta = Int(value) - previous
                    guard Int16(exactly: delta) != nil else { throw FontConversionError.invalid }
                    glyf.append16(delta)
                    previous = Int(value)
                }
            }
            while glyf.count % 4 != 0 { glyf.append(0) }
        }
        guard !mapping.isEmpty else { throw FontConversionError.unreadable }
        loca.append32(glyf.count)
        var tables = template.tables.filter { ["head", "hhea", "maxp", "name", "OS/2"].contains($0.key) }
            .mapValues { Data(target[$0]) }
        guard let maxp = tables["maxp"], maxp.count >= 32 else { throw FontConversionError.invalid }
        tables["head"]?.put16(1, at: 50)
        tables["hhea"]?.put16(mapping.count + 1, at: 34)
        tables["maxp"]?.put16(mapping.count + 1, at: 4)
        tables["maxp"]?.put16(maxPoints, at: 6)
        tables["maxp"]?.put16(maxContours, at: 8)
        tables["glyf"] = glyf
        tables["loca"] = loca
        tables["hmtx"] = hmtx
        tables["cmap"] = Data(buildCmap12(mapping))
        guard let result = fontpatch_pack([tables], false) else { throw FontConversionError.unreadable }
        return result
    }

    static func fillMissing(in adapted: Data, from template: Data, excludingCJK: Bool = false) throws -> Data {
        let bytes = [UInt8](adapted), original = [UInt8](template)
        let bases = try bytes.fontFaceOffsets(), templates = try original.fontFaceOffsets()
        guard bases.count == templates.count else { throw SubsetError.invalid }
        let isCollection = template.starts(with: "ttcf".utf8)
        let pairs = try zip(bases, templates).map { base, target -> (GlyphSource, GlyphSource) in
            let source = try face(bytes, at: base)
            var fallback = try face(original, at: target)
            guard source.units == fallback.units else { throw SubsetError.invalid }
            if excludingCJK {
                fallback = fallback.filteringCodepoints { !isCJKOrFullWidth($0) }
            }
            return (source, fallback)
        }
        let faces = try pairs.map { source, fallback -> [String: Data] in
            let selected = excludingCJK ? source.mapping.filter { !isCJKOrFullWidth($0.key) } : source.mapping
            return try rebuild(source, selected: selected, fallback: fallback)
        }
        guard let result = fontpatch_pack(faces, isCollection) else {
            throw SubsetError.invalid
        }

        if isCollection, result.count > template.count, pairs.count > 1 {
            var donorByUPM = [Int: GlyphSource]()
            for (_, fallback) in pairs where donorByUPM[fallback.units] == nil {
                donorByUPM[fallback.units] = fallback
            }
            let compactFaces = try pairs.map { source, fallback -> [String: Data] in
                let selected = excludingCJK ? source.mapping.filter { !isCJKOrFullWidth($0.key) } : source.mapping
                let donor = donorByUPM[fallback.units] ?? fallback
                return try rebuild(source, selected: selected, fallback: donor, identitySource: fallback)
            }
            if let compact = fontpatch_pack(compactFaces, true), compact.count < result.count {
                return compact
            }
        }
        return result
    }

    private static func cmapMapping(_ b: [UInt8], _ cmap: Range<Int>) -> [UInt32: Int] {
        guard cmap.lowerBound + 4 <= cmap.upperBound,
              let count = be16(b, cmap.lowerBound + 2) else { return [:] }
        var best12: [UInt32: Int] = [:]
        var best4: [UInt32: Int] = [:]
        for i in 0..<count {
            let r = cmap.lowerBound + 4 + i * 8
            guard r + 8 <= cmap.upperBound,
                  let platform = be16(b, r), let encoding = be16(b, r + 2),
                  let subOff = be32(b, r + 4) else { continue }
            let sub = cmap.lowerBound + subOff
            guard sub + 2 <= cmap.upperBound, let format = be16(b, sub) else { continue }
            let isUnicode = platform == 0 || (platform == 3 && (encoding == 10 || encoding == 1 || encoding == 0))
            guard isUnicode else { continue }
            if format == 12, best12.isEmpty, sub + 16 <= cmap.upperBound,
               let nGroups = be32(b, sub + 12), sub + 16 + nGroups * 12 <= cmap.upperBound {
                for g in 0..<nGroups {
                    let o = sub + 16 + g * 12
                    guard let s = be32(b, o), let e = be32(b, o + 4), let gid = be32(b, o + 8),
                          s <= e, e <= 0x10FFFF, gid + (e - s) <= 65535 else { continue }
                    for cp in s...e where gid + cp - s > 0 { best12[UInt32(cp)] = gid + (cp - s) }
                }
            } else if format == 4, best4.isEmpty, sub + 14 <= cmap.upperBound,
                      let segCountX2 = be16(b, sub + 6), segCountX2 > 0 {
                let segCount = segCountX2 / 2
                let endCodes = sub + 14
                let startCodes = endCodes + segCountX2 + 2
                let deltas = startCodes + segCountX2
                let rangeOffsets = deltas + segCountX2
                guard rangeOffsets + segCountX2 <= cmap.upperBound else { continue }
                for s in 0..<segCount {
                    guard let end = be16(b, endCodes + s * 2),
                          let start = be16(b, startCodes + s * 2),
                          let delta = be16(b, deltas + s * 2),
                          let ro = be16(b, rangeOffsets + s * 2), start <= end, start != 0xFFFF else { continue }
                    for c in start...min(end, 0xFFFE) {
                        var gid = 0
                        if ro == 0 {
                            gid = (c + delta) & 0xFFFF
                        } else {
                            let addr = rangeOffsets + s * 2 + ro + (c - start) * 2
                            if addr + 2 <= cmap.upperBound, let raw = be16(b, addr), raw != 0 {
                                gid = (raw + delta) & 0xFFFF
                            }
                        }
                        if gid != 0 { best4[UInt32(c)] = gid }
                    }
                }
            }
        }
        return best12.merging(best4) { preferred, _ in preferred }
    }

    private static func buildCmap12(_ mapping: [UInt32: Int]) -> [UInt8] {
        var groups: [(UInt32, UInt32, Int)] = []
        for (cp, gid) in mapping.sorted(by: { $0.key < $1.key }) {
            if var last = groups.last, cp == last.1 + 1, gid == last.2 + Int(cp - last.0) {
                last.1 = cp
                groups[groups.count - 1] = last
            } else {
                groups.append((cp, cp, gid))
            }
        }
        let subLen = 16 + groups.count * 12
        var out: [UInt8] = []
        out.append(contentsOf: [0, 0, 0, 2])
        for (p, e) in [(0, 4), (3, 10)] {
            out.append(contentsOf: [0, UInt8(p), 0, UInt8(e), 0, 0, 0, 20])
        }
        out.append(contentsOf: [0, 12, 0, 0])
        out.append(contentsOf: bytes32(subLen))
        out.append(contentsOf: [0, 0, 0, 0])
        out.append(contentsOf: bytes32(groups.count))
        for (s, e, gid) in groups {
            out.append(contentsOf: bytes32(Int(s))); out.append(contentsOf: bytes32(Int(e))); out.append(contentsOf: bytes32(gid))
        }
        return out
    }

    private struct GlyphSource {
        let b: [UInt8]
        let tables: [String: Range<Int>]
        let numGlyphs: Int
        let longLoca: Bool
        let glyf: Range<Int>
        let loca: Range<Int>

        let mapping: [UInt32: Int]
        let units: Int

        func filteringCodepoints(_ predicate: (UInt32) -> Bool) -> GlyphSource {
            GlyphSource(b: b, tables: tables, numGlyphs: numGlyphs, longLoca: longLoca,
                        glyf: glyf, loca: loca, mapping: mapping.filter { predicate($0.key) }, units: units)
        }

        func hasOutline(_ gid: Int) -> Bool {
            let (start, end) = range(gid)
            guard end - start >= 10, s16(b, start) != 0,
                  let xMin = s16(b, start + 2), let yMin = s16(b, start + 4),
                  let xMax = s16(b, start + 6), let yMax = s16(b, start + 8) else { return false }
            return xMax > xMin && yMax > yMin
        }

        func range(_ gid: Int) -> (Int, Int) {
            let start: Int
            let end: Int
            if longLoca {
                start = be32(b, loca.lowerBound + gid * 4) ?? 0
                end = be32(b, loca.lowerBound + (gid + 1) * 4) ?? start
            } else {
                start = (be16(b, loca.lowerBound + gid * 2) ?? 0) * 2
                end = (be16(b, loca.lowerBound + (gid + 1) * 2) ?? 0) * 2
            }
            return (glyf.lowerBound + start, glyf.lowerBound + min(max(end, start), glyf.count))
        }

        func metric(_ gid: Int) -> (Int, Int) {
            guard let hhea = tables["hhea"], let hmtx = tables["hmtx"],
                  let numberOfHMetrics = be16(b, hhea.lowerBound + 34), numberOfHMetrics > 0 else {
                return (0, 0)
            }
            if gid < numberOfHMetrics {
                let advance = be16(b, hmtx.lowerBound + gid * 4) ?? 0
                let lsb = s16(b, hmtx.lowerBound + gid * 4 + 2) ?? 0
                return (advance, lsb)
            }
            let advance = be16(b, hmtx.lowerBound + (numberOfHMetrics - 1) * 4) ?? 0
            let off = hmtx.lowerBound + numberOfHMetrics * 4 + (gid - numberOfHMetrics) * 2
            return (advance, s16(b, off) ?? 0)
        }
    }

    private static func face(_ b: [UInt8], at base: Int) throws -> GlyphSource {
        let tables = try b.fontTableRanges(at: base)
        guard let head = tables["head"], let hhea = tables["hhea"], let maxp = tables["maxp"],
              let hmtx = tables["hmtx"], let glyf = tables["glyf"], let loca = tables["loca"],
              head.count >= 54, hhea.count >= 36, maxp.count >= 6, hmtx.count >= 4 else {
            throw SubsetError.invalid
        }
        guard let numGlyphs = be16(b, maxp.lowerBound + 4), numGlyphs > 0,
              let numberOfHMetrics = be16(b, hhea.lowerBound + 34), numberOfHMetrics > 0,
              numberOfHMetrics <= numGlyphs, hmtx.count >= (numberOfHMetrics + numGlyphs) * 2,
              let units = be16(b, head.lowerBound + 18), units > 0, let cmap = tables["cmap"] else { throw SubsetError.invalid }
        let longLoca = (s16(b, head.lowerBound + 50) ?? 0) == 1
        let entry = longLoca ? 4 : 2
        guard loca.count >= (numGlyphs + 1) * entry else { throw SubsetError.invalid }
        var previous = 0
        for index in 0...numGlyphs {
            let offset = loca.lowerBound + index * entry
            guard let value = longLoca ? be32(b, offset) : be16(b, offset).map({ $0 * 2 }),
                  value >= previous, value <= glyf.count else { throw SubsetError.invalid }
            previous = value
        }
        let mapping = cmapMapping(b, cmap)
        guard !mapping.isEmpty, mapping.values.allSatisfy({ $0 > 0 && $0 < numGlyphs }) else { throw SubsetError.invalid }
        return GlyphSource(b: b, tables: tables, numGlyphs: numGlyphs, longLoca: longLoca,
                           glyf: glyf, loca: loca, mapping: mapping, units: units)
    }

    private struct Glyph: Hashable {
        let fallback: Bool
        let id: Int
    }

    private static func rebuild(
        _ source: GlyphSource, selected: [UInt32: Int], fallback: GlyphSource?,
        identitySource: GlyphSource? = nil
    ) throws -> [String: Data] {
        var ids = [Glyph: Int]()
        var queue = [Glyph]()
        func enqueue(_ id: Int, fallback: Bool) throws -> Int {
            let key = Glyph(fallback: fallback, id: id)
            if let index = ids[key] { return index }
            guard queue.count < 65535 else { throw SubsetError.invalid }
            let index = queue.count
            ids[key] = index
            queue.append(key)
            return index
        }

        _ = try enqueue(0, fallback: false)
        var mapping = [UInt32: Int]()
        for cp in (fallback?.mapping ?? selected).keys.sorted() {
            if let id = selected[cp], source.hasOutline(id) {
                mapping[cp] = try enqueue(id, fallback: false)
            } else if let id = fallback?.mapping[cp] {
                mapping[cp] = try enqueue(id, fallback: true)
            } else {
                throw SubsetError.invalid
            }
        }
        var glyf = Data(), loca = Data(), hmtx = Data()
        var index = 0
        while index < queue.count {
            let key = queue[index]
            let font = key.fallback ? (fallback ?? source) : source
            guard key.id < font.numGlyphs else { throw SubsetError.invalid }
            let (advance, bearing) = font.metric(key.id)
            hmtx.append16(advance, bearing)
            loca.append32(glyf.count)
            let (start, end) = font.range(key.id)
            var glyph = Array(font.b[start..<end])
            if !glyph.isEmpty {
                guard glyph.count >= 10, let contours = s16(glyph, 0) else { throw SubsetError.invalid }
                if contours < 0 {
                    var offset = 10
                    while true {
                        guard let flags = be16(glyph, offset), let child = be16(glyph, offset + 2),
                              offset + componentRecordLength(flags) <= glyph.count else { throw SubsetError.invalid }
                        let newID = try enqueue(child, fallback: key.fallback)
                        put16(&glyph, offset + 2, newID)

                        put16(&glyph, offset, flags & ~0x0100)
                        offset += componentRecordLength(flags)
                        if flags & 0x20 == 0 { break }
                    }
                    glyph.removeSubrange(offset...)
                } else if key.fallback {
                    let offset = 10 + contours * 2
                    guard let length = be16(glyph, offset), offset + 2 + length <= glyph.count else {
                        throw SubsetError.invalid
                    }
                    glyph.removeSubrange((offset + 2)..<(offset + 2 + length))
                    put16(&glyph, offset, 0)
                }
                glyf.append(contentsOf: glyph)
                while glyf.count % 4 != 0 { glyf.append(0) }
            }
            index += 1
        }
        loca.append32(glyf.count)
        var tables = [String: Data]()
        for tag in ["head", "hhea", "maxp", "gasp"] {
            if let range = source.tables[tag] { tables[tag] = Data(source.b[range]) }
        }

        let identity = identitySource ?? fallback ?? source
        for tag in ["name", "OS/2"] {
            guard let range = identity.tables[tag] else { throw SubsetError.invalid }
            tables[tag] = Data(identity.b[range])
        }
        if let metaSource = identitySource ?? fallback {
            for tag in ["fvar", "avar", "STAT", "trak", "meta"] {
                if let range = metaSource.tables[tag] { tables[tag] = Data(metaSource.b[range]) }
            }
            if let marker = source.tables["CYAN"] { tables["CYAN"] = Data(source.b[marker]) }
        }
        guard var head = tables["head"], var hhea = tables["hhea"], var maxp = tables["maxp"] else {
            throw SubsetError.invalid
        }
        head.put32(0, at: 8)
        head.replaceSubrange(50..<52, with: [0, 1])
        hhea.replaceSubrange(34..<36, with: bytes16(queue.count))
        maxp.replaceSubrange(4..<6, with: bytes16(queue.count))
        if let fallback, let range = fallback.tables["maxp"], range.count >= 32, maxp.count >= 32 {
            for offset in [6, 8, 10, 12, 28, 30] {
                if let value = be16(fallback.b, range.lowerBound + offset),
                   value > (try maxp.fontUInt16(offset)) {
                    maxp.replaceSubrange(offset..<offset+2, with: bytes16(value))
                }
            }
        }
        if let fvar = tables["fvar"] {

            var gvar = Data()
            let end = 20 + (queue.count + 1) * 2
            gvar.append16(1, 0, try fvar.fontUInt16(8), 0)
            gvar.append32(end)
            gvar.append16(queue.count, 0)
            gvar.append32(end)
            gvar.append(Data(count: end - 20))
            tables["gvar"] = gvar
        }
        var post = Data(count: 32)
        if let range = identity.tables["post"], range.count >= 32 {
            post = Data(identity.b[range.prefix(32)])
        }
        post.put32(0x00030000, at: 0)
        tables["post"] = post
        tables["head"] = head
        tables["hhea"] = hhea
        tables["maxp"] = maxp
        tables["glyf"] = glyf
        tables["loca"] = loca
        tables["hmtx"] = hmtx
        tables["cmap"] = Data(buildCmap12(mapping))
        return tables
    }

    private static func componentRecordLength(_ flags: Int) -> Int {
        var len = 4 + ((flags & 0x0001) != 0 ? 4 : 2)
        if (flags & 0x0008) != 0 { len += 2 }
        else if (flags & 0x0040) != 0 { len += 4 }
        else if (flags & 0x0080) != 0 { len += 8 }
        return len
    }

    private static func be16(_ b: [UInt8], _ o: Int) -> Int? {
        guard o >= 0, o + 2 <= b.count else { return nil }
        return Int(b[o]) << 8 | Int(b[o + 1])
    }
    private static func s16(_ b: [UInt8], _ o: Int) -> Int? {
        guard let v = be16(b, o) else { return nil }
        return v >= 0x8000 ? v - 0x10000 : v
    }
    private static func be32(_ b: [UInt8], _ o: Int) -> Int? {
        guard o >= 0, o + 4 <= b.count else { return nil }
        return Int(b[o]) << 24 | Int(b[o + 1]) << 16 | Int(b[o + 2]) << 8 | Int(b[o + 3])
    }
    private static func bytes16(_ v: Int) -> [UInt8] { [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
    private static func bytes32(_ v: Int) -> [UInt8] {
        [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }
    private static func put16(_ b: inout [UInt8], _ o: Int, _ v: Int) {
        guard o >= 0, o + 2 <= b.count else { return }
        b[o] = UInt8((v >> 8) & 0xFF); b[o + 1] = UInt8(v & 0xFF)
    }
}
