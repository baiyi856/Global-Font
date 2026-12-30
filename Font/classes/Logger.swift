import Darwin
import Foundation

let globallogger = Logger()

final class Logger {
    private let queue = DispatchQueue(label: "com.baiy.Fonts.logger")
    private var stdoutPipe: Pipe?
    private var pending = ""
    private var originalStdout: Int32 = -1
    private var originalStderr: Int32 = -1
    private var logFileURL: URL?
    private var logFileHandle: FileHandle?

    private static let symbolOnlyChars = CharacterSet(charactersIn: "0123456789-+|*.:(){}[]/\\_ \t")
    private static let ignoredSubstrings = [
        "Faulty glyph", "outline detected - replacing with a space/null glyph",
        "Gesture:", "tcp_output [", "Error Domain=", "com.apple.UIKit.dragInitiation",
        "OSLOG", "_UISystemGestureGateGestureRecognizer", "NSError", "UITouch",
        "com.apple", "gestureRecognizers", "graph: {(", "UILongPressGestureRecognizer",
        "UIScrollViewPanGestureRecognizer", "UIScrollViewDelayedTouchesBeganGestureRecognizer",
        "_UISwipeActionPanGestureRecognizer", "_UISecondaryClickDriverGestureRecognizer",
        "SwiftUI.UIHostingViewDebugLayer", "ValueType:", "EventType:", "AttributeDataLength:",
        "AttributeData:", "SenderID:", "Timestamp:", "TransducerType:", "TransducerIndex:",
        "GenerationCount:", "WillUpdateMask:", "DidUpdateMask:", "Pressure:",
        "AuxiliaryPressure:", "TiltX:", "TiltY:", "MajorRadius:", "MinorRadius:",
        "Accuracy:", "Quality:", "Density:", "Irregularity:", "Range:", "Touch:",
        "Events:", "ChildEvents:", "DisplayIntegrated:", "BuiltIn:", "EventMask:",
        "ButtonMask:", "Flags:", "Identity:", "Twist:", "X:", "Y:", "Z:",
        "Total Latency:", "Timestamp type:", "lara[", "};", "NSLayoutConstraint", "   \"",
    ]

    init() {
        setupLogFile()
    }

    func log(_ message: String) {
        queue.async {
            self.writeFiltered([message])
        }
    }

    func divider() {}

    func capture() {
        queue.sync {
            guard stdoutPipe == nil else { return }
            reopenLogFileIfNeeded()

            let pipe = Pipe()
            stdoutPipe = pipe
            originalStdout = dup(STDOUT_FILENO)
            originalStderr = dup(STDERR_FILENO)

            setvbuf(stdout, nil, _IOLBF, 0)
            setvbuf(stderr, nil, _IOLBF, 0)
            dup2(pipe.fileHandleForWriting.fileDescriptor, STDOUT_FILENO)
            dup2(pipe.fileHandleForWriting.fileDescriptor, STDERR_FILENO)

            pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8), !chunk.isEmpty else { return }
                self?.queue.async {
                    self?.consumeRawChunk(chunk)
                }
            }
        }
    }

    private func consumeRawChunk(_ chunk: String) {
        var lines = (pending + chunk).components(separatedBy: "\n")
        pending = lines.removeLast()
        if !lines.isEmpty {
            writeFiltered(lines)
        }
    }

    private func writeFiltered(_ lines: [String]) {
        let filtered = lines.filter { !shouldIgnore($0) }
        guard !filtered.isEmpty else { return }
        let block = filtered.joined(separator: "\n") + "\n"
        if let handle = logFileHandle, let data = block.data(using: .utf8) {
            try? handle.write(contentsOf: data)
            try? handle.synchronize()
        }
        guard originalStdout != -1 else { return }
        block.withCString { ptr in
            _ = Darwin.write(originalStdout, ptr, strlen(ptr))
        }
    }

    private func shouldIgnore(_ message: String) -> Bool {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        if trimmed == ")}" || trimmed == ")}," || trimmed == ")}))" { return true }
        if trimmed.unicodeScalars.allSatisfy({ Self.symbolOnlyChars.contains($0) }) { return true }
        return Self.ignoredSubstrings.contains { message.contains($0) }
    }

    private func setupLogFile() {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = docs.appendingPathComponent("Font.log")
        logFileURL = url

        try? fm.removeItem(at: docs.appendingPathComponent("lara.log"))
        let docsSlide = docs.appendingPathComponent("krw_slide_cache.txt")
        let cachesSlide = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("krw_slide_cache.txt")
        if !fm.fileExists(atPath: docsSlide.path), fm.fileExists(atPath: cachesSlide.path) {
            try? fm.moveItem(at: cachesSlide, to: docsSlide)
        }
        try? fm.removeItem(at: url)
        fm.createFile(atPath: url.path, contents: nil, attributes: [.protectionKey: FileProtectionType.none])

        logFileHandle = try? FileHandle(forWritingTo: url)
        _ = try? logFileHandle?.seekToEnd()

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        if let data = "Font started: \(formatter.string(from: Date()))\n".data(using: .utf8) {
            try? logFileHandle?.write(contentsOf: data)
            try? logFileHandle?.synchronize()
        }
    }

    private func reopenLogFileIfNeeded() {
        guard logFileHandle == nil, let url = logFileURL else { return }
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.protectionKey: FileProtectionType.none])
        }
        logFileHandle = try? FileHandle(forWritingTo: url)
        _ = try? logFileHandle?.seekToEnd()
    }
}
