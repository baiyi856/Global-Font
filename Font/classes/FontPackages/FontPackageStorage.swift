import CoreText
import Darwin
import Foundation

nonisolated struct FontPackageStorage: Sendable {
    private static let manifestName = ".font-package.json"
    private static let legacyManifestName = ".lara-font-package.json"
    private let documentsRoot: URL
    private var fileManager: FileManager { .default }

    init(documentsRoot: URL) {
        self.documentsRoot = documentsRoot
    }

    private var packagesRoot: URL { documentsRoot.appendingPathComponent("Fonts", isDirectory: true) }
    private var legacyPackagesRoot: URL { documentsRoot.appendingPathComponent("FontPackages", isDirectory: true) }
    private var legacyFontRoot: URL { documentsRoot.appendingPathComponent("Font", isDirectory: true) }

    private func directoryURL(for package: FontPackage) -> URL {
        packagesRoot.appendingPathComponent(package.storageName, isDirectory: true)
    }

    func loadPackages() throws -> [FontPackage] {
        try fileManager.createDirectory(at: packagesRoot, withIntermediateDirectories: true)
        try migrateLegacyStorageIfNeeded()
        let directories = try fileManager.contentsOfDirectory(
            at: packagesRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        return directories.compactMap { try? loadPackage(at: $0) }.sorted { $0.importedAt > $1.importedAt }
    }

    func refresh(_ package: FontPackage) throws -> FontPackage {
        guard let current = try loadPackage(at: directoryURL(for: package)), current.id == package.id else {
            throw FontPackageImportError.packageChanged
        }
        return current
    }

    func sourceURL(for file: FontPackageFile, in package: FontPackage) -> URL {
        directoryURL(for: package).appendingPathComponent(file.relativePath)
    }

    func rename(_ package: FontPackage, to name: String, directoryName: String) throws -> FontPackage {
        var updated = package
        updated.name = name
        updated.directoryName = directoryName
        let oldURL = directoryURL(for: package)
        let newURL = directoryURL(for: updated)
        let moved = oldURL.standardizedFileURL != newURL.standardizedFileURL
        if moved { try fileManager.moveItem(at: oldURL, to: newURL) }
        do {
            try writeManifest(updated)
            return updated
        } catch {
            if moved { try fileManager.moveItem(at: newURL, to: oldURL) }
            throw error
        }
    }

    func delete(_ package: FontPackage) throws {
        let directory = directoryURL(for: package)
        if fileManager.fileExists(atPath: directory.path) {
            try fileManager.removeItem(at: directory)
        }
    }

    func updatePackageScale(_ scale: Double?, for package: FontPackage) throws -> FontPackage {
        var updated = package
        let normalized = scale.map(FontScaler.clamped)
        updated.fontScale = normalized.flatMap { FontScaler.isDefault($0) ? nil : $0 }
        try writeManifest(updated)
        return updated
    }

    func updateFileScale(_ scale: Double?, for file: FontPackageFile, in package: FontPackage) throws -> FontPackage {
        guard let index = package.files.firstIndex(where: { $0.id == file.id }) else {
            throw FontPackageImportError.packageChanged
        }
        var updated = package
        updated.files[index].fontScale = scale.map(FontScaler.clamped)
        try writeManifest(updated)
        return updated
    }

    fileprivate typealias Input = (url: URL, action: PingFangConverter.ImportAction)

    struct ImportPlan: Sendable {
        fileprivate let groups: [[Input]]
        fileprivate let systemMajor: Int
        let urls: [URL]
        var isSinglePackage: Bool { groups.count == 1 }

        var suggestedName: String {
            let chinese = groups.first?.first { input in
                input.action != .original ||
                    ["pingfang.ttc", "pingfangui.ttc"].contains(input.url.lastPathComponent.lowercased())
            }
            return (chinese?.url ?? urls.first)?.deletingPathExtension().lastPathComponent ?? "新字体"
        }
    }

    private func withAccess<T>(to urls: [URL], _ body: () throws -> T) rethrows -> T {
        let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
        defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
        return try body()
    }

    private func withInputs<T>(_ sources: [URL], name: String, systemMajor: Int,
                               _ body: ([Input]) throws -> T) throws -> T {
        let urls = sources.filter(Self.isSupportedFont)
        guard !urls.isEmpty else { throw FontPackageImportError.noFontFiles(name) }
        return try withAccess(to: urls) {
            let inputs = try urls.map { ($0, try PingFangConverter.importAction(for: $0, systemMajor: systemMajor)) }
            return try body(inputs)
        }
    }

    func prepareImport(
        _ sources: [URL], name: String,
        systemMajor: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    ) throws -> ImportPlan {
        try withInputs(sources, name: name, systemMajor: systemMajor) { inputs in

            let chinese = inputs.filter { $0.action != .original }
            let split = chinese.count > 1
            var groups = split ? chinese.map { [$0] } : [inputs]
            if split {
                let other = inputs.filter { $0.action == .original }
                if !other.isEmpty { groups.append(other) }
            }

            return ImportPlan(groups: groups, systemMajor: systemMajor, urls: inputs.map(\.url))
        }
    }

    func importSources(_ plan: ImportPlan, name: String, existing: [FontPackage]) throws -> [FontPackage] {
        try withAccess(to: plan.urls) {
            let split = !plan.isSinglePackage
            try fileManager.createDirectory(at: packagesRoot, withIntermediateDirectories: true)
            var created = [URL]()
            var imported = [FontPackage]()
            do {
                for group in plan.groups {
                    let base = split && group.count == 1 ? group[0].url.deletingPathExtension().lastPathComponent : name
                    let directory = uniqueDirectoryName(for: base, in: existing + imported, excluding: nil)
                    let folder = packagesRoot.appendingPathComponent(directory, isDirectory: true)
                    try fileManager.createDirectory(at: folder, withIntermediateDirectories: false)
                    created.append(folder)
                    let files = try store(group, in: folder, existing: [], systemMajor: plan.systemMajor)
                    let package = FontPackage(
                        id: UUID(), name: split ? directory : name, importedAt: Date(),
                        files: files, directoryName: directory
                    )
                    try writeManifest(package)
                    imported.append(package)
                }
                return imported
            } catch {
                for folder in created { try? fileManager.removeItem(at: folder) }
                throw error
            }
        }
    }

    func appendSources(
        _ sources: [URL], to package: FontPackage,
        systemMajor: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    ) throws -> FontPackage {
        try withInputs(sources, name: package.name, systemMajor: systemMajor) { inputs in
            try update(package) { staging in
                let existing = try existingFiles(of: package, in: staging)
                return try store(inputs, in: staging, existing: existing, systemMajor: systemMajor)
            }
        }
    }

    private func update(_ package: FontPackage, files: (URL) throws -> [FontPackageFile]) throws -> FontPackage {
        let folder = directoryURL(for: package)
        guard readManifest(in: folder) == package else { throw FontPackageImportError.packageChanged }
        let staging = packagesRoot.appendingPathComponent(".import-" + UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: staging) }
        try fileManager.copyItem(at: folder, to: staging)
        var updated = package
        updated.files = try files(staging)
        if updated.files.contains(where: { $0.part == .clock }) {
            updated.clockRemoved = nil
        }
        updated.revision = UUID()
        try writeManifest(updated, in: staging)
        guard readManifest(in: folder) == package else { throw FontPackageImportError.packageChanged }
        guard renamex_np(staging.path, folder.path, UInt32(RENAME_SWAP)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return updated
    }

    private func clockTemplate(systemMajor: Int) -> Data? {
        let path = FontTargetResolver.targetPath(for: "ADTNumeric.ttc")
        let live = FontBackupStore.liveData(for: path)
        return FontPatcher.clockTemplate(live: live, backup: FontBackupStore.backupData(for: path),
                                         systemMajor: systemMajor)
    }

    private func preferredClockSource(in package: FontPackage) -> FontPackageFile? {
        let english = package.files.first { $0.selectionKey == "sfui.ttf" }
        let chinese = package.files.first { $0.part == .chinese }
        return english?.generated == true ? (chinese ?? english) : (english ?? chinese)
    }

    func repairSelectedClock(in selection: FontPackage,
                             systemMajor: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion) throws -> FontPackage? {
        guard let clock = selection.files.first(where: { $0.part == .clock && $0.generated == true }) else { return nil }
        let folder = directoryURL(for: selection)
        guard let package = readManifest(in: folder), package.id == selection.id, package.revision == selection.revision,
              let index = package.files.firstIndex(of: clock), clock.relativePath == "ADTNumeric.ttc" else {
            throw FontPackageImportError.packageChanged
        }
        let url = try localFile(clock, in: folder)
        let template = clockTemplate(systemMajor: systemMajor)

        let reference = template ?? FontPatcher.clockTemplate(
            live: try? Data(contentsOf: url, options: .mappedIfSafe), backup: nil, systemMajor: systemMajor)
        if FontPatcher.validateLockScreenFile(at: url, matching: reference) == nil { return nil }
        guard let template else {
            throw FontPackageImportError.generation(clock.fileName, "本机和备份中都没有匹配的锁屏模板。")
        }
        guard let source = preferredClockSource(in: package) else {
            throw FontPackageImportError.generation(clock.fileName, "字体包中缺少中文或英文字体源文件。")
        }
        return try update(package) { staging in
            let destination = try localFile(clock, in: staging)
            if fileManager.fileExists(atPath: destination.path) { try fileManager.removeItem(at: destination) }
            var files = package.files
            files[index] = try generate("ADTNumeric.ttc", from: localFile(source, in: staging),
                                        matching: template, in: staging)
            return files
        }
    }

    func ensureClock(in selection: FontPackage,
                     systemMajor: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion) throws -> FontPackage? {
        let folder = directoryURL(for: selection)
        guard let package = readManifest(in: folder), package.id == selection.id,
              package.revision == selection.revision,
              package.clockRemoved != true,
              !package.files.contains(where: { $0.part == .clock }),
              let template = clockTemplate(systemMajor: systemMajor),
              let source = preferredClockSource(in: package) else { return nil }
        return try update(package) { staging in
            var files = package.files
            let generated = try generate(
                "ADTNumeric.ttc",
                from: localFile(source, in: staging),
                matching: template,
                in: staging
            )
            files.append(generated)
            return files
        }
    }

    func removeFile(_ file: FontPackageFile, from package: FontPackage) throws -> FontPackage {
        let folder = directoryURL(for: package)
        guard readManifest(in: folder) == package, package.files.contains(file) else {
            throw FontPackageImportError.packageChanged
        }
        var updated = package
        updated.files = try existingFiles(of: package, in: folder)
        updated.revision = UUID()
        let original = try localFile(file, in: folder)
        guard updated.files.contains(file) else {
            try writeManifest(updated)
            return updated
        }
        updated.files.removeAll { $0.id == file.id }
        if file.part == .clock, !updated.files.contains(where: { $0.part == .clock }) {
            updated.clockRemoved = true
        }
        let trash = folder.appendingPathComponent("." + UUID().uuidString)
        try fileManager.moveItem(at: original, to: trash)
        do {
            try writeManifest(updated)
        } catch {
            try? fileManager.moveItem(at: trash, to: original)
            throw error
        }
        try? fileManager.removeItem(at: trash)
        return updated
    }

    private func localFile(_ file: FontPackageFile, in folder: URL) throws -> URL {
        let path = file.relativePath
        guard !path.isEmpty, !path.hasPrefix("."), !path.contains("/") else {
            throw FontPackageImportError.packageChanged
        }
        return folder.appendingPathComponent(path)
    }

    private func store(_ inputs: [Input], in folder: URL,
                       existing: [FontPackageFile], systemMajor: Int) throws -> [FontPackageFile] {
        var files = existing
        func removePrevious(_ name: String) throws {
            for file in files where file.fileName.lowercased() == name.lowercased() {
                try fileManager.removeItem(at: localFile(file, in: folder))
            }
            files.removeAll { $0.fileName.lowercased() == name.lowercased() }
        }
        let chineseFilename = PingFangConverter.outputFilename(for: systemMajor)
        for (url, action) in inputs {
            let name = action == .original ? PingFangConverter.storedFilename(for: url.lastPathComponent)
                                          : chineseFilename
            if action == .original, files.contains(where: { $0.fileName.lowercased() == name.lowercased() }),
               !Self.isReadableFont(url) { throw FontConversionError.unreadable }
            try removePrevious(name)
            let size: Int64
            let destination = folder.appendingPathComponent(name)
            if action == .convert {
                size = try PingFangConverter.convert(url, in: folder, systemMajor: systemMajor)
            } else if action == .existingUI, let repaired = try? PingFangConverter.repairUI(url, to: destination) {
                size = repaired
            } else {
                try fileManager.copyItem(at: url, to: destination)
                size = Int64(try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            }
            files.append(FontPackageFile(relativePath: name, fileName: name, byteCount: size))
        }

        guard let chinese = inputs.last(where: { $0.action != .original }) else { return files }
        let preserved = files.filter { chinese.action == .existingUI || $0.generated != true }
        func supplied(_ name: String) -> FontPackageFile? {
            preserved.first { $0.fileName.caseInsensitiveCompare(name) == .orderedSame }
        }

        let pingFangUI = chinese.action == .existingUI ? chinese.url
            : folder.appendingPathComponent(chineseFilename)
        let ui: FontPackageFile
        if let english = supplied("SFUI.ttf") {
            ui = english
        } else {
            try removePrevious("SFUI.ttf")
            let templatePath = FontTargetResolver.targetPath(for: "SFUI.ttf")
            guard let target = FontBackupStore.originalData(for: templatePath)
                ?? (try? Data(contentsOf: URL(fileURLWithPath: templatePath), options: .mappedIfSafe)) else {
                throw FontPackageImportError.generation("SFUI.ttf", "无法读取本机字体模板。")
            }
            ui = try generate("SFUI.ttf", from: pingFangUI, matching: target, in: folder)
            files.append(ui)
        }
        let source = try localFile(ui, in: folder)
        let clock = "ADTNumeric.ttc"
        if !files.contains(where: { $0.part == .clock && $0.generated != true }) {

            if let template = clockTemplate(systemMajor: systemMajor) {
                try removePrevious(clock)

                files.append(try generate(clock, from: source, matching: template, in: folder))
            }
        }

        var batteryNames: [String] = []
        if systemMajor >= 26 { batteryNames.append("SFUIRounded.ttf") }
        if systemMajor >= 27 { batteryNames.append(PingFangConverter.statusBarFilename) }
        for name in batteryNames where supplied(name) == nil {
            try removePrevious(name)
            try fileManager.copyItem(at: source, to: folder.appendingPathComponent(name))
            files.append(FontPackageFile(relativePath: name, fileName: name,
                                         byteCount: ui.byteCount, generated: true))
        }

        let symbolsName = PingFangConverter.cjkSymbolsFilename
        if supplied(symbolsName) == nil, PingFangConverter.hasJapaneseCoverage(at: pingFangUI) {
            let tplPath = FontTargetResolver.targetPath(for: symbolsName)
            if let template = FontBackupStore.originalData(for: tplPath)
                ?? (try? Data(contentsOf: URL(fileURLWithPath: tplPath), options: .mappedIfSafe)) {
                try removePrevious(symbolsName)
                if let generated = try? generate(symbolsName, from: pingFangUI, matching: template, in: folder) {
                    files.append(generated)
                } else {
                    try? fileManager.removeItem(at: folder.appendingPathComponent(symbolsName))
                }
            }
        }

        return files
    }

    private static func isReadableFont(_ url: URL) -> Bool {
        guard let fonts = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) else { return false }
        return CFArrayGetCount(fonts) > 0
    }

    private func generate(_ name: String, from source: URL, matching target: Data,
                          in folder: URL) throws -> FontPackageFile {
        var input = try Data(contentsOf: source, options: .mappedIfSafe)
        if let offset = try input.fontFaceOffsets().first {
            let tables = try input.fontTableRanges(at: offset)
            if tables["glyf"] == nil,
               tables["hvgl"] != nil || tables["CFF "] != nil || tables["CFF2"] != nil {

                let existingSFUI = folder.appendingPathComponent("SFUI.ttf")
                if name == "SFUI.ttf" || !fileManager.fileExists(atPath: existingSFUI.path) {
                    input = try TrueTypeSubset.latinOutlines(at: source, matching: target)
                } else {
                    input = try Data(contentsOf: existingSFUI, options: .mappedIfSafe)
                }
            }
        }
        let output = folder.appendingPathComponent(name)
        let bytes: Data
        let glyphs: TrueTypeSubset.GlyphSet
        if name == "SFUI.ttf" {
            glyphs = .latin
        } else if name == "ADTNumeric.ttc" {
            glyphs = .clock
        } else {
            glyphs = .all
        }
        switch FontPatcher.prepare(target: target, source: input, glyphs: glyphs) {
        case .adapted(let data, _): bytes = data
        case .failed(let reason): throw FontPackageImportError.generation(name, reason)
        case .unchanged: throw FontPackageImportError.generation(name, "源字体格式不匹配。")
        }
        try bytes.write(to: output, options: .withoutOverwriting)
        if name == "ADTNumeric.ttc" {
            if let reason = FontPatcher.validateLockScreenFile(at: output, matching: target) {
                throw FontPackageImportError.generation(name, reason)
            }
        } else if name == PingFangConverter.cjkSymbolsFilename {
            if bytes.count > target.count || !Self.isReadableFont(output) {
                throw FontPackageImportError.generation(name, "无法生成符合大小限制的日文符号字体。")
            }
        } else if bytes.starts(with: "ttcf".utf8) || !Self.isReadableFont(output) {
            throw FontPackageImportError.generation(name, "无法读取生成的英文字体。")
        }
        return FontPackageFile(relativePath: name, fileName: name, byteCount: Int64(bytes.count), generated: true)
    }

    private func readManifest(in directory: URL) -> FontPackage? {
        guard let manifest = existingManifest(in: directory),
              let data = try? Data(contentsOf: manifest),
              let package = try? JSONDecoder().decode(FontPackage.self, from: data) else { return nil }
        return package
    }

    private func existingFiles(of package: FontPackage, in directory: URL) throws -> [FontPackageFile] {
        let names = Set(try fileManager.contentsOfDirectory(atPath: directory.path))
        return package.files.filter { names.contains($0.relativePath) }
    }

    private func loadPackage(at directory: URL) throws -> FontPackage? {
        guard var package = readManifest(in: directory) else { return nil }
        let files = try existingFiles(of: package, in: directory)
        if files != package.files || package.directoryName != directory.lastPathComponent {
            package.files = files
            package.revision = UUID()
            package.directoryName = directory.lastPathComponent
            try writeManifest(package, in: directory)
        }
        return package
    }

    private func existingManifest(in directory: URL) -> URL? {
        let current = directory.appendingPathComponent(Self.manifestName)
        if fileManager.fileExists(atPath: current.path) { return current }
        let legacy = directory.appendingPathComponent(Self.legacyManifestName)
        return fileManager.fileExists(atPath: legacy.path) ? legacy : nil
    }

    private func writeManifest(_ package: FontPackage, in staging: URL? = nil) throws {
        let directory = staging ?? directoryURL(for: package)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(package)
        try data.write(to: directory.appendingPathComponent(Self.manifestName), options: .atomic)
        let legacyManifest = directory.appendingPathComponent(Self.legacyManifestName)
        if fileManager.fileExists(atPath: legacyManifest.path) { try? fileManager.removeItem(at: legacyManifest) }
    }

    private func migrateLegacyStorageIfNeeded() throws {
        if fileManager.fileExists(atPath: legacyFontRoot.path) {
            let items = (try? fileManager.contentsOfDirectory(at: legacyFontRoot, includingPropertiesForKeys: nil)) ?? []
            for item in items {
                let dest = packagesRoot.appendingPathComponent(item.lastPathComponent)
                if !fileManager.fileExists(atPath: dest.path) {
                    try? fileManager.moveItem(at: item, to: dest)
                }
            }
            if (try? fileManager.contentsOfDirectory(atPath: legacyFontRoot.path).isEmpty) == true {
                try? fileManager.removeItem(at: legacyFontRoot)
            }
        }

        guard fileManager.fileExists(atPath: legacyPackagesRoot.path) else { return }
        let legacyDirectories = try fileManager.contentsOfDirectory(
            at: legacyPackagesRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        var occupied = Set(((try? fileManager.contentsOfDirectory(atPath: packagesRoot.path)) ?? []).map { $0.lowercased() })
        for directory in legacyDirectories {
            guard var package = readManifest(in: directory) else { continue }
            let directoryName = availableDirectoryName(for: package.name, occupied: &occupied)
            let destination = packagesRoot.appendingPathComponent(directoryName, isDirectory: true)
            try fileManager.moveItem(at: directory, to: destination)
            package.directoryName = directoryName
            try writeManifest(package)
        }
        if (try? fileManager.contentsOfDirectory(atPath: legacyPackagesRoot.path).isEmpty) == true {
            try? fileManager.removeItem(at: legacyPackagesRoot)
        }
    }

    func uniqueDirectoryName(for displayName: String, in packages: [FontPackage], excluding excludedID: UUID?) -> String {
        let excludedDirectoryName = packages.first(where: { $0.id == excludedID }).map {
            $0.storageName.lowercased()
        }
        var occupied = Set(packages.compactMap { package -> String? in
            guard package.id != excludedID else { return nil }
            return package.storageName.lowercased()
        })
        return availableDirectoryName(for: displayName, occupied: &occupied, allowedExisting: excludedDirectoryName)
    }

    private func availableDirectoryName(
        for displayName: String,
        occupied: inout Set<String>,
        allowedExisting: String? = nil
    ) -> String {
        let sanitized = sanitizedDirectoryName(displayName)
        var candidate = sanitized
        var suffix = 2
        while occupied.contains(candidate.lowercased()) || (
            candidate.lowercased() != allowedExisting &&
            fileManager.fileExists(atPath: packagesRoot.appendingPathComponent(candidate).path)
        ) {
            candidate = "\(sanitized) \(suffix)"
            suffix += 1
        }
        occupied.insert(candidate.lowercased())
        return candidate
    }

    private func sanitizedDirectoryName(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = name.components(separatedBy: invalid).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return cleaned.isEmpty ? "未命名字体" : String(cleaned.prefix(80))
    }

    private static func isSupportedFont(_ url: URL) -> Bool {
        ["ttf", "ttc", "otf"].contains(url.pathExtension.lowercased())
    }
}
