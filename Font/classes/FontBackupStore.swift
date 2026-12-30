import Foundation

enum FontBackupStore {
    nonisolated private static let indexName = "index.json"
    nonisolated private static let lock = NSLock()
    nonisolated private static var fm: FileManager { .default }

    nonisolated private static var root: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FontBackups", isDirectory: true)
    }

    nonisolated private static var indexURL: URL { root.appendingPathComponent(indexName) }

    nonisolated private static func loadIndex() -> [String: String] {
        guard let data = try? Data(contentsOf: indexURL),
              let map = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return map
    }

    private static func saveIndex(_ map: [String: String]) {
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(map) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    static var backupCount: Int {
        loadIndex().filter { target, name in
            fm.fileExists(atPath: root.appendingPathComponent(name).path)
        }.count
    }

    static func hasBackup(for targetPath: String) -> Bool {
        guard let name = loadIndex()[targetPath] else { return false }
        return fm.fileExists(atPath: root.appendingPathComponent(name).path)
    }

    nonisolated static func backupData(for targetPath: String) -> Data? {
        if let name = loadIndex()[targetPath] {
            let url = root.appendingPathComponent(name)
            if let data = try? Data(contentsOf: url, options: .mappedIfSafe), !data.isEmpty { return data }
        }
        return nil
    }

    nonisolated static func liveData(for targetPath: String) -> Data? {
        if let data = try? Data(contentsOf: URL(fileURLWithPath: targetPath), options: .mappedIfSafe), !data.isEmpty {
            return data
        }
        return nil
    }

    nonisolated static func originalData(for targetPath: String) -> Data? {
        backupData(for: targetPath) ?? liveData(for: targetPath)
    }

    static func backupIfNeeded(targetPath: String) {
        lock.lock()
        defer { lock.unlock() }

        if hasBackup(for: targetPath) { return }

        try? fm.createDirectory(at: root, withIntermediateDirectories: true)

        var index = loadIndex()
        let fileName = (targetPath as NSString).lastPathComponent + ".\(index.count).bak"
        let dest = root.appendingPathComponent(fileName)
        if fm.fileExists(atPath: dest.path) { return }

        guard fm.fileExists(atPath: targetPath) else { return }
        do {
            try fm.copyItem(atPath: targetPath, toPath: dest.path)
        } catch {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: targetPath), options: .mappedIfSafe) else { return }
            guard !fm.fileExists(atPath: dest.path) else { return }
            try? data.write(to: dest, options: .withoutOverwriting)
        }

        guard fm.fileExists(atPath: dest.path) else { return }
        if index[targetPath] != nil { return }
        index[targetPath] = fileName
        saveIndex(index)
        globallogger.log("backed up original once: \(targetPath)")
    }

    static func allBackups() -> [(target: String, backup: URL)] {
        loadIndex().compactMap { target, name in
            let url = root.appendingPathComponent(name)
            guard fm.fileExists(atPath: url.path) else { return nil }
            return (target, url)
        }
    }
}
