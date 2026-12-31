import Foundation

nonisolated enum FontScaler {
    static let minScale: Double = 0.70
    static let maxScale: Double = 1.20

    static func clamped(_ scale: Double) -> Double {
        guard scale.isFinite else { return 1.0 }
        return min(maxScale, max(minScale, scale))
    }

    static func isDefault(_ scale: Double) -> Bool {
        abs(scale - 1.0) < 0.005
    }

    static func scale(_ data: Data, by rawScale: Double) -> Data? {
        let scale = clamped(rawScale)
        guard !isDefault(scale) else { return nil }
        guard let faceOffsets = try? data.fontFaceOffsets(), !faceOffsets.isEmpty else { return nil }

        let isCollection = data.count >= 4 && data.starts(with: "ttcf".utf8)
        var faces: [[String: Range<Int>]] = []
        faces.reserveCapacity(faceOffsets.count)
        for offset in faceOffsets {
            guard let tables = try? data.fontTableRanges(at: offset) else { return nil }
            faces.append(tables)
        }

        struct GlyfKey: Hashable {
            let glyf: Range<Int>
            let loca: Range<Int>
            let head: Range<Int>
            let hhea: Range<Int>
        }
        struct ScaledGlyfResult {
            let glyf: Data
            let loca: Data
            let bbox: (xMin: Int, yMin: Int, xMax: Int, yMax: Int)
        }
        struct HmtxKey: Hashable {
            let hmtx: Range<Int>
            let hhea: Range<Int>
            let maxp: Range<Int>
        }
        struct ScaledHmtxResult {
            let hmtx: Data
            let maxAdvance: Int
        }

        var glyfCache = [GlyfKey: ScaledGlyfResult]()
        var hmtxCache = [HmtxKey: ScaledHmtxResult]()
        var headCache = [Range<Int>: Data]()
        var hheaCache = [Range<Int>: Data]()

        var perFaceReplacements = [[String: Data]](repeating: [:], count: faces.count)
        var anyScaled = false

        for (faceIdx, tables) in faces.enumerated() {
            guard let glyfRange = tables["glyf"],
                  let locaRange = tables["loca"],
                  let headRange = tables["head"],
                  let hheaRange = tables["hhea"],
                  let maxpRange = tables["maxp"],
                  let hmtxRange = tables["hmtx"],
                  headRange.count >= 54,
                  hheaRange.count >= 36,
                  maxpRange.count >= 6 else { continue }

            let numGlyphs = Int(readU16(data, at: maxpRange.lowerBound + 4) ?? 0)
            guard numGlyphs > 0 else { continue }

            let asc = Int(readI16(data, at: hheaRange.lowerBound + 4) ?? 0)
            let desc = Int(readI16(data, at: hheaRange.lowerBound + 6) ?? 0)
            let verticalCenter = Double(asc + desc) * 0.5
            let yShift = verticalCenter * (1.0 - scale)

            let gKey = GlyfKey(glyf: glyfRange, loca: locaRange, head: headRange, hhea: hheaRange)
            let scaledGlyf: ScaledGlyfResult
            if let cached = glyfCache[gKey] {
                scaledGlyf = cached
            } else {
                let locFormat = Int(readI16(data, at: headRange.lowerBound + 50) ?? 0)
                guard let raw = scaleGlyfTable(
                    data: data,
                    glyfRange: glyfRange,
                    locaRange: locaRange,
                    numGlyphs: numGlyphs,
                    longLoca: locFormat != 0,
                    scale: scale,
                    yShift: yShift
                ) else { return nil }
                let result = ScaledGlyfResult(glyf: raw.glyf, loca: raw.loca, bbox: raw.bbox)
                glyfCache[gKey] = result
                scaledGlyf = result
            }

            let hKey = HmtxKey(hmtx: hmtxRange, hhea: hheaRange, maxp: maxpRange)
            let scaledHmtx: ScaledHmtxResult
            if let cached = hmtxCache[hKey] {
                scaledHmtx = cached
            } else {
                let numHMetrics = Int(readU16(data, at: hheaRange.lowerBound + 34) ?? 0)
                guard let raw = scaleHmtxTable(
                    data: data,
                    hmtxRange: hmtxRange,
                    numGlyphs: numGlyphs,
                    numHMetrics: numHMetrics,
                    scale: scale
                ) else { return nil }
                let result = ScaledHmtxResult(hmtx: raw.hmtx, maxAdvance: raw.maxAdvance)
                hmtxCache[hKey] = result
                scaledHmtx = result
            }

            let newHead: Data
            if let cached = headCache[headRange] {
                newHead = cached
            } else {
                var h = Data(data[headRange])
                writeU32(0, to: &h, at: 8)
                writeI16(Int16(clamping: scaledGlyf.bbox.xMin), to: &h, at: 36)
                writeI16(Int16(clamping: scaledGlyf.bbox.yMin), to: &h, at: 38)
                writeI16(Int16(clamping: scaledGlyf.bbox.xMax), to: &h, at: 40)
                writeI16(Int16(clamping: scaledGlyf.bbox.yMax), to: &h, at: 42)
                writeI16(1, to: &h, at: 50)
                headCache[headRange] = h
                newHead = h
            }

            let newHhea: Data
            if let cached = hheaCache[hheaRange] {
                newHhea = cached
            } else {
                var hh = Data(data[hheaRange])
                writeU16(UInt16(clamping: scaledHmtx.maxAdvance), to: &hh, at: 10)
                hheaCache[hheaRange] = hh
                newHhea = hh
            }

            perFaceReplacements[faceIdx] = [
                "glyf": scaledGlyf.glyf,
                "loca": scaledGlyf.loca,
                "hmtx": scaledHmtx.hmtx,
                "head": newHead,
                "hhea": newHhea
            ]
            anyScaled = true
        }

        guard anyScaled else { return nil }

        if isCollection {
            return repackTTC(source: data, faces: faces, replacements: perFaceReplacements)
        } else {
            return repackSFNT(source: data, tables: faces[0], replacements: perFaceReplacements[0])
        }
    }

    struct SystemMetrics {
        let upm: Int
        let ascent: Int
        let descent: Int
    }

    static func systemMetrics(of data: Data) -> SystemMetrics? {
        guard let faceOffset = try? data.fontFaceOffsets().first,
              let tables = try? data.fontTableRanges(at: faceOffset),
              let head = tables["head"], head.count >= 54,
              let hhea = tables["hhea"], hhea.count >= 10,
              let upm = readU16(data, at: head.lowerBound + 18), upm > 0,
              let asc = readI16(data, at: hhea.lowerBound + 4),
              let desc = readI16(data, at: hhea.lowerBound + 6) else { return nil }
        return SystemMetrics(upm: Int(upm), ascent: Int(asc), descent: Int(desc))
    }

    @discardableResult
    static func fitToLineBox(
        _ tables: inout [String: Data],
        upm targetUPM: Int,
        ascent maxAscent: Double,
        descent maxDescent: Double
    ) -> Double? {
        guard targetUPM > 0, maxAscent > 0, maxDescent > 0,
              let head = tables["head"], head.count >= 54,
              let hhea = tables["hhea"], hhea.count >= 36,
              let maxp = tables["maxp"], maxp.count >= 6,
              let glyf = tables["glyf"], !glyf.isEmpty,
              let loca = tables["loca"], !loca.isEmpty,
              let hmtx = tables["hmtx"], !hmtx.isEmpty,
              let rawUPM = readU16(head, at: 18), rawUPM > 0,
              let rawGlyphs = readU16(maxp, at: 4), rawGlyphs > 0,
              let rawHMetrics = readU16(hhea, at: 34), rawHMetrics > 0, rawHMetrics <= rawGlyphs else { return nil }

        let oldUPM = Int(rawUPM)
        let numGlyphs = Int(rawGlyphs)
        let numHMetrics = Int(rawHMetrics)
        let longLoca = (readI16(head, at: 50) ?? 0) != 0

        let (minY, maxY) = verticalBounds(glyf: glyf, loca: loca, numGlyphs: numGlyphs, longLoca: longLoca)
        let upmRatio = Double(targetUPM) / Double(oldUPM)
        var factor = 1.0
        if maxY > 0 {
            let projectedTop = Double(maxY) * upmRatio
            if projectedTop > maxAscent { factor = min(factor, maxAscent / projectedTop) }
        }
        if minY < 0 {
            let projectedBottom = Double(-minY) * upmRatio
            if projectedBottom > maxDescent { factor = min(factor, maxDescent / projectedBottom) }
        }
        if factor < 1.0 { factor *= 0.995 }
        guard factor.isFinite, factor > 0.05 else { return nil }
        let ratio = upmRatio * factor

        var combined = Data(capacity: glyf.count + loca.count)
        combined.append(glyf)
        let locaStart = combined.count
        combined.append(loca)
        guard let scaledGlyf = scaleGlyfTable(
            data: combined,
            glyfRange: 0..<glyf.count,
            locaRange: locaStart..<(locaStart + loca.count),
            numGlyphs: numGlyphs,
            longLoca: longLoca,
            scale: ratio,
            yShift: 0
        ),
        let scaledHmtx = scaleHmtxTable(
            data: hmtx,
            hmtxRange: 0..<hmtx.count,
            numGlyphs: numGlyphs,
            numHMetrics: numHMetrics,
            scale: ratio
        ) else { return nil }

        func scaleInt(_ v: Int) -> Int { Int((Double(v) * ratio).rounded()) }

        var newHead = head
        writeU16(UInt16(clamping: targetUPM), to: &newHead, at: 18)
        writeI16(Int16(clamping: scaledGlyf.bbox.xMin), to: &newHead, at: 36)
        writeI16(Int16(clamping: scaledGlyf.bbox.yMin), to: &newHead, at: 38)
        writeI16(Int16(clamping: scaledGlyf.bbox.xMax), to: &newHead, at: 40)
        writeI16(Int16(clamping: scaledGlyf.bbox.yMax), to: &newHead, at: 42)
        writeI16(1, to: &newHead, at: 50)

        var newHhea = hhea
        let coveredAsc = max(Int(readI16(hhea, at: 4) ?? 0), maxY)
        let coveredDesc = min(Int(readI16(hhea, at: 6) ?? 0), minY)
        writeI16(Int16(clamping: scaleInt(coveredAsc)), to: &newHhea, at: 4)
        writeI16(Int16(clamping: scaleInt(coveredDesc)), to: &newHhea, at: 6)
        writeI16(Int16(clamping: scaleInt(Int(readI16(hhea, at: 8) ?? 0))), to: &newHhea, at: 8)
        writeU16(UInt16(clamping: scaledHmtx.maxAdvance), to: &newHhea, at: 10)
        for off in [12, 14, 16, 22] {
            writeI16(Int16(clamping: scaleInt(Int(readI16(hhea, at: off) ?? 0))), to: &newHhea, at: off)
        }

        tables["glyf"] = scaledGlyf.glyf
        tables["loca"] = scaledGlyf.loca
        tables["hmtx"] = scaledHmtx.hmtx
        tables["head"] = newHead
        tables["hhea"] = newHhea

        if var os2 = tables["OS/2"], os2.count >= 78 {
            for off in [10, 12, 14, 16, 18, 20, 22, 24, 28, 68, 70, 72] {
                writeI16(Int16(clamping: scaleInt(Int(readI16(os2, at: off) ?? 0))), to: &os2, at: off)
            }
            for off in [2, 26, 74, 76] {
                writeU16(UInt16(clamping: scaleInt(Int(readU16(os2, at: off) ?? 0))), to: &os2, at: off)
            }
            let winAsc = max(Int(readU16(os2, at: 74) ?? 0), scaledGlyf.bbox.yMax)
            let winDesc = max(Int(readU16(os2, at: 76) ?? 0), abs(min(0, scaledGlyf.bbox.yMin)))
            writeU16(UInt16(clamping: winAsc), to: &os2, at: 74)
            writeU16(UInt16(clamping: winDesc), to: &os2, at: 76)
            if os2.count >= 90 {
                for off in [86, 88] {
                    writeI16(Int16(clamping: scaleInt(Int(readI16(os2, at: off) ?? 0))), to: &os2, at: off)
                }
            }
            tables["OS/2"] = os2
        }

        if var post = tables["post"], post.count >= 12 {
            for off in [8, 10] {
                writeI16(Int16(clamping: scaleInt(Int(readI16(post, at: off) ?? 0))), to: &post, at: off)
            }
            tables["post"] = post
        }
        return factor
    }

    private static func verticalBounds(
        glyf: Data,
        loca: Data,
        numGlyphs: Int,
        longLoca: Bool
    ) -> (minY: Int, maxY: Int) {
        let needed = longLoca ? (numGlyphs + 1) * 4 : (numGlyphs + 1) * 2
        guard loca.count >= needed else { return (0, 0) }
        var minY = 0
        var maxY = 0
        for i in 0..<numGlyphs {
            let start = longLoca ? Int(readU32(loca, at: i * 4) ?? 0) : Int(readU16(loca, at: i * 2) ?? 0) * 2
            let end = longLoca ? Int(readU32(loca, at: (i + 1) * 4) ?? 0) : Int(readU16(loca, at: (i + 1) * 2) ?? 0) * 2
            guard end > start, end - start >= 10, end <= glyf.count else { continue }
            let gyMin = Int(readI16(glyf, at: start + 4) ?? 0)
            let gyMax = Int(readI16(glyf, at: start + 8) ?? 0)
            if gyMin < minY { minY = gyMin }
            if gyMax > maxY { maxY = gyMax }
        }
        return (minY, maxY)
    }

    private static func scaleGlyfTable(
        data: Data,
        glyfRange: Range<Int>,
        locaRange: Range<Int>,
        numGlyphs: Int,
        longLoca: Bool,
        scale: Double,
        yShift: Double
    ) -> (glyf: Data, loca: Data, bbox: (xMin: Int, yMin: Int, xMax: Int, yMax: Int))? {
        let neededLoca = longLoca ? (numGlyphs + 1) * 4 : (numGlyphs + 1) * 2
        guard locaRange.count >= neededLoca else { return nil }

        var offsets = [Int](repeating: 0, count: numGlyphs + 1)
        for i in 0...numGlyphs {
            let off: Int
            if longLoca {
                off = Int(readU32(data, at: locaRange.lowerBound + i * 4) ?? 0)
            } else {
                off = Int(readU16(data, at: locaRange.lowerBound + i * 2) ?? 0) * 2
            }
            guard off >= 0, off <= glyfRange.count else { return nil }
            offsets[i] = off
        }

        var newGlyf = Data(capacity: glyfRange.count)
        var newLoca = Data(capacity: (numGlyphs + 1) * 4)
        var globalXMin = Int.max, globalYMin = Int.max
        var globalXMax = Int.min, globalYMax = Int.min

        for i in 0..<numGlyphs {
            appendU32(UInt32(newGlyf.count), to: &newLoca)
            let start = offsets[i]
            let end = offsets[i + 1]
            guard end >= start else { return nil }
            if end == start { continue }

            let gStart = glyfRange.lowerBound + start
            let gEnd = glyfRange.lowerBound + end
            let gLen = gEnd - gStart
            guard gLen >= 10 else {
                newGlyf.append(data[gStart..<gEnd])
                if newGlyf.count % 2 != 0 { newGlyf.append(0) }
                continue
            }

            let nContours = Int(readI16(data, at: gStart) ?? 0)
            if nContours > 0 {
                guard let (encoded, gxMin, gyMin, gxMax, gyMax) = scaleSimpleGlyph(
                    data: data,
                    start: gStart,
                    length: gLen,
                    nContours: nContours,
                    scale: scale,
                    yShift: yShift
                ) else { return nil }
                globalXMin = min(globalXMin, gxMin)
                globalYMin = min(globalYMin, gyMin)
                globalXMax = max(globalXMax, gxMax)
                globalYMax = max(globalYMax, gyMax)
                newGlyf.append(encoded)
            } else if nContours < 0 {
                guard let (encoded, gxMin, gyMin, gxMax, gyMax) = scaleCompositeGlyph(
                    data: data,
                    start: gStart,
                    length: gLen,
                    scale: scale,
                    yShift: yShift
                ) else { return nil }
                globalXMin = min(globalXMin, gxMin)
                globalYMin = min(globalYMin, gyMin)
                globalXMax = max(globalXMax, gxMax)
                globalYMax = max(globalYMax, gyMax)
                newGlyf.append(encoded)
            } else {
                var header = Data(data[gStart..<gEnd])
                let xMin = Int((Double(readI16(data, at: gStart + 2) ?? 0) * scale).rounded())
                let yMin = Int((Double(readI16(data, at: gStart + 4) ?? 0) * scale + yShift).rounded())
                let xMax = Int((Double(readI16(data, at: gStart + 6) ?? 0) * scale).rounded())
                let yMax = Int((Double(readI16(data, at: gStart + 8) ?? 0) * scale + yShift).rounded())
                writeI16(Int16(clamping: xMin), to: &header, at: 2)
                writeI16(Int16(clamping: yMin), to: &header, at: 4)
                writeI16(Int16(clamping: xMax), to: &header, at: 6)
                writeI16(Int16(clamping: yMax), to: &header, at: 8)
                newGlyf.append(header)
            }

            if newGlyf.count % 2 != 0 { newGlyf.append(0) }
        }
        appendU32(UInt32(newGlyf.count), to: &newLoca)

        if globalXMin == Int.max {
            globalXMin = 0; globalYMin = 0; globalXMax = 0; globalYMax = 0
        }
        return (newGlyf, newLoca, (globalXMin, globalYMin, globalXMax, globalYMax))
    }

    private static func scaleSimpleGlyph(
        data: Data,
        start: Int,
        length: Int,
        nContours: Int,
        scale: Double,
        yShift: Double
    ) -> (Data, Int, Int, Int, Int)? {
        let end = start + length
        var pos = start + 10
        guard pos + nContours * 2 + 2 <= end else { return nil }

        var endPts = [UInt16](repeating: 0, count: nContours)
        for c in 0..<nContours {
            endPts[c] = readU16(data, at: pos) ?? 0
            pos += 2
        }
        let nPoints = Int(endPts[nContours - 1]) + 1
        let instrLen = Int(readU16(data, at: pos) ?? 0)
        pos += 2 + instrLen
        guard pos <= end else { return nil }

        var flags = [UInt8]()
        flags.reserveCapacity(nPoints)
        while flags.count < nPoints && pos < end {
            let f = data[pos]; pos += 1
            flags.append(f)
            if (f & 0x08) != 0 {
                guard pos < end else { return nil }
                let rep = Int(data[pos]); pos += 1
                for _ in 0..<rep { flags.append(f) }
            }
        }
        guard flags.count >= nPoints else { return nil }

        var xs = [Int](repeating: 0, count: nPoints)
        var ys = [Int](repeating: 0, count: nPoints)

        var curX = 0
        var xMin = Int.max, xMax = Int.min
        for i in 0..<nPoints {
            let f = flags[i]
            if (f & 0x02) != 0 {
                guard pos < end else { return nil }
                let v = Int(data[pos]); pos += 1
                curX += (f & 0x10) != 0 ? v : -v
            } else if (f & 0x10) == 0 {
                guard pos + 2 <= end else { return nil }
                curX += Int(readI16(data, at: pos) ?? 0); pos += 2
            }
            let sx = max(-32768, min(32767, Int((Double(curX) * scale).rounded())))
            xs[i] = sx
            if sx < xMin { xMin = sx }
            if sx > xMax { xMax = sx }
        }

        var curY = 0
        var yMin = Int.max, yMax = Int.min
        for i in 0..<nPoints {
            let f = flags[i]
            if (f & 0x04) != 0 {
                guard pos < end else { return nil }
                let v = Int(data[pos]); pos += 1
                curY += (f & 0x20) != 0 ? v : -v
            } else if (f & 0x20) == 0 {
                guard pos + 2 <= end else { return nil }
                curY += Int(readI16(data, at: pos) ?? 0); pos += 2
            }
            let sy = max(-32768, min(32767, Int((Double(curY) * scale + yShift).rounded())))
            ys[i] = sy
            if sy < yMin { yMin = sy }
            if sy > yMax { yMax = sy }
        }

        var out = Data(capacity: 12 + nContours * 2 + nPoints * 3)
        appendI16(Int16(nContours), to: &out)
        appendI16(Int16(clamping: xMin), to: &out)
        appendI16(Int16(clamping: yMin), to: &out)
        appendI16(Int16(clamping: xMax), to: &out)
        appendI16(Int16(clamping: yMax), to: &out)
        for ep in endPts { appendU16(ep, to: &out) }
        appendU16(0, to: &out)

        var outFlags = [UInt8]()
        outFlags.reserveCapacity(nPoints)
        var xBytes = Data(capacity: nPoints)
        var yBytes = Data(capacity: nPoints)
        var prevX = 0, prevY = 0

        for i in 0..<nPoints {
            let dx = xs[i] - prevX
            let dy = ys[i] - prevY
            var f: UInt8 = flags[i] & 0x01
            if dx == 0 {
                f |= 0x10
            } else if dx >= -255 && dx <= 255 {
                f |= 0x02
                if dx > 0 { f |= 0x10 }
                xBytes.append(UInt8(abs(dx)))
            } else {
                appendI16(Int16(clamping: dx), to: &xBytes)
            }
            if dy == 0 {
                f |= 0x20
            } else if dy >= -255 && dy <= 255 {
                f |= 0x04
                if dy > 0 { f |= 0x20 }
                yBytes.append(UInt8(abs(dy)))
            } else {
                appendI16(Int16(clamping: dy), to: &yBytes)
            }
            outFlags.append(f)
            prevX = xs[i]
            prevY = ys[i]
        }

        var fi = 0
        while fi < outFlags.count {
            let f = outFlags[fi]
            var run = 1
            while fi + run < outFlags.count && outFlags[fi + run] == f && run < 256 {
                run += 1
            }
            if run >= 3 {
                out.append(f | 0x08)
                out.append(UInt8(run - 1))
            } else {
                for _ in 0..<run { out.append(f) }
            }
            fi += run
        }
        out.append(xBytes)
        out.append(yBytes)
        return (out, xMin, yMin, xMax, yMax)
    }

    private static func scaleCompositeGlyph(
        data: Data,
        start: Int,
        length: Int,
        scale: Double,
        yShift: Double
    ) -> (Data, Int, Int, Int, Int)? {
        let end = start + length
        guard length >= 10 else { return nil }

        let xMin = Int((Double(readI16(data, at: start + 2) ?? 0) * scale).rounded())
        let yMin = Int((Double(readI16(data, at: start + 4) ?? 0) * scale + yShift).rounded())
        let xMax = Int((Double(readI16(data, at: start + 6) ?? 0) * scale).rounded())
        let yMax = Int((Double(readI16(data, at: start + 8) ?? 0) * scale + yShift).rounded())

        var out = Data(capacity: length + 8)
        appendI16(-1, to: &out)
        appendI16(Int16(clamping: xMin), to: &out)
        appendI16(Int16(clamping: yMin), to: &out)
        appendI16(Int16(clamping: xMax), to: &out)
        appendI16(Int16(clamping: yMax), to: &out)

        var pos = start + 10
        var more = true
        while more {
            guard pos + 4 <= end else { return nil }
            var flags = readU16(data, at: pos) ?? 0
            let gid = readU16(data, at: pos + 2) ?? 0
            pos += 4

            let hasInstructions = (flags & 0x0100) != 0
            flags &= ~0x0100

            let argsAreWords = (flags & 0x0001) != 0
            let argsAreXY = (flags & 0x0002) != 0

            if argsAreWords {
                guard pos + 4 <= end else { return nil }
                let raw1 = readU16(data, at: pos) ?? 0
                let raw2 = readU16(data, at: pos + 2) ?? 0
                pos += 4
                appendU16(flags, to: &out)
                appendU16(gid, to: &out)
                if argsAreXY {
                    let s1 = Int((Double(Int16(bitPattern: raw1)) * scale).rounded())
                    let s2 = Int((Double(Int16(bitPattern: raw2)) * scale).rounded())
                    appendI16(Int16(clamping: s1), to: &out)
                    appendI16(Int16(clamping: s2), to: &out)
                } else {
                    appendU16(raw1, to: &out)
                    appendU16(raw2, to: &out)
                }
            } else {
                guard pos + 2 <= end else { return nil }
                let b1 = data[pos]
                let b2 = data[pos + 1]
                pos += 2
                if argsAreXY {
                    let s1 = Int((Double(Int8(bitPattern: b1)) * scale).rounded())
                    let s2 = Int((Double(Int8(bitPattern: b2)) * scale).rounded())
                    if s1 >= -128 && s1 <= 127 && s2 >= -128 && s2 <= 127 {
                        appendU16(flags, to: &out)
                        appendU16(gid, to: &out)
                        out.append(UInt8(bitPattern: Int8(s1)))
                        out.append(UInt8(bitPattern: Int8(s2)))
                    } else {

                        appendU16(flags | 0x0001, to: &out)
                        appendU16(gid, to: &out)
                        appendI16(Int16(clamping: s1), to: &out)
                        appendI16(Int16(clamping: s2), to: &out)
                    }
                } else {
                    appendU16(flags, to: &out)
                    appendU16(gid, to: &out)
                    out.append(b1)
                    out.append(b2)
                }
            }

            if (flags & 0x0008) != 0 {
                guard pos + 2 <= end else { return nil }
                out.append(data[pos..<(pos + 2)]); pos += 2
            } else if (flags & 0x0040) != 0 {
                guard pos + 4 <= end else { return nil }
                out.append(data[pos..<(pos + 4)]); pos += 4
            } else if (flags & 0x0080) != 0 {
                guard pos + 8 <= end else { return nil }
                out.append(data[pos..<(pos + 8)]); pos += 8
            }

            more = (flags & 0x0020) != 0
            if !more && hasInstructions { break }
        }
        return (out, xMin, yMin, xMax, yMax)
    }

    private static func scaleHmtxTable(
        data: Data,
        hmtxRange: Range<Int>,
        numGlyphs: Int,
        numHMetrics: Int,
        scale: Double
    ) -> (hmtx: Data, maxAdvance: Int)? {
        guard numHMetrics > 0, numHMetrics <= numGlyphs,
              hmtxRange.count >= numHMetrics * 4 + max(0, numGlyphs - numHMetrics) * 2 else { return nil }

        var out = Data(data[hmtxRange])
        var maxAdv = 0
        for i in 0..<numGlyphs {
            if i < numHMetrics {
                let base = i * 4
                let adv = Int((Double(readU16(data, at: hmtxRange.lowerBound + base) ?? 0) * scale).rounded())
                let lsb = Int((Double(readI16(data, at: hmtxRange.lowerBound + base + 2) ?? 0) * scale).rounded())
                let clampedAdv = max(0, min(65535, adv))
                if clampedAdv > maxAdv { maxAdv = clampedAdv }
                writeU16(UInt16(clampedAdv), to: &out, at: base)
                writeI16(Int16(clamping: lsb), to: &out, at: base + 2)
            } else {
                let base = numHMetrics * 4 + (i - numHMetrics) * 2
                let lsb = Int((Double(readI16(data, at: hmtxRange.lowerBound + base) ?? 0) * scale).rounded())
                writeI16(Int16(clamping: lsb), to: &out, at: base)
            }
        }
        return (out, maxAdv)
    }

    private static func repackSFNT(
        source: Data,
        tables: [String: Range<Int>],
        replacements: [String: Data]
    ) -> Data? {
        let tags = Set(tables.keys).subtracting(["DSIG"]).union(replacements.keys).sorted()
        let count = tags.count
        guard count > 0 else { return nil }

        let power = Int.bitWidth - count.leadingZeroBitCount - 1
        let searchRange = 16 << power

        var out = Data(capacity: source.count + 4096)
        appendU32(0x00010000, to: &out)
        appendU16(UInt16(count), to: &out)
        appendU16(UInt16(searchRange), to: &out)
        appendU16(UInt16(power), to: &out)
        appendU16(UInt16(16 * count - searchRange), to: &out)
        out.append(Data(count: count * 16))

        var headOutOffset: Int?
        for (i, tag) in tags.enumerated() {
            let tableData: Data
            if let rep = replacements[tag] {
                tableData = rep
            } else if let range = tables[tag] {
                tableData = Data(source[range])
            } else {
                continue
            }
            let off = out.count
            if tag == "head" { headOutOffset = off }
            let sum = checksum(tableData, offset: 0, length: tableData.count)
            out.append(tableData)
            let pad = (4 - (out.count & 3)) & 3
            if pad > 0 { out.append(Data(count: pad)) }

            let rec = 12 + i * 16
            out.replaceSubrange(rec..<(rec + 4), with: tag.utf8)
            writeU32(sum, to: &out, at: rec + 4)
            writeU32(UInt32(off), to: &out, at: rec + 8)
            writeU32(UInt32(tableData.count), to: &out, at: rec + 12)
        }

        if let headOff = headOutOffset, headOff + 12 <= out.count {
            writeU32(0, to: &out, at: headOff + 8)
            let total = checksum(out, offset: 0, length: out.count)
            writeU32(0xB1B0AFBA &- total, to: &out, at: headOff + 8)
        }
        return out
    }

    private static func repackTTC(
        source: Data,
        faces: [[String: Range<Int>]],
        replacements: [[String: Data]]
    ) -> Data? {
        let faceCount = faces.count
        var out = Data(capacity: source.count + 64 * 1024)
        out.append(contentsOf: "ttcf".utf8)
        appendU32(0x00010000, to: &out)
        appendU32(UInt32(faceCount), to: &out)
        out.append(Data(count: faceCount * 4))

        struct WrittenRecord {
            let offset: Int
            let length: Int
            let checksum: UInt32
        }
        struct BufKey: Hashable {
            let ptr: UInt
            let count: Int
        }

        var sharedOrig = [Range<Int>: WrittenRecord]()
        var sharedGenByBuf = [BufKey: WrittenRecord]()
        var sharedGenByData = [Data: WrittenRecord]()
        var retained = [Data]()

        func writeTable(_ bytes: Data) -> WrittenRecord {
            let off = out.count
            let sum = checksum(bytes, offset: 0, length: bytes.count)
            out.append(bytes)
            let pad = (4 - (out.count & 3)) & 3
            if pad > 0 { out.append(Data(count: pad)) }
            return WrittenRecord(offset: off, length: bytes.count, checksum: sum)
        }

        for (faceIdx, tables) in faces.enumerated() {
            let rep = replacements[faceIdx]
            let tags = Set(tables.keys).subtracting(["DSIG"]).union(rep.keys).sorted()
            let count = tags.count
            guard count > 0 else { return nil }

            let faceStart = out.count
            writeU32(UInt32(faceStart), to: &out, at: 12 + faceIdx * 4)

            let power = Int.bitWidth - count.leadingZeroBitCount - 1
            let searchRange = 16 << power
            appendU32(0x00010000, to: &out)
            appendU16(UInt16(count), to: &out)
            appendU16(UInt16(searchRange), to: &out)
            appendU16(UInt16(power), to: &out)
            appendU16(UInt16(16 * count - searchRange), to: &out)
            out.append(Data(count: count * 16))

            for (i, tag) in tags.enumerated() {
                let record: WrittenRecord
                if let d = rep[tag] {
                    let bKey: BufKey? = d.count >= 1024 ? d.withUnsafeBytes { raw in
                        raw.baseAddress.map { BufKey(ptr: UInt(bitPattern: $0), count: raw.count) }
                    } : nil
                    if let bKey, let existing = sharedGenByBuf[bKey] {
                        record = existing
                    } else if let existing = sharedGenByData[d] {
                        record = existing
                        if let bKey { sharedGenByBuf[bKey] = existing; retained.append(d) }
                    } else {
                        record = writeTable(d)
                        sharedGenByData[d] = record
                        if let bKey { sharedGenByBuf[bKey] = record; retained.append(d) }
                    }
                } else if let range = tables[tag] {
                    if let existing = sharedOrig[range] {
                        record = existing
                    } else {
                        record = writeTable(Data(source[range]))
                        sharedOrig[range] = record
                    }
                } else {
                    continue
                }

                let rec = faceStart + 12 + i * 16
                out.replaceSubrange(rec..<(rec + 4), with: tag.utf8)
                writeU32(record.checksum, to: &out, at: rec + 4)
                writeU32(UInt32(record.offset), to: &out, at: rec + 8)
                writeU32(UInt32(record.length), to: &out, at: rec + 12)
            }
        }

        return out
    }

    private static func readU16(_ data: Data, at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else { return nil }
        return (UInt16(data[offset]) << 8) | UInt16(data[offset + 1])
    }

    private static func readI16(_ data: Data, at offset: Int) -> Int16? {
        readU16(data, at: offset).map { Int16(bitPattern: $0) }
    }

    private static func readU32(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return (UInt32(data[offset]) << 24)
            | (UInt32(data[offset + 1]) << 16)
            | (UInt32(data[offset + 2]) << 8)
            | UInt32(data[offset + 3])
    }

    private static func writeU16(_ value: UInt16, to data: inout Data, at offset: Int) {
        data[offset] = UInt8(value >> 8)
        data[offset + 1] = UInt8(value & 0xFF)
    }

    private static func writeI16(_ value: Int16, to data: inout Data, at offset: Int) {
        writeU16(UInt16(bitPattern: value), to: &data, at: offset)
    }

    private static func writeU32(_ value: UInt32, to data: inout Data, at offset: Int) {
        data[offset] = UInt8((value >> 24) & 0xFF)
        data[offset + 1] = UInt8((value >> 16) & 0xFF)
        data[offset + 2] = UInt8((value >> 8) & 0xFF)
        data[offset + 3] = UInt8(value & 0xFF)
    }

    private static func appendU16(_ value: UInt16, to data: inout Data) {
        data.append(UInt8(value >> 8))
        data.append(UInt8(value & 0xFF))
    }

    private static func appendI16(_ value: Int16, to data: inout Data) {
        appendU16(UInt16(bitPattern: value), to: &data)
    }

    private static func appendU32(_ value: UInt32, to data: inout Data) {
        data.append(UInt8((value >> 24) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    private static func checksum(_ data: Data, offset: Int, length: Int) -> UInt32 {
        var sum: UInt32 = 0
        let end = offset + length
        var pos = offset
        while pos + 4 <= end {
            let word = (UInt32(data[pos]) << 24)
                | (UInt32(data[pos + 1]) << 16)
                | (UInt32(data[pos + 2]) << 8)
                | UInt32(data[pos + 3])
            sum &+= word
            pos += 4
        }
        if pos < end {
            var tail: UInt32 = 0
            for i in 0..<(end - pos) {
                tail |= UInt32(data[pos + i]) << UInt32((3 - i) * 8)
            }
            sum &+= tail
        }
        return sum
    }
}
