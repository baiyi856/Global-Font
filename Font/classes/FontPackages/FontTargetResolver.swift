import Foundation

nonisolated enum FontTargetResolver {

    private static let searchRoots = [
        "/System/Library/Fonts/Core",
        "/System/Library/Fonts/CoreUI",
        "/System/Library/Fonts/CoreAddition",
        "/System/Library/Fonts/LanguageSupport",
        "/System/Library/PrivateFrameworks/FontServices.framework/CorePrivate",
        "/System/Library/Fonts",
    ]

    private static let directTargets: [String: [String]] = [
        "sfproroundedstatusbar.ttf": [
            "/System/Library/PrivateFrameworks/UIKitCore.framework/SFProRoundedStatusBar.ttf"
        ],
    ]

    private static let aliases: [String: [String]] = [
        "sfui.ttf": ["SFUI.ttf"],
        "sfuiitalic.ttf": ["SFUIItalic.ttf"],
        "sfuimono.ttf": ["SFUIMono.ttf"],
        "adtnumeric.ttf": ["ADTNumeric.ttc"],
        "adtnumeric.ttc": ["ADTNumeric.ttc"],
        "pingfang.ttc": ["PingFang.ttc"],
        "pingfangui.ttc": ["PingFangUI.ttc"],
        "applecoloremoji-160px.ttc": ["AppleColorEmoji-160px.ttc"],
        "applecoloremoji.ttc": ["AppleColorEmoji-160px.ttc"],
    ]

    private static let blockedFragments = [
        "applecoloremoji",
        "lastresort"
    ]

    static func isBlockedTarget(_ path: String) -> Bool {
        let lower = path.lowercased()
        return blockedFragments.contains { lower.contains($0) }
    }

    static func targetPath(for fileName: String) -> String {
        if let first = targetPaths(for: fileName).first { return first }
        if let known = directTargets[fileName.lowercased()]?.first { return known }
        return "/System/Library/Fonts/Core/\(fileName)"
    }

    private static let cacheLock = NSLock()
    private static var pathCache: [String: [String]] = [:]

    static func targetPaths(for fileName: String) -> [String] {
        let lower = fileName.lowercased()
        cacheLock.lock()
        if let cached = pathCache[lower] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let fm = FileManager.default
        var basenames = Set<String>([fileName])
        if let mapped = aliases[lower] {
            mapped.forEach { basenames.insert($0) }
        }

        let canonical = PingFangConverter.storedFilename(for: fileName)
        if canonical != fileName { basenames.insert(canonical) }

        basenames.insert((fileName as NSString).lastPathComponent)

        var found: [String] = []
        var seen = Set<String>()

        for key in Set(basenames.map { $0.lowercased() }) {
            guard let direct = directTargets[key] else { continue }
            for path in direct {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else { continue }
                guard !isBlockedTarget(path) else { continue }
                if seen.insert(path).inserted {
                    found.append(path)
                }
            }
        }

        for root in searchRoots {
            guard let enumerator = fm.enumerator(atPath: root) else { continue }
            for case let relative as String in enumerator {
                let name = (relative as NSString).lastPathComponent
                let match = basenames.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
                guard match else { continue }
                let full = (root as NSString).appendingPathComponent(relative)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: full, isDirectory: &isDir), !isDir.boolValue else { continue }
                guard !isBlockedTarget(full) else { continue }
                if seen.insert(full).inserted {
                    found.append(full)
                }
            }
        }

        cacheLock.lock()
        pathCache[lower] = found
        cacheLock.unlock()
        return found
    }
}
