import Foundation

nonisolated enum FontLineBoxFitter {
    struct VerticalMetrics {
        let unitsPerEm: Int
        let ascent: Int
        let descent: Int
    }

    static func verticalMetrics(in data: Data) -> VerticalMetrics? {
        guard let faceOffset = try? data.fontFaceOffsets().first,
              let tables = try? data.fontTableRanges(at: faceOffset),
              let head = tables["head"], head.count >= 54,
              let hhea = tables["hhea"], hhea.count >= 10 else { return nil }
        let upm = readU16(data, at: head.lowerBound + 18)
        let asc = readI16(data, at: hhea.lowerBound + 4)
        let desc = readI16(data, at: hhea.lowerBound + 6)
        guard upm > 0 else { return nil }
        return VerticalMetrics(unitsPerEm: upm, ascent: asc, descent: desc)
    }

    @discardableResult
    static func fitTables(
        _ tables: inout [String: Data],
        targetUPM: Int,
        cachedAscent: Double,
        cachedDescent: Double
    ) -> Double? {
        guard targetUPM > 0, cachedAscent > 0, cachedDescent > 0,
              let head = tables["head"], head.count >= 54,
              let hhea = tables["hhea"], hhea.count >= 36,
              let maxp = tables["maxp"], maxp.count >= 6,
              let glyf = tables["glyf"], !glyf.isEmpty,
              let loca = tables["loca"], !loca.isEmpty,
              let hmtx = tables["hmtx"], !hmtx.isEmpty else { return nil }

        let oldUPM = readU16(head, at: 18)
        let numGlyphs = readU16(maxp, at: 4)
        let numHMetrics = readU16(hhea, at: 34)
        let longLoca = readI16(head, at: 50) != 0
        guard oldUPM > 0, numGlyphs > 0, numHMetrics > 0, numHMetrics <= numGlyphs else { return nil }

        let (minY, maxY) = computeVerticalExtents(
            glyf: glyf, loca: loca, numGlyphs: numGlyphs, longLoca: longLoca
        )
        let upmScale = Double(targetUPM) / Double(oldUPM)
        var fit = 1.0
        if maxY > 0 {
            let scaledTop = Double(maxY) * upmScale
            if scaledTop > cachedAscent {
                fit = min(fit, cachedAscent / scaledTop)
            }
        }
        if minY < 0 {
            let scaledBottom = Double(-minY) * upmScale
            if scaledBottom > cachedDescent {
                fit = min(fit, cachedDescent / scaledBottom)
            }
        }
        if fit < 1.0 {
            fit *= 0.995
        }
        guard fit.isFinite, fit > 0.05 else { return nil }
        let scale = upmScale * fit

        guard let scaledGlyf = FontScaler.scaleStandaloneGlyf(
            glyf: glyf, loca: loca, numGlyphs: numGlyphs, longLoca: longLoca, scale: scale
        ),
        let scaledHmtx = FontScaler.scaleStandaloneHmtx(
            hmtx: hmtx, numGlyphs: numGlyphs, numHMetrics: numHMetrics, scale: scale
        ) else { return nil }

        var newHead = head
        writeU16(targetUPM, to: &newHead, at: 18)
        writeI16(scaledGlyf.bbox.xMin, to: &newHead, at: 36)
        writeI16(scaledGlyf.bbox.yMin, to: &newHead, at: 38)
        writeI16(scaledGlyf.bbox.xMax, to: &newHead, at: 40)
        writeI16(scaledGlyf.bbox.yMax, to: &newHead, at: 42)
        writeI16(1, to: &newHead, at: 50)

        var newHhea = hhea
        let rawAsc = max(readI16(hhea, at: 4), maxY)
        let rawDesc = min(readI16(hhea, at: 6), minY)
        writeI16(scaledInt(rawAsc, by: scale), to: &newHhea, at: 4)
        writeI16(scaledInt(rawDesc, by: scale), to: &newHhea, at: 6)
        writeI16(scaledInt(readI16(hhea, at: 8), by: scale), to: &newHhea, at: 8)
        writeU16(scaledHmtx.maxAdvance, to: &newHhea, at: 10)
        for off in [12, 14, 16, 22] {
            writeI16(scaledInt(readI16(hhea, at: off), by: scale), to: &newHhea, at: off)
        }

        tables["glyf"] = scaledGlyf.glyf
        tables["loca"] = scaledGlyf.loca
        tables["hmtx"] = scaledHmtx.hmtx
        tables["head"] = newHead
        tables["hhea"] = newHhea

        if var os2 = tables["OS/2"], os2.count >= 78 {
            let signedOffsets = [10, 12, 14, 16, 18, 20, 22, 24, 28, 68, 70, 72]
            let unsignedOffsets = [2, 26, 74, 76]
            for off in signedOffsets {
                writeI16(scaledInt(readI16(os2, at: off), by: scale), to: &os2, at: off)
            }
            for off in unsignedOffsets {
                writeU16(scaledInt(readU16(os2, at: off), by: scale), to: &os2, at: off)
            }
            let winAsc = max(readU16(os2, at: 74), scaledGlyf.bbox.yMax)
            let winDesc = max(readU16(os2, at: 76), abs(min(0, scaledGlyf.bbox.yMin)))
            writeU16(winAsc, to: &os2, at: 74)
            writeU16(winDesc, to: &os2, at: 76)
            if os2.count >= 90 {
                writeI16(scaledInt(readI16(os2, at: 86), by: scale), to: &os2, at: 86)
                writeI16(scaledInt(readI16(os2, at: 88), by: scale), to: &os2, at: 88)
            }
            tables["OS/2"] = os2
        }

        if var post = tables["post"], post.count >= 12 {
            writeI16(scaledInt(readI16(post, at: 8), by: scale), to: &post, at: 8)
            writeI16(scaledInt(readI16(post, at: 10), by: scale), to: &post, at: 10)
            tables["post"] = post
        }

        return fit
    }

    private static func computeVerticalExtents(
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
            let start = longLoca ? readU32(loca, at: i * 4) : readU16(loca, at: i * 2) * 2
            let end = longLoca ? readU32(loca, at: (i + 1) * 4) : readU16(loca, at: (i + 1) * 2) * 2
            guard end > start, end - start >= 10, end <= glyf.count else { continue }
            let gyMin = readI16(glyf, at: start + 4)
            let gyMax = readI16(glyf, at: start + 8)
            if gyMin < minY { minY = gyMin }
            if gyMax > maxY { maxY = gyMax }
        }
        return (minY, maxY)
    }

    private static func scaledInt(_ value: Int, by scale: Double) -> Int {
        Int((Double(value) * scale).rounded())
    }

    private static func readU16(_ d: Data, at o: Int) -> Int {
        (Int(d[d.startIndex + o]) << 8) | Int(d[d.startIndex + o + 1])
    }

    private static func readI16(_ d: Data, at o: Int) -> Int {
        Int(Int16(bitPattern: UInt16(readU16(d, at: o))))
    }

    private static func readU32(_ d: Data, at o: Int) -> Int {
        (Int(d[d.startIndex + o]) << 24)
            | (Int(d[d.startIndex + o + 1]) << 16)
            | (Int(d[d.startIndex + o + 2]) << 8)
            | Int(d[d.startIndex + o + 3])
    }

    private static func writeU16(_ value: Int, to d: inout Data, at o: Int) {
        let clamped = max(0, min(65535, value))
        d[d.startIndex + o] = UInt8((clamped >> 8) & 0xFF)
        d[d.startIndex + o + 1] = UInt8(clamped & 0xFF)
    }

    private static func writeI16(_ value: Int, to d: inout Data, at o: Int) {
        let clamped = UInt16(bitPattern: Int16(clamping: value))
        d[d.startIndex + o] = UInt8((clamped >> 8) & 0xFF)
        d[d.startIndex + o + 1] = UInt8(clamped & 0xFF)
    }
}
