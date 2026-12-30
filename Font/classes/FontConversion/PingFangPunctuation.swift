import CoreText
import Foundation

nonisolated struct PingFangPunctuation {
    private let descriptors: [String: CTFontDescriptor]
    private static let characters = Array("，。、：；！？".utf16)

    init(url: URL) {
        let list = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] ?? []
        var byName = [String: CTFontDescriptor]()
        for descriptor in list {
            if let name = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String {
                byName[name] = descriptor
            }
        }
        descriptors = byName
    }

    func descriptor(for face: TrueTypeFile.Face) -> CTFontDescriptor? {
        if let name = face.names[6] {
            if let exact = descriptors[name] { return exact }
            if let ci = descriptors.first(where: { $0.key.caseInsensitiveCompare(name) == .orderedSame })?.value {
                return ci
            }
        }
        return descriptors.count == 1 ? descriptors.values.first : nil
    }

    static func applyInPlace(_ tables: inout [String: Data], descriptor: CTFontDescriptor) -> Data? {
        guard let head = tables["head"], head.count >= 54,
              let maxp = tables["maxp"], maxp.count >= 6,
              var hhea = tables["hhea"], hhea.count >= 36,
              let rawHmtx = tables["hmtx"],
              let rawLoca = tables["loca"],
              let rawGlyf = tables["glyf"],
              tables["sbix"] == nil, tables["CBDT"] == nil,
              let em = try? head.fontUInt16(18), (16...16384).contains(em),
              let format = try? head.fontUInt16(50), format <= 1,
              let count = try? maxp.fontUInt16(4), count > 0,
              var hmtx = try? longMetrics(rawHmtx, header: hhea, count: count) else { return nil }

        let font = CTFontCreateWithFontDescriptor(descriptor, 17, nil)
        guard CTFontGetGlyphCount(font) <= count else { return nil }

        var hanChar: [UniChar] = [0x4E2D]
        var hanGID: CGGlyph = 0
        _ = CTFontGetGlyphsForCharacters(font, &hanChar, &hanGID, 1)
        let hanAdvance = (hanGID != 0 && Int(hanGID) < count)
            ? ((try? hmtx.fontUInt16(Int(hanGID) * 4)) ?? em)
            : em

        var ids = [CGGlyph](repeating: 0, count: characters.count)
        _ = CTFontGetGlyphsForCharacters(font, characters, &ids, characters.count)
        let alternates = existingAlternates(descriptor, ids: ids)

        let stride = format == 1 ? 4 : 2
        guard rawLoca.count >= (count + 1) * stride else { return nil }
        func offset(_ index: Int) throws -> Int {
            try format == 1 ? rawLoca.fontUInt32(index * 4) : 2 * rawLoca.fontUInt16(index * 2)
        }
        guard let end = try? offset(count), end <= rawGlyf.count else { return nil }

        var fullHmtx = hmtx
        var shiftedOutlines = [Int: Data]()
        var changedAdvances = [Int: Int]()
        let threshold = min(em / 2 + em / 16, max(1, hanAdvance * 3 / 4))
        let leftMargin = max(1, em / 24)

        let rightMargin = max(1, em / 10)

        func shrinkGlyph(_ gid: Int, targetAdvance: Int, updateFullBearingOnly: Bool) {
            guard gid > 0, gid < count,
                  let width = try? hmtx.fontUInt16(gid * 4), width > 0,
                  let a = try? offset(gid), let b = try? offset(gid + 1),
                  a + 10 <= b, b <= end else { return }
            let outline = rawGlyf.subdata(in: a..<b)
            guard let rawLeft = try? outline.fontUInt16(2),
                  let rawRight = try? outline.fontUInt16(6),
                  let rawBearing = try? hmtx.fontUInt16(gid * 4 + 2) else { return }
            let ink = Int(Int16(bitPattern: UInt16(rawRight))) - Int(Int16(bitPattern: UInt16(rawLeft)))
            guard ink > 0 else { return }
            var bearing = Int(Int16(bitPattern: UInt16(rawBearing)))
            if bearing + ink + rightMargin > targetAdvance, bearing > leftMargin {
                let shift = min(bearing - leftMargin, (bearing + ink + rightMargin) - targetAdvance)
                if shift > 0, let shifted = shiftSimpleGlyphX(outline, by: -shift) {
                    shiftedOutlines[gid] = shifted
                    bearing -= shift
                }
            }
            let newAdvance = max(targetAdvance, bearing + ink + rightMargin)
            guard newAdvance != width, newAdvance <= 65535 else { return }
            let encodedBearing = Int(UInt16(bitPattern: Int16(clamping: bearing)))
            hmtx.put16(newAdvance, at: gid * 4)
            hmtx.put16(encodedBearing, at: gid * 4 + 2)
            if updateFullBearingOnly {
                fullHmtx.put16(encodedBearing, at: gid * 4 + 2)
            } else {
                fullHmtx.put16(newAdvance, at: gid * 4)
                fullHmtx.put16(encodedBearing, at: gid * 4 + 2)
            }
            changedAdvances[gid] = newAdvance
        }

        for raw in Set(ids) where raw != 0 && Int(raw) < count {
            let gid = Int(raw)
            guard let width = try? hmtx.fontUInt16(gid * 4) else { continue }
            let target = width > threshold ? max(1, width - em / 2) : width
            shrinkGlyph(gid, targetAdvance: target, updateFullBearingOnly: true)
            if width > threshold, let alts = alternates[raw] {
                for alt in alts where alt != 0 && Int(alt) != gid && Int(alt) < count {
                    shrinkGlyph(Int(alt), targetAdvance: target, updateFullBearingOnly: false)
                }
            }
        }

        guard !changedAdvances.isEmpty else { return nil }

        if !shiftedOutlines.isEmpty {
            var newGlyf = Data(capacity: end)
            var newOffsets = [Int](repeating: 0, count: count + 1)
            var cursor = 0
            for i in 0..<count {
                guard let a = try? offset(i), let b = try? offset(i + 1) else { return nil }
                newOffsets[i] = cursor
                if let replaced = shiftedOutlines[i] {
                    newGlyf.append(replaced)
                    cursor += replaced.count
                } else if b > a {
                    newGlyf.append(rawGlyf[a..<b])
                    cursor += (b - a)
                }
            }
            newOffsets[count] = cursor
            if end < rawGlyf.count {
                newGlyf.append(rawGlyf[end..<rawGlyf.count])
            }
            let useLongLoca = format == 1 || cursor / 2 > 65535 || newOffsets.contains { $0 % 2 != 0 }
            var newLoca = Data(capacity: (count + 1) * (useLongLoca ? 4 : 2))
            for off in newOffsets {
                if useLongLoca { newLoca.append32(off) } else { newLoca.append16(off / 2) }
            }
            if useLongLoca && format != 1 {
                var newHead = head
                newHead.put16(1, at: 50)
                tables["head"] = newHead
            }
            tables["glyf"] = newGlyf
            tables["loca"] = newLoca
        }

        hhea.put16(count, at: 34)
        tables["hhea"] = hhea
        tables["hmtx"] = hmtx

        if let oldHdmx = tables["hdmx"],
           let ver = try? oldHdmx.fontUInt16(0), ver == 0,
           let rows = try? oldHdmx.fontUInt16(2), rows <= 256,
           let size = try? oldHdmx.fontUInt32(4), size >= count + 2,
           8 + size * rows <= oldHdmx.count {
            var widths = oldHdmx
            for i in 0..<rows {
                let p = 8 + i * size
                let ppem = Int(widths[p])
                for (gid, adv) in changedAdvances {
                    widths[p + 2 + gid] = UInt8(clamping: (adv * ppem + em / 2) / em)
                }
            }
            tables["hdmx"] = widths
        }

        return fullHmtx
    }

    private static func existingAlternates(_ descriptor: CTFontDescriptor, ids: [CGGlyph]) -> [CGGlyph: Set<CGGlyph>] {
        let settings = [[kCTFontOpenTypeFeatureTag: "hwid" as Any, kCTFontOpenTypeFeatureValue: 1]]
        let enabled = CTFontDescriptorCreateCopyWithAttributes(
            descriptor, [kCTFontFeatureSettingsAttribute: settings] as CFDictionary
        )
        let ctFont = CTFontCreateWithFontDescriptor(enabled, 17, nil)
        var result = [CGGlyph: Set<CGGlyph>]()
        for (i, ch) in characters.enumerated() where ids[i] != 0 {
            let text = NSAttributedString(string: String(utf16CodeUnits: [ch], count: 1), attributes: [
                .init(kCTFontAttributeName as String): ctFont,
                .init(kCTLanguageAttributeName as String): "zh-Hans"
            ])
            let line = CTLineCreateWithAttributedString(text)
            if let run = (CTLineGetGlyphRuns(line) as? [CTRun])?.first, CTRunGetGlyphCount(run) == 1 {
                var glyph = CGGlyph(0)
                CTRunGetGlyphs(run, CFRange(location: 0, length: 1), &glyph)
                if glyph != 0 && glyph != ids[i] {
                    result[ids[i], default: []].insert(glyph)
                }
            }
        }
        return result
    }

    private static func shiftSimpleGlyphX(_ outline: Data, by dx: Int) -> Data? {
        guard dx != 0, outline.count >= 10 else { return nil }
        let base = outline.startIndex
        guard let rawContours = try? outline.fontUInt16(base) else { return nil }
        let contours = Int(Int16(bitPattern: UInt16(rawContours)))
        guard contours > 0 else { return nil }
        let endPtsEnd = base + 10 + contours * 2
        guard endPtsEnd + 2 <= outline.endIndex,
              let lastPt = try? outline.fontUInt16(endPtsEnd - 2),
              let instrLen = try? outline.fontUInt16(endPtsEnd) else { return nil }
        let points = lastPt + 1
        var p = endPtsEnd + 2 + instrLen
        guard p <= outline.endIndex else { return nil }

        var flags = [UInt8]()
        flags.reserveCapacity(points)
        while flags.count < points {
            guard p < outline.endIndex else { return nil }
            let fl = outline[p]; p += 1
            flags.append(fl)
            if fl & 0x08 != 0 {
                guard p < outline.endIndex else { return nil }
                let rep = Int(outline[p]); p += 1
                guard flags.count + rep <= points else { return nil }
                flags.append(contentsOf: repeatElement(fl & ~0x08, count: rep))
            }
        }
        var xs = [Int]()
        xs.reserveCapacity(points)
        var cur = 0
        for fl in flags {
            if fl & 0x02 != 0 {
                guard p < outline.endIndex else { return nil }
                let v = Int(outline[p]); p += 1
                cur += (fl & 0x10 != 0) ? v : -v
            } else if fl & 0x10 == 0 {
                guard p + 2 <= outline.endIndex, let raw = try? outline.fontUInt16(p) else { return nil }
                p += 2
                cur += Int(Int16(bitPattern: UInt16(raw)))
            }
            xs.append(cur)
        }
        let yData = outline[p..<outline.endIndex]
        var xMin = Int.max, xMax = Int.min
        for i in xs.indices {
            xs[i] += dx
            guard (Int(Int16.min)...Int(Int16.max)).contains(xs[i]) else { return nil }
            xMin = min(xMin, xs[i]); xMax = max(xMax, xs[i])
        }
        var out = Data()
        out.append16(contours,
                     Int(UInt16(bitPattern: Int16(xMin))),
                     (try? outline.fontUInt16(base + 4)) ?? 0,
                     Int(UInt16(bitPattern: Int16(xMax))),
                     (try? outline.fontUInt16(base + 8)) ?? 0)
        out.append(outline[(base + 10)..<endPtsEnd])
        out.append16(0)

        var newFlags = Data(capacity: points)
        var newX = Data()
        var prev = 0
        for i in 0..<points {
            var nf = flags[i] & 0x25
            if i == 0 { nf |= flags[i] & 0x40 }
            let delta = xs[i] - prev
            prev = xs[i]
            if delta == 0 {
                nf |= 0x10
            } else if (-255...255).contains(delta) {
                nf |= 0x02 | (delta > 0 ? 0x10 : 0)
                newX.append(UInt8(abs(delta)))
            } else {
                guard (Int(Int16.min)...Int(Int16.max)).contains(delta) else { return nil }
                newX.append16(Int(UInt16(bitPattern: Int16(delta))))
            }
            newFlags.append(nf)
        }
        out.append(newFlags)
        out.append(newX)
        out.append(yData)
        while out.count % 4 != 0 { out.append(0) }
        return out
    }

    private static func longMetrics(_ table: Data, header: Data, count: Int) throws -> Data {
        let n = try header.fontUInt16(34)
        guard (1...count).contains(n), table.count >= (n + count) * 2 else { throw FontConversionError.invalid }
        var out = Data(table.prefix(n * 4))
        let width = try table.fontUInt16(n * 4 - 4)
        for i in n..<count { out.append16(width, try table.fontUInt16((n + i) * 2)) }
        return out
    }
}
