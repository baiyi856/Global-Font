import Combine
import CoreText
import Foundation

@MainActor
final class FontPackageStore: ObservableObject {
    private static let selectionKey = "fontPackage.selectedFiles"
    private static let lastAppliedPackageKey = "fontPackage.lastAppliedID"

    private let defaults: UserDefaults
    private let storage: FontPackageStorage
    private let previews = FontPreviewCache()

    @Published private(set) var packages: [FontPackage] = []
    @Published private(set) var picks: [String: UUID] = [:] {
        didSet { defaults.set(try? JSONEncoder().encode(picks), forKey: Self.selectionKey) }
    }

    init(documentsRoot: URL = URL.documentsDirectory, defaults: UserDefaults = .standard) {
        storage = FontPackageStorage(documentsRoot: documentsRoot)
        self.defaults = defaults
        reload()
    }

    var selectedPackage: FontPackage? {
        guard let id = picks.values.first,
              var package = packages.first(where: { $0.id == id }) else { return nil }
        package.files = package.files.filter { picks[$0.selectionKey] == id }
        return package.files.isEmpty ? nil : package
    }

    func select(_ package: FontPackage) {

        guard !package.files.isEmpty, picks.values.first != package.id else { return }
        picks = package.files.reduce(into: [:]) { $0[$1.selectionKey] = package.id }
    }

    func toggle(_ file: FontPackageFile, in package: FontPackage) {
        guard package.files.contains(file) else { return }
        let key = file.selectionKey
        if picks.values.first != package.id {
            picks = [key: package.id]
        } else {
            picks[key] = picks[key] == nil ? package.id : nil
        }
    }

    private func prunePicks() {
        let valid = picks.filter { key, id in
            packages.contains { $0.id == id && $0.files.contains { $0.selectionKey == key } }
        }

        if Set(valid.values).count > 1 { picks = [:] }
        else if valid != picks { picks = valid }
    }

    func refreshSelectedPackage() throws -> FontPackage? {
        guard let id = picks.values.first, let index = packages.firstIndex(where: { $0.id == id }) else { return nil }
        let current = try storage.refresh(packages[index])
        if current != packages[index] {
            packages[index] = current
            prunePicks()
            previews.clear()
        }
        return selectedPackage
    }

    func reload() {
        previews.clear()
        do {
            packages = try storage.loadPackages()
            if let data = defaults.data(forKey: Self.selectionKey),
               let saved = try? JSONDecoder().decode([String: UUID].self, from: data) {
                picks = saved
                prunePicks()
                return
            }
            if let data = defaults.data(forKey: "fontPackage.selectedParts"),
               let old = try? JSONDecoder().decode([FontPart: UUID].self, from: data) {
                picks = packages.reduce(into: [:]) { result, package in
                    for file in package.files where old[file.part] == package.id {
                        result[file.selectionKey] = package.id
                    }
                }
                prunePicks()
                return
            }
            let previous = defaults.string(forKey: "fontPackage.selectedID").flatMap(UUID.init)
            let lastApplied = defaults.string(forKey: Self.lastAppliedPackageKey).flatMap(UUID.init)
            if let package = packages.first(where: { $0.id == previous })
                ?? packages.first(where: { $0.id == lastApplied }) ?? packages.first {
                select(package)
            }
        } catch {
            packages = []
            picks = [:]
        }
    }

    func rememberApplied(_ package: FontPackage) {
        defaults.set(package.id.uuidString, forKey: Self.lastAppliedPackageKey)
    }

    nonisolated func preparedFiles(in selection: FontPackage) throws -> [FontPackageFile] {
        let updated = try storage.repairSelectedClock(in: selection)
            ?? storage.ensureClock(in: selection)
        guard let updated else { return selection.files }
        Task { @MainActor in
            guard let index = packages.firstIndex(where: { $0.id == updated.id }),
                  packages[index].revision == selection.revision else { return }
            packages[index] = updated
            previews.clear()
        }
        let selected = Set(selection.files.map(\.id))
        return updated.files.filter {
            selected.contains($0.id) || ($0.part == .clock && $0.generated == true)
        }
    }

    private func suggestedName(for urls: [URL]) -> String {
        guard let first = urls.first else { return "新字体" }
        if urls.count == 1 { return first.deletingPathExtension().lastPathComponent }

        let stems = urls.map { $0.deletingPathExtension().lastPathComponent }
        let sharedPrefix = stems.dropFirst().reduce(stems[0]) { String($0.commonPrefix(with: $1)) }
        let cleaned = sharedPrefix.trimmingCharacters(in: CharacterSet(charactersIn: "-_ "))
        return cleaned.count >= 2 ? cleaned : "全局字体"
    }

