// SPDX-License-Identifier: GPL-3.0-only

import Foundation

nonisolated enum FontMetricsPorter {
    final class ByteReader {
        let data: Data
        var offset: Int
        init(data: Data, offset: Int) {
            self.data = data
            self.offset = offset
        }
        func u8() -> Int { defer { offset += 1 }; return Int(data[data.startIndex + offset]) }
        func u16() -> Int { (u8() << 8) | u8() }
        func u32() -> Int { ((u8() << 24) | (u8() << 16) | (u8() << 8) | u8()) }
    }

    static func u16(_ data: inout Data, _ offset: Int, _ value: Int) {
        let i = data.startIndex + offset
        data[i] = UInt8((value >> 8) & 0xff)
        data[i + 1] = UInt8(value & 0xff)
    }

    static func u32(_ data: inout Data, _ offset: Int, _ value: Int) {
        let i = data.startIndex + offset
        data[i] = UInt8((value >> 24) & 0xff)
        data[i + 1] = UInt8((value >> 16) & 0xff)
        data[i + 2] = UInt8((value >> 8) & 0xff)
        data[i + 3] = UInt8(value & 0xff)
    }

    static func tag(_ data: Data, _ offset: Int) -> String {
        String(data: data[data.startIndex + offset..<data.startIndex + offset + 4], encoding: .ascii) ?? ""
    }

    static func firstFaceOffset(_ data: Data) -> Int {
        tag(data, 0) == "ttcf" ? ByteReader(data: data, offset: 12).u32() : 0
    }

    static func tableChecksum(_ data: Data) -> UInt32 {
        let bytes = [UInt8](data)
        var sum: UInt32 = 0
        var i = 0
        while i < bytes.count {
            var word: UInt32 = 0
            for j in 0..<4 { word = (word << 8) | (i + j < bytes.count ? UInt32(bytes[i + j]) : 0) }
            sum = sum &+ word
            i += 4
        }
        return sum
    }

    struct VerticalMetrics {
        var unitsPerEm: Int
        var ascent: Int
        var descent: Int
        var lineGap: Int
        var typoAscent: Int
        var typoDescent: Int
        var typoLineGap: Int
        var winAscent: Int
        var winDescent: Int
    }

    private static func tableRecord(_ data: Data, sfntOffset: Int, _ wanted: String) -> (offset: Int, length: Int)? {
        let r = ByteReader(data: data, offset: sfntOffset + 4)
        let numTables = r.u16()
        guard numTables > 0, numTables < 64 else { return nil }
        for i in 0..<numTables {
            let rec = sfntOffset + 12 + i * 16
            if tag(data, rec) == wanted {
                let off = ByteReader(data: data, offset: rec + 8).u32()
                let len = ByteReader(data: data, offset: rec + 12).u32()
                return (off, len)
            }
        }
        return nil
    }

    static func verticalMetrics(_ data: Data, sfntOffset: Int = 0) -> VerticalMetrics? {
        guard let head = tableRecord(data, sfntOffset: sfntOffset, "head"),
              let hhea = tableRecord(data, sfntOffset: sfntOffset, "hhea") else { return nil }
        let units = ByteReader(data: data, offset: head.offset + 18).u16()
        let hr = ByteReader(data: data, offset: hhea.offset + 4)
        let ascent = hr.u16(), descent = hr.u16(), gap = hr.u16()
        func signed(_ v: Int) -> Int { v >= 0x8000 ? v - 0x10000 : v }
        var m = VerticalMetrics(unitsPerEm: units, ascent: signed(ascent), descent: signed(descent), lineGap: signed(gap),
                                typoAscent: signed(ascent), typoDescent: signed(descent), typoLineGap: signed(gap),
                                winAscent: ascent, winDescent: abs(descent))
        if let os2 = tableRecord(data, sfntOffset: sfntOffset, "OS/2"), os2.length >= 78 {
            let r = ByteReader(data: data, offset: os2.offset + 68)
            m.typoAscent = signed(r.u16())
            m.typoDescent = signed(r.u16())
            m.typoLineGap = signed(r.u16())
            m.winAscent = r.u16()
            m.winDescent = r.u16()
        }
        return m
    }

    static func matchSystemMetrics(_ data: inout Data, sfntOffset: Int = 0, system: VerticalMetrics) -> Bool {
        guard let mine = verticalMetrics(data, sfntOffset: sfntOffset), mine.unitsPerEm > 0,
              let hhea = tableRecord(data, sfntOffset: sfntOffset, "hhea") else { return false }
        let scale = Double(mine.unitsPerEm) / Double(system.unitsPerEm)
        func scaled(_ v: Int) -> Int { Int((Double(v) * scale).rounded()) }
        let ascent = scaled(system.ascent), descent = scaled(system.descent), gap = scaled(system.lineGap)
        func put16(_ value: Int, _ at: Int) { u16(&data, at, value & 0xffff) }
        put16(ascent, hhea.offset + 4)
        put16(descent, hhea.offset + 6)
        put16(gap, hhea.offset + 8)
        if let os2 = tableRecord(data, sfntOffset: sfntOffset, "OS/2"), os2.length >= 78 {
            put16(scaled(system.typoAscent), os2.offset + 68)
            put16(scaled(system.typoDescent), os2.offset + 70)
            put16(scaled(system.typoLineGap), os2.offset + 72)
            put16(scaled(system.winAscent), os2.offset + 74)
            put16(scaled(system.winDescent), os2.offset + 76)
        }
        return true
    }

    static func ensureMetricsCoverGlyphs(_ data: inout Data, sfntOffset: Int = 0) -> Bool {
        guard let head = tableRecord(data, sfntOffset: sfntOffset, "head"),
              let hhea = tableRecord(data, sfntOffset: sfntOffset, "hhea") else { return false }
        func s16(_ at: Int) -> Int {
            let v = ByteReader(data: data, offset: at).u16()
            return v >= 0x8000 ? v - 0x10000 : v
        }
        let yMin = s16(head.offset + 38)
        let yMax = s16(head.offset + 42)
        let asc = s16(hhea.offset + 4), desc = s16(hhea.offset + 6)
        let newAsc = max(asc, yMax), newDesc = min(desc, yMin)
        u16(&data, hhea.offset + 4, newAsc & 0xffff)
        u16(&data, hhea.offset + 6, newDesc & 0xffff)
        if let os2 = tableRecord(data, sfntOffset: sfntOffset, "OS/2"), os2.length >= 78 {
            let typoAsc = s16(os2.offset + 68), typoDesc = s16(os2.offset + 70)
            u16(&data, os2.offset + 68, max(typoAsc, yMax) & 0xffff)
            u16(&data, os2.offset + 70, min(typoDesc, yMin) & 0xffff)
            let winAsc = ByteReader(data: data, offset: os2.offset + 74).u16()
            let winDesc = ByteReader(data: data, offset: os2.offset + 76).u16()
            u16(&data, os2.offset + 74, max(winAsc, yMax) & 0xffff)
            u16(&data, os2.offset + 76, max(winDesc, abs(yMin)) & 0xffff)
        }
        return true
    }

    private struct GlyphInfo {
        var start = 0
        var end = 0
        var contours = 0
        var xMin = 0
        var yMin = 0
        var xMax = 0
        var yMax = 0
        var components: [Int] = []
    }

    private static func s16(_ data: Data, _ offset: Int) -> Int {
        let v = ByteReader(data: data, offset: offset).u16()
        return v >= 0x8000 ? v - 0x10000 : v
    }

    private static func read16(_ data: Data, _ offset: Int) -> Int {
        ByteReader(data: data, offset: offset).u16()
    }

    private static func put32(_ data: inout Data, _ offset: Int, _ value: Int) {
        let v = UInt32(truncatingIfNeeded: value)
        data[data.startIndex + offset] = UInt8((v >> 24) & 0xff)
        data[data.startIndex + offset + 1] = UInt8((v >> 16) & 0xff)
        data[data.startIndex + offset + 2] = UInt8((v >> 8) & 0xff)
        data[data.startIndex + offset + 3] = UInt8(v & 0xff)
    }

    private static func parseComponents(_ face: Data, glyphStart: Int, glyphLength: Int) -> [Int] {
        var comps: [Int] = []
        var pos = glyphStart + 10
        let end = glyphStart + glyphLength
        while pos + 4 <= end {
            let flags = read16(face, pos)
            let gid = read16(face, pos + 2)
            pos += 4
            comps.append(gid)
            pos += (flags & 0x0001) != 0 ? 4 : 2
            if (flags & 0x0008) != 0 { pos += 2 }
            if (flags & 0x0040) != 0 { pos += 4 }
            if (flags & 0x0080) != 0 { pos += 8 }
            if (flags & 0x0020) == 0 { break }
        }
        return comps
    }

    private static func decodeSimple(_ bytes: Data) -> (endPts: [Int], flags: [UInt8], points: [(Double, Double)])? {
        guard bytes.count >= 10 else { return nil }
        let nContours = s16(bytes, 0)
        guard nContours > 0 else { return nil }
        var pos = 10
        var endPts: [Int] = []
        for _ in 0..<nContours {
            guard pos + 2 <= bytes.count else { return nil }
            endPts.append(read16(bytes, pos)); pos += 2
        }
        guard let last = endPts.last else { return nil }
        let nPoints = last + 1
        guard pos + 2 <= bytes.count else { return nil }
        let instrLen = read16(bytes, pos); pos += 2
        pos += instrLen
        guard pos <= bytes.count else { return nil }
        var flags: [UInt8] = []
        flags.reserveCapacity(nPoints)
        while flags.count < nPoints && pos < bytes.count {
            let f = bytes[bytes.startIndex + pos]; pos += 1
            flags.append(f)
            if (f & 0x08) != 0 {
                guard pos < bytes.count else { return nil }
                let repeatCount = Int(bytes[bytes.startIndex + pos]); pos += 1
                for _ in 0..<repeatCount { flags.append(f) }
            }
        }
        guard flags.count >= nPoints else { return nil }
        flags = Array(flags.prefix(nPoints))
        var xs = [Double](repeating: 0, count: nPoints)
        var ys = [Double](repeating: 0, count: nPoints)
        var current = 0
        for i in 0..<nPoints {
            let f = flags[i]
            if (f & 0x02) != 0 {
                guard pos < bytes.count else { return nil }
                let v = Int(bytes[bytes.startIndex + pos]); pos += 1
                current += (f & 0x10) != 0 ? v : -v
            } else if (f & 0x10) == 0 {
                guard pos + 2 <= bytes.count else { return nil }
                current += s16(bytes, pos); pos += 2
            }
            xs[i] = Double(current)
        }
        current = 0
        for i in 0..<nPoints {
            let f = flags[i]
            if (f & 0x04) != 0 {
                guard pos < bytes.count else { return nil }
                let v = Int(bytes[bytes.startIndex + pos]); pos += 1
                current += (f & 0x20) != 0 ? v : -v
            } else if (f & 0x20) == 0 {
                guard pos + 2 <= bytes.count else { return nil }
                current += s16(bytes, pos); pos += 2
            }
            ys[i] = Double(current)
        }
        let points = zip(xs, ys).map { ($0, $1) }
        return (endPts, flags, points)
    }

    private static func encodeSimple(endPts: [Int], onCurve: [Bool], points: [(Double, Double)]) -> Data? {
        guard !endPts.isEmpty, onCurve.count == points.count else { return nil }
        var xMin = Int.max, yMin = Int.max, xMax = Int.min, yMax = Int.min
        var intPoints: [(Int, Int)] = []
        intPoints.reserveCapacity(points.count)
        for (x, y) in points {
            let ix = Int(x.rounded()), iy = Int(y.rounded())
            guard ix >= -32768, ix <= 32767, iy >= -32768, iy <= 32767 else { return nil }
            intPoints.append((ix, iy))
            xMin = min(xMin, ix); xMax = max(xMax, ix); yMin = min(yMin, iy); yMax = max(yMax, iy)
        }
        var out = Data()
        out.append(contentsOf: [UInt8((endPts.count >> 8) & 0xff), UInt8(endPts.count & 0xff)])

        out.replaceSubrange(0..<2, with: Data([UInt8((endPts.count >> 8) & 0xff), UInt8(endPts.count & 0xff)]))

        var header = Data()
        header.append(contentsOf: [UInt8((endPts.count >> 8) & 0xff), UInt8(endPts.count & 0xff)])
        for v in [xMin, yMin, xMax, yMax] { header.append(contentsOf: [UInt8((v >> 8) & 0xff), UInt8(v & 0xff)]) }
        out = header
        for e in endPts { out.append(contentsOf: [UInt8((e >> 8) & 0xff), UInt8(e & 0xff)]) }
        out.append(contentsOf: [0, 0])
        var flags: [UInt8] = []
        var xBytes = Data(); var yBytes = Data()
        var prevX = 0, prevY = 0
        for i in 0..<intPoints.count {
            let (x, y) = intPoints[i]
            let dx = x - prevX, dy = y - prevY
            var f: UInt8 = onCurve[i] ? 0x01 : 0
            if dx == 0 { f |= 0x10 }
            else if dx >= -255 && dx <= 255 {
                f |= 0x02
                if dx > 0 { f |= 0x10 }
                xBytes.append(UInt8(abs(dx)))
            } else {
                xBytes.append(contentsOf: [UInt8((dx >> 8) & 0xff), UInt8(dx & 0xff)])
            }
            if dy == 0 { f |= 0x20 }
            else if dy >= -255 && dy <= 255 {
                f |= 0x04
                if dy > 0 { f |= 0x20 }
                yBytes.append(UInt8(abs(dy)))
            } else {
                yBytes.append(contentsOf: [UInt8((dy >> 8) & 0xff), UInt8(dy & 0xff)])
            }
            flags.append(f)
            prevX = x; prevY = y
        }
        out.append(contentsOf: flags)
        out.append(xBytes)
        out.append(yBytes)
        return out
    }

    private static func repackFace(_ face: Data, replacing: [String: Data]) -> Data? {
        let numTables = read16(face, 4)
        guard numTables > 0, numTables < 64 else { return nil }
        var entries: [(tag: String, tagData: Data, checksum: UInt32, bytes: Data)] = []
        for i in 0..<numTables {
            let rec = 12 + i * 16
            guard rec + 16 <= face.count else { return nil }
            let t = tag(face, rec)
            let off = ByteReader(data: face, offset: rec + 8).u32()
            let len = ByteReader(data: face, offset: rec + 12).u32()
            guard off + len <= face.count else { return nil }
            let bytes: Data
            if let r = replacing[t] { bytes = r }
            else { bytes = face[face.startIndex + off..<face.startIndex + off + len] }
            entries.append((t, Data(t.utf8), tableChecksum(bytes), Data(bytes)))
        }
        entries.sort { $0.tag < $1.tag }
        let header = face.subdata(in: 0..<12)
        var out = Data(count: 12 + numTables * 16)
        out.replaceSubrange(0..<12, with: header)
        var cursor = out.count
        var offsets: [Int] = []
        for e in entries { cursor = (cursor + 3) & ~3; offsets.append(cursor); cursor += e.bytes.count }
        out.append(Data(count: max(0, cursor - out.count)))
        for (i, e) in entries.enumerated() {
            let rec = 12 + i * 16
            out.replaceSubrange(rec..<rec + 4, with: e.tagData)
            put32(&out, rec + 4, Int(e.checksum))
            put32(&out, rec + 8, offsets[i])
            put32(&out, rec + 12, e.bytes.count)
            out.replaceSubrange(offsets[i]..<offsets[i] + e.bytes.count, with: e.bytes)
        }
        return out
    }

    static func fitToCachedLineBox(_ face: inout Data, targetUPM: Int,
                                   cachedAscent: Double, cachedDescent: Double,
                                   cjkOnly: Bool = false,
                                   fitOverride: Double? = nil) -> Double? {
        guard let head = tableRecord(face, sfntOffset: 0, "head"),
              let maxp = tableRecord(face, sfntOffset: 0, "maxp"),
              let loca = tableRecord(face, sfntOffset: 0, "loca"),
              let glyf = tableRecord(face, sfntOffset: 0, "glyf"),
              let hhea = tableRecord(face, sfntOffset: 0, "hhea"),
              let hmtx = tableRecord(face, sfntOffset: 0, "hmtx") else { return nil }
        let upm = read16(face, head.offset + 18)
        let numGlyphs = read16(face, maxp.offset + 4)
        guard upm > 0, numGlyphs > 0, targetUPM > 0 else { return nil }
        let longLoca = s16(face, head.offset + 50) != 0
        var offsets = [Int](repeating: 0, count: numGlyphs + 1)
        for i in 0...numGlyphs {
            if longLoca {
                guard loca.offset + (i + 1) * 4 <= face.count else { return nil }
                offsets[i] = ByteReader(data: face, offset: loca.offset + i * 4).u32()
            } else {
                guard loca.offset + (i + 1) * 2 <= face.count else { return nil }
                offsets[i] = read16(face, loca.offset + i * 2) * 2
            }
        }
        var glyphs = [GlyphInfo](repeating: GlyphInfo(), count: numGlyphs)
        for i in 0..<numGlyphs {
            let start = offsets[i], end = offsets[i + 1]
            guard start >= 0, end <= glyf.length, end >= start else { return nil }
            var info = GlyphInfo()
            info.start = start; info.end = end
            if end > start {
                guard glyf.offset + start + 10 <= face.count else { return nil }
                info.contours = s16(face, glyf.offset + start)
                info.xMin = s16(face, glyf.offset + start + 2)
                info.yMin = s16(face, glyf.offset + start + 4)
                info.xMax = s16(face, glyf.offset + start + 6)
                info.yMax = s16(face, glyf.offset + start + 8)
                if info.contours < 0 {
                    info.components = parseComponents(face, glyphStart: glyf.offset + start, glyphLength: end - start)
                }
            }
            glyphs[i] = info
        }

        var yMin = s16(face, head.offset + 38)
        var yMax = s16(face, head.offset + 42)
        var hasPinyin = false
        var cjkMin = Int.max, cjkMax = Int.min
        for g in glyphs where g.contours < 0 && g.components.count >= 2 {
            var high = false, low = false
            for c in g.components where c < numGlyphs && glyphs[c].contours >= 0 {
                let cg = glyphs[c]
                if Double(cg.yMin) > 0.75 * Double(upm) && Double(cg.yMax) > Double(upm) { high = true }
                if Double(cg.yMax) < 0.9 * Double(upm) { low = true }
            }
            if high && low {
                hasPinyin = true
                cjkMin = min(cjkMin, g.yMin); cjkMax = max(cjkMax, g.yMax)
            }
        }
        if cjkOnly, hasPinyin { yMin = cjkMin; yMax = cjkMax }
        let upmScale = Double(targetUPM) / Double(upm)
        var fit: Double
        if let fitOverride {
            fit = fitOverride
        } else if hasPinyin {
            fit = 1.0
            if yMax > 0, cachedAscent > 0 {
                fit = min(fit, cachedAscent / (Double(yMax) * upmScale))
            }
            if yMin < 0, cachedDescent > 0 {
                fit = min(fit, cachedDescent / (Double(-yMin) * upmScale))
            }
            fit = min(1.0, fit) * 0.995
        } else {
            fit = 1.0
        }
        guard fit.isFinite, fit > 0.05 else { return nil }
        fit = min(1.0, fit)
        let scale = upmScale * fit
        if scale <= 0 { return nil }

        var newGlyf = Data()
        var newOffsets: [UInt32] = []
        newOffsets.reserveCapacity(numGlyphs + 1)
        for i in 0..<numGlyphs {
            newOffsets.append(UInt32(newGlyf.count))
            let g = glyphs[i]
            let gData = face.subdata(in: (glyf.offset + g.start)..<(glyf.offset + g.end))
            var data: Data
            if g.contours > 0 {
                guard let decoded = decodeSimple(gData) else { return nil }
                let onCurve = decoded.flags.map { ($0 & 0x01) != 0 }
                let points = decoded.points.map { ($0.0 * scale, $0.1 * scale) }
                guard let encoded = encodeSimple(endPts: decoded.endPts, onCurve: onCurve, points: points) else { return nil }
                data = encoded
            } else if g.contours < 0 {
                guard let encoded = scaleCompositeGlyph(gData, scale: scale) else { return nil }
                data = encoded
            } else {

                if gData.count >= 10 {
                    var d = gData
                    for off in [2, 4, 6, 8] {
                        let v = Int((Double(s16(gData, off)) * scale).rounded())
                        u16(&d, off, v & 0xffff)
                    }
                    data = d
                } else {
                    data = gData
                }
            }
            newGlyf.append(data)
            if newGlyf.count % 2 != 0 { newGlyf.append(0) }
        }
        newOffsets.append(UInt32(newGlyf.count))
        var newLoca = Data()
        for off in newOffsets {
            newLoca.append(contentsOf: [UInt8((off >> 24) & 0xff), UInt8((off >> 16) & 0xff),
                                        UInt8((off >> 8) & 0xff), UInt8(off & 0xff)])
        }

        var newHead = face.subdata(in: head.offset..<head.offset + head.length)
        guard newHead.count >= 54 else { return nil }
        u16(&newHead, 18, targetUPM)
        for off in [36, 38, 40, 42] {
            let v = Int((Double(s16(face, head.offset + off)) * scale).rounded())
            u16(&newHead, off, v & 0xffff)
        }
        u16(&newHead, 50, 1)

        var newHhea = face.subdata(in: hhea.offset..<hhea.offset + hhea.length)
        for (off, signed) in [(4, true), (6, true), (8, true), (10, false),
                              (12, true), (14, true), (16, true), (22, true)] {
            if signed {
                let v = Int((Double(s16(face, hhea.offset + off)) * scale).rounded())
                u16(&newHhea, off, v & 0xffff)
            } else {
                let v = Int((Double(read16(face, hhea.offset + off)) * scale).rounded())
                u16(&newHhea, off, v & 0xffff)
            }
        }

        let nHM = read16(face, hhea.offset + 34)
        guard nHM > 0, nHM <= numGlyphs,
              hmtx.length >= nHM * 4 + max(0, numGlyphs - nHM) * 2 else { return nil }
        var newHmtx = face.subdata(in: hmtx.offset..<hmtx.offset + hmtx.length)
        for i in 0..<numGlyphs {
            if i < nHM {
                let base = i * 4
                let adv = Int((Double(read16(face, hmtx.offset + base)) * scale).rounded())
                let lsb = Int((Double(s16(face, hmtx.offset + base + 2)) * scale).rounded())
                u16(&newHmtx, base, adv & 0xffff)
                u16(&newHmtx, base + 2, lsb & 0xffff)
            } else {
                let base = nHM * 4 + (i - nHM) * 2
                let lsb = Int((Double(s16(face, hmtx.offset + base)) * scale).rounded())
                u16(&newHmtx, base, lsb & 0xffff)
            }
        }

        var replacements: [String: Data] = ["glyf": newGlyf, "loca": newLoca, "head": newHead,
                                            "hhea": newHhea, "hmtx": newHmtx]
        if let os2 = tableRecord(face, sfntOffset: 0, "OS/2"), os2.length >= 78,
           os2.offset + os2.length <= face.count {
            var newOS2 = face.subdata(in: os2.offset..<os2.offset + os2.length)
            for off in [2, 10, 12, 14, 16, 18, 20, 22, 24, 26, 28, 68, 70, 72, 74, 76] {
                let signed = !(off == 2 || off == 26 || off == 74 || off == 76)
                if signed {
                    let v = Int((Double(s16(face, os2.offset + off)) * scale).rounded())
                    u16(&newOS2, off, v & 0xffff)
                } else {
                    let v = Int((Double(read16(face, os2.offset + off)) * scale).rounded())
                    u16(&newOS2, off, v & 0xffff)
                }
            }
            if newOS2.count >= 90 {
                for off in [86, 88] {
                    let v = Int((Double(s16(face, os2.offset + off)) * scale).rounded())
                    u16(&newOS2, off, v & 0xffff)
                }
            }
            replacements["OS/2"] = newOS2
        }
        if let post = tableRecord(face, sfntOffset: 0, "post"), post.length >= 12,
           post.offset + post.length <= face.count {
            var newPost = face.subdata(in: post.offset..<post.offset + post.length)
            for off in [8, 10] {
                let v = Int((Double(s16(face, post.offset + off)) * scale).rounded())
                u16(&newPost, off, v & 0xffff)
            }
            replacements["post"] = newPost
        }
        guard let result = repackFace(face, replacing: replacements) else { return nil }
        face = result
        return fit
    }

    private static func scaleCompositeGlyph(_ data: Data, scale: Double) -> Data? {
        guard data.count >= 10 else { return nil }
        var out = Data()
        var header = Data(data.prefix(10))
        for off in [2, 4, 6, 8] {
            let v = Int((Double(s16(data, off)) * scale).rounded())
            u16(&header, off, v & 0xffff)
        }
        out.append(header)
        var pos = 10
        var lastFlags = 0
        var more = true
        while more {
            guard pos + 4 <= data.count else { return nil }
            let flags = read16(data, pos)
            let gid = read16(data, pos + 2)
            pos += 4
            var rec = Data()
            rec.append(contentsOf: [UInt8((flags >> 8) & 0xff), UInt8(flags & 0xff),
                                     UInt8((gid >> 8) & 0xff), UInt8(gid & 0xff)])
            if (flags & 0x0001) != 0 {
                guard pos + 4 <= data.count else { return nil }
                let raw1 = read16(data, pos), raw2 = read16(data, pos + 2)
                pos += 4
                if (flags & 0x0002) != 0 {
                    let v1 = raw1 >= 0x8000 ? raw1 - 0x10000 : raw1
                    let v2 = raw2 >= 0x8000 ? raw2 - 0x10000 : raw2
                    let s1 = Int((Double(v1) * scale).rounded()), s2 = Int((Double(v2) * scale).rounded())
                    guard s1 >= -32768, s1 <= 32767, s2 >= -32768, s2 <= 32767 else { return nil }
                    rec.append(contentsOf: [UInt8((s1 >> 8) & 0xff), UInt8(s1 & 0xff),
                                             UInt8((s2 >> 8) & 0xff), UInt8(s2 & 0xff)])
                } else {
                    rec.append(contentsOf: [UInt8((raw1 >> 8) & 0xff), UInt8(raw1 & 0xff),
                                             UInt8((raw2 >> 8) & 0xff), UInt8(raw2 & 0xff)])
                }
            } else {
                guard pos + 2 <= data.count else { return nil }
                let b1 = data[data.startIndex + pos], b2 = data[data.startIndex + pos + 1]
                pos += 2
                if (flags & 0x0002) != 0 {
                    let v1 = Int(Int8(bitPattern: b1)), v2 = Int(Int8(bitPattern: b2))
                    let s1 = Int((Double(v1) * scale).rounded()), s2 = Int((Double(v2) * scale).rounded())
                    guard s1 >= -128, s1 <= 127, s2 >= -128, s2 <= 127 else { return nil }
                    rec.append(UInt8(bitPattern: Int8(s1)))
                    rec.append(UInt8(bitPattern: Int8(s2)))
                } else {
                    rec.append(b1); rec.append(b2)
                }
            }
            if (flags & 0x0008) != 0 {
                guard pos + 2 <= data.count else { return nil }
                rec.append(data[pos..<pos + 2]); pos += 2
            }
            if (flags & 0x0040) != 0 {
                guard pos + 4 <= data.count else { return nil }
                rec.append(data[pos..<pos + 4]); pos += 4
            }
            if (flags & 0x0080) != 0 {
                guard pos + 8 <= data.count else { return nil }
                rec.append(data[pos..<pos + 8]); pos += 8
            }
            out.append(rec)
            if (flags & 0x0020) == 0 {
                lastFlags = flags
                more = false
            }
        }
        if (lastFlags & 0x0100) != 0 {
            guard pos + 2 <= data.count else { return nil }
            let len = read16(data, pos)
            pos += 2 + len
            guard pos <= data.count else { return nil }
            out.append(contentsOf: [0, 0])
        }
        return out
    }

    static func verticalMetrics(in data: Data) -> VerticalMetrics? {
        verticalMetrics(data, sfntOffset: firstFaceOffset(data))
    }

    private static func assembleFace(_ tables: [String: Data]) -> Data? {
        let sorted = tables.sorted { $0.key < $1.key }
        guard !sorted.isEmpty, sorted.count < 128,
              sorted.allSatisfy({ $0.key.utf8.count == 4 }) else { return nil }
        let count = sorted.count
        var entrySelector = 0
        var power = 1
        while power * 2 <= count { power *= 2; entrySelector += 1 }
        let searchRange = power * 16
        let rangeShift = count * 16 - searchRange
        var out = Data(count: 12 + count * 16)
        u32(&out, 0, 0x00010000)
        u16(&out, 4, count)
        u16(&out, 6, searchRange)
        u16(&out, 8, entrySelector)
        u16(&out, 10, rangeShift)
        var cursor = out.count
        for (i, entry) in sorted.enumerated() {
            let aligned = (cursor + 3) & ~3
            if aligned > out.count { out.append(Data(count: aligned - out.count)) }
            let rec = 12 + i * 16
            let tagData = Data(entry.key.utf8)
            out.replaceSubrange(rec..<rec + 4, with: tagData)
            u32(&out, rec + 4, Int(tableChecksum(entry.value)))
            u32(&out, rec + 8, aligned)
            u32(&out, rec + 12, entry.value.count)
            out.append(entry.value)
            cursor = aligned + entry.value.count
        }
        return out
    }

    private static func splitTables(_ face: Data) -> [String: Data]? {
        let numTables = read16(face, 4)
        guard numTables > 0, numTables < 128 else { return nil }
        var out = [String: Data]()
        for i in 0..<numTables {
            let rec = 12 + i * 16
            guard rec + 16 <= face.count else { return nil }
            let t = tag(face, rec)
            let off = ByteReader(data: face, offset: rec + 8).u32()
            let len = ByteReader(data: face, offset: rec + 12).u32()
            guard off >= 0, len >= 0, off + len <= face.count else { return nil }
            out[t] = face.subdata(in: off..<(off + len))
        }
        return out
    }

    @discardableResult
    static func fitTables(_ tables: inout [String: Data], targetUPM: Int,
                          cachedAscent: Double, cachedDescent: Double,
                          cjkOnly: Bool = false) -> Double? {
        guard targetUPM > 0, let assembled = assembleFace(tables) else { return nil }
        var face = assembled
        _ = ensureMetricsCoverGlyphs(&face)
        guard let fit = fitToCachedLineBox(&face, targetUPM: targetUPM,
                                           cachedAscent: cachedAscent,
                                           cachedDescent: cachedDescent,
                                           cjkOnly: cjkOnly),
              let updated = splitTables(face) else { return nil }
        for (tag, bytes) in updated { tables[tag] = bytes }
        return fit
    }
}
