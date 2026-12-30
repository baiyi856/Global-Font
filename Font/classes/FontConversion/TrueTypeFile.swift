import Foundation

nonisolated enum FontConversionError: LocalizedError {
    case invalid, unsupported, alreadyConverted, tooLarge, unreadable

    var errorDescription: String? {
        switch self {
        case .invalid: return "字体数据不完整或已损坏，请重新选择文件。"
        case .unsupported: return "目前支持带 TrueType 轮廓的中文 TTF 和静态 TTC 字体。"
        case .alreadyConverted: return "这个合集已经是 PingFangUI 格式，无需再次转换。"
        case .tooLarge: return "字体文件过大，请选择不超过 128 MB 的字体。"
        case .unreadable: return "系统无法读取转换后的字体，未保存结果。"
        }
    }
}

nonisolated struct TrueTypeFile {
    struct Face {
        let tables: [String: Range<Int>]
        let names: [Int: String]
    }

    let bytes: Data
    let faces: [Face]
    let isCollection: Bool
    static let sizeLimit = 128 * 1024 * 1024

    init(url: URL, readingUI: Bool = false) throws {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= Self.sizeLimit else { throw FontConversionError.tooLarge }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= Self.sizeLimit else { throw FontConversionError.tooLarge }
        bytes = data
        isCollection = data.starts(with: "ttcf".utf8)
        faces = try data.fontFaceOffsets().map { offset in
            let kind = try data.fontUInt32(offset)
            let tables = try data.fontTableRanges(at: offset, limit: 128, requireUnique: true)
            guard let name = tables["name"], name.count <= 131072 else { throw FontConversionError.invalid }
            let names = try Self.readNames(data[name])
            if !readingUI && names[6]?.hasPrefix(".PingFangUI") == true && data.starts(with: "ttcf".utf8) {
                throw FontConversionError.alreadyConverted
            }
            guard kind == 0x00010000 || kind == 0x74727565,
                  tables["glyf"] != nil else { throw FontConversionError.unsupported }
            if !readingUI && tables["gvar"] != nil && data.starts(with: "ttcf".utf8) {
                throw FontConversionError.unsupported
            }
            let minimum = ["head": 54, "maxp": 32, "hhea": 36, "hmtx": 4, "OS/2": 78,
                           "cmap": 4, "post": 32, "loca": 4, "glyf": 1]
            guard minimum.allSatisfy({ (tables[$0.key]?.count ?? 0) >= $0.value }),
                  let head = tables["head"], let os2 = tables["OS/2"], let maxp = tables["maxp"],
                  head.count == 54, os2.count <= 1024,
                  try data.fontUInt32(head.lowerBound + 12) == 0x5F0F3CF5,
                  try data.fontUInt16(maxp.lowerBound + 4) > 0 else { throw FontConversionError.invalid }
            return Face(tables: tables, names: names)
        }
    }

    static func readNames(_ data: Data, postScriptOnly: Bool = false) throws -> [Int: String] {
        let base = data.startIndex
        let count = try data.fontUInt16(base + 2)
        let strings = try base + data.fontUInt16(base + 4)
        guard base + 6 + count * 12 <= strings, strings <= data.endIndex else { throw FontConversionError.invalid }
        var names = [Int: String]()
        for i in 0..<count {
            let record = base + 6 + i * 12
            let platform = try data.fontUInt16(record)
            let language = try data.fontUInt16(record + 4)
            let id = try data.fontUInt16(record + 6)
            if postScriptOnly {
                guard id == 6, platform == 0 || platform == 1 || platform == 3 else { continue }
            } else if ![0, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14].contains(id) { continue }
            let preferred = language == 0x409 && (!postScriptOnly || platform == 3)
            guard names[id] == nil || preferred else { continue }
            let length = try data.fontUInt16(record + 8)
            let start = try data.fontUInt16(record + 10) + strings
            guard start + length <= data.endIndex else { throw FontConversionError.invalid }
            if let value = String(data: data[start..<start+length], encoding: platform == 1 ? .macOSRoman : .utf16BigEndian) {
                if postScriptOnly && value.isEmpty { continue }
                names[id] = value
                if postScriptOnly && preferred { break }
            }
        }
        return names
    }
}