    func prepareImport(_ urls: [URL]) async throws -> FontPackageStorage.ImportPlan {
        let name = suggestedName(for: urls)
        return try await Task.detached(priority: .userInitiated) { [storage] in
            try storage.prepareImport(urls, name: name)
        }.value
    }

    @discardableResult
    func importFiles(_ plan: FontPackageStorage.ImportPlan, named rawName: String = "") async throws -> FontPackage {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = plan.isSinglePackage ? plan.suggestedName : suggestedName(for: plan.urls)
        let name = uniqueName(trimmed.isEmpty ? fallback : trimmed, excluding: nil)
        let imported = try await Task.detached(priority: .userInitiated) { [storage, packages] in
            try storage.importSources(plan, name: name, existing: packages)
        }.value
        guard let first = imported.first else { throw FontPackageImportError.noFontFiles(name) }
        let selectNew = packages.isEmpty || selectedPackage.map(packages.contains) == true
        packages.insert(contentsOf: imported, at: 0)
        if selectNew { select(first) }
        return first
    }

    func appendFiles(_ urls: [URL], to packageID: UUID) async throws {
        guard let package = packages.first(where: { $0.id == packageID }) else {
            throw FontPackageImportError.packageChanged
        }
        let result = try await Task.detached(priority: .userInitiated) { [storage] in
            try storage.appendSources(urls, to: package)
        }.value
        guard let index = packages.firstIndex(where: { $0.id == packageID }) else {
            throw FontPackageImportError.packageChanged
        }
        previews.clear()
        packages[index] = result
        prunePicks()
    }

    func removeFile(_ file: FontPackageFile, from package: FontPackage) throws {
        guard let index = packages.firstIndex(of: package) else { throw FontPackageImportError.packageChanged }
        packages[index] = try storage.removeFile(file, from: package)
        prunePicks()
        previews.clear()
    }

    func rename(_ package: FontPackage, to rawName: String) throws {
        guard let index = packages.firstIndex(where: { $0.id == package.id }) else { return }
        let name = uniqueName(rawName, excluding: package.id)
        let directory = storage.uniqueDirectoryName(for: name, in: packages, excluding: package.id)
        let updated = try storage.rename(packages[index], to: name, directoryName: directory)
        previews.clear()
        packages[index] = updated
    }

    func delete(_ package: FontPackage) throws {
        guard let index = packages.firstIndex(where: { $0.id == package.id }) else { return }
        try storage.delete(packages[index])
        previews.clear()
        packages.remove(at: index)
        prunePicks()
    }

    func setPackageScale(_ scale: Double?, for packageID: UUID) {
        guard let index = packages.firstIndex(where: { $0.id == packageID }) else { return }
        if let updated = try? storage.updatePackageScale(scale, for: packages[index]) {
            packages[index] = updated
        }
    }

    func setFileScale(_ scale: Double?, for file: FontPackageFile, in packageID: UUID) {
        guard let index = packages.firstIndex(where: { $0.id == packageID }) else { return }
        if let updated = try? storage.updateFileScale(scale, for: file, in: packages[index]) {
            packages[index] = updated
        }
    }

    nonisolated func sourceURL(for file: FontPackageFile, in package: FontPackage) -> URL {
        storage.sourceURL(for: file, in: package)
    }

    func previewFont(for package: FontPackage, file: FontPackageFile, size: CGFloat) async -> CTFont? {
        return await previews.font(at: sourceURL(for: file, in: package), size: size, chinese: file.part == .chinese)
    }

    func previewDescriptor(for package: FontPackage, file: FontPackageFile) async -> CTFontDescriptor? {
        return await previews.descriptor(at: sourceURL(for: file, in: package), chinese: file.part == .chinese)
    }

    private func normalizedDisplayName(_ rawName: String) -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未命名字体" : trimmed
    }

    private func uniqueName(_ input: String, excluding excludedID: UUID?) -> String {
        let rawName = normalizedDisplayName(input)
        let existing = Set(packages.filter { $0.id != excludedID }.map { $0.name.lowercased() })
        guard existing.contains(rawName.lowercased()) else { return rawName }
        var suffix = 2
        while existing.contains("\(rawName) \(suffix)".lowercased()) { suffix += 1 }
        return "\(rawName) \(suffix)"
    }
}