nonisolated struct TrueTypeWriter {
    private struct Record {
        let offset: Int
        let length: Int
        let checksum: UInt32
    }

    private struct BufferKey: Hashable {
        let pointer: UInt
        let count: Int
    }

    private var output: Data
    private var shared = [Range<Int>: Record]()
    private var generated = [Data: Record]()
    private var generatedByBuffer = [BufferKey: Record]()
    private var retained = [Data]()
    private var index = 0
    var byteCount: Int { output.count }

    init(faceCount: Int, sourceSize: Int) {
        output = Data(capacity: min(sourceSize + 256 * 1024, TrueTypeFile.sizeLimit))
        output.append(contentsOf: "ttcf".utf8)
        output.append32(0x00010000)
        output.append32(faceCount)
        output.append(Data(count: faceCount * 4))
    }

    mutating func append(_ face: TrueTypeFile.Face, in source: Data, replacing: [String: Data],
                         preservingAxes: Bool = false) throws {
        let excluded = preservingAxes ? ["DSIG"] : ["DSIG", "fvar", "STAT", "avar", "HVAR", "VVAR", "MVAR", "cvar", "gvar"]
        let tags = Set(face.tables.keys).subtracting(excluded).union(replacing.keys).sorted()
        let start = output.count
        output.put32(start, at: 12 + index * 4)
        index += 1
        let power = Int.bitWidth - tags.count.leadingZeroBitCount - 1
        let searchRange = 16 << power
        output.append32(0x00010000)
        output.append16(tags.count, searchRange, power, 16 * tags.count - searchRange)
        output.append(Data(count: tags.count * 16))

        for (i, tag) in tags.enumerated() {
            let record: Record
            if let data = replacing[tag] {
                let bufKey: BufferKey? = data.count >= 1024 ? data.withUnsafeBytes { raw in
                    raw.baseAddress.map { BufferKey(pointer: UInt(bitPattern: $0), count: raw.count) }
                } : nil
                if let bufKey, let existing = generatedByBuffer[bufKey] {
                    record = existing
                } else if let existing = generated[data] {
                    record = existing
                    if let bufKey {
                        generatedByBuffer[bufKey] = existing
                        retained.append(data)
                    }
                } else {
                    record = try write(data)
                    generated[data] = record
                    if let bufKey {
                        generatedByBuffer[bufKey] = record
                        retained.append(data)
                    }
                }
            } else if let range = face.tables[tag] {
                if let existing = shared[range] {
                    record = existing
                } else {
                    record = try write(source[range])
                    shared[range] = record
                }
            } else {
                throw FontConversionError.invalid
            }
            let p = start + 12 + i * 16
            output.replaceSubrange(p..<p+4, with: tag.utf8)
            output.put32(Int(record.checksum), at: p + 4)
            output.put32(record.offset, at: p + 8)
            output.put32(record.length, at: p + 12)
        }
    }

    private mutating func write(_ data: Data) throws -> Record {
        let offset = output.count
        guard offset + data.count <= TrueTypeFile.sizeLimit else { throw FontConversionError.tooLarge }
        output.append(data)
        while output.count % 4 != 0 { output.append(0) }
        return Record(offset: offset, length: data.count, checksum: checksum(from: offset))
    }

    private func checksum(from start: Int) -> UInt32 {
        output.withUnsafeBytes { bytes in
            var sum: UInt32 = 0
            var pos = start
            while pos < bytes.count {
                sum &+= bytes.loadUnaligned(fromByteOffset: pos, as: UInt32.self).bigEndian
                pos += 4
            }
            return sum
        }
    }

    func save(to url: URL) throws {
        try output.write(to: url, options: .withoutOverwriting)
    }
}

nonisolated extension RandomAccessCollection where Element == UInt8, Index == Int {
    func fontFaceOffsets(limit: Int = 512) throws -> [Int] {
        guard startIndex == 0, count >= 12 else { throw FontConversionError.invalid }
        guard starts(with: "ttcf".utf8) else { return [0] }
        let total = try fontUInt32(8)
        guard (1...limit).contains(total), 12 + total * 4 <= count else { throw FontConversionError.invalid }
        return try (0..<total).map { i in
            let offset = try fontUInt32(12 + i * 4)
            guard offset + 12 <= count else { throw FontConversionError.invalid }
            return offset
        }
    }

    func fontTableRanges(at base: Int, limit: Int = 256, requireUnique: Bool = false) throws -> [String: Range<Int>] {
        let total = try fontUInt16(base + 4)
        guard (1...limit).contains(total), base + 12 + total * 16 <= count else { throw FontConversionError.invalid }
        var tables = [String: Range<Int>]()
        for i in 0..<total {
            let record = base + 12 + i * 16
            let start = try fontUInt32(record + 8)
            let length = try fontUInt32(record + 12)
            guard start + length <= count,
                  let tag = String(bytes: self[record..<record+4], encoding: .ascii),
                  !requireUnique || tables[tag] == nil else { throw FontConversionError.invalid }
            if tables[tag] == nil { tables[tag] = start..<start + length }
        }
        return tables
    }

    func fontUInt16(_ offset: Int) throws -> Int {
        guard offset >= startIndex, offset + 2 <= endIndex else { throw FontConversionError.invalid }
        return Int(self[offset]) << 8 | Int(self[offset + 1])
    }

    func fontUInt32(_ offset: Int) throws -> Int {
        try fontUInt16(offset) << 16 | fontUInt16(offset + 2)
    }
}

nonisolated extension Data {
    mutating func append16(_ values: Int...) {
        for value in values {
            append(UInt8(truncatingIfNeeded: value >> 8))
            append(UInt8(truncatingIfNeeded: value))
        }
    }

    mutating func append32(_ value: Int) {
        append16(value >> 16, value)
    }

    mutating func put16(_ value: Int, at offset: Int) {
        self[offset] = UInt8(truncatingIfNeeded: value >> 8)
        self[offset + 1] = UInt8(truncatingIfNeeded: value)
    }

    mutating func put32(_ value: Int, at offset: Int) {
        for i in 0..<4 { self[offset + i] = UInt8(truncatingIfNeeded: value >> (24 - 8 * i)) }
    }
}
