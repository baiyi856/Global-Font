import Combine
import Foundation
import UIKit

enum FontActivationState: Equatable {
    case checking
    case idle
    case activating
    case ready
    case unsupported
    case failed
}

struct FontAppNotice: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let offersRespring: Bool
}

final class FontAppModel: ObservableObject {
    @Published private(set) var activationState: FontActivationState = .checking
    @Published private(set) var operationTitle = "正在检测设备"
    @Published private(set) var operationDetail = "读取系统版本与设备型号"
    @Published private(set) var progress: Double = 0
    @Published private(set) var isBusy = false
    @Published private(set) var lastAppliedName: String?
    @Published private(set) var lastAppliedAt: Date?
    @Published var notice: FontAppNotice?

    let manager: FontAppManager
    private var cancellables: Set<AnyCancellable> = []

    init(manager: FontAppManager = .shared) {
        self.manager = manager
        self.lastAppliedName = UserDefaults.standard.string(forKey: "font.lastAppliedName")
        self.lastAppliedAt = UserDefaults.standard.object(forKey: "font.lastAppliedAt") as? Date

        manager.$dsprogress
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in
                guard let self, self.activationState == .activating,
                      self.operationTitle == "正在激活权限" else { return }
                self.progress = 0.08 + (value * 0.47)
                if value < 0.30 {
                    self.operationDetail = "准备内核环境"
                } else if value < 0.55 {
                    self.operationDetail = "正在扫描内存（可能较慢，请勿退出）"
                } else if value < 0.75 {
                    self.operationDetail = "正在等待内存整理 / 定位内核"
                } else {
                    self.operationDetail = "正在完成权限初始化"
                }
            }
            .store(in: &cancellables)

        manager.$vfsprogress
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in
                guard let self, self.activationState == .activating,
                      self.operationTitle == "正在准备文件权限" else { return }
                self.progress = max(self.progress, 0.76 + (value * 0.22))
            }
            .store(in: &cancellables)

        manager.$dsready
            .receive(on: DispatchQueue.main)
            .sink { [weak self] ready in
                guard let self, FontExploitBackend.current == .aneF2 else { return }
                if !ready, self.activationState == .ready {
                    self.activationState = .idle
                    self.progress = 0
                }
            }
            .store(in: &cancellables)
    }

    var deviceSummary: String {
        let version = UIDevice.current.systemVersion
        return "\(devicemarketingname()) · iOS \(version)"
    }

    var statusTitle: String {
        switch activationState {
        case .checking: return "检测中"
        case .idle: return "权限未激活"
        case .activating: return "正在激活权限"
        case .ready: return "权限已激活"
        case .unsupported: return "不支持"
        case .failed: return "激活失败"
        }
    }

    private var ios18LimitMessage: String? {
        guard exceedsIOS18Limit(ProcessInfo.processInfo.operatingSystemVersion) else { return nil }
        return "当前系统为 iOS \(UIDevice.current.systemVersion)，iOS 18 系列最高支持 18.7.1。"
    }

    var statusMessage: String {
        switch activationState {
        case .checking:
            return "正在检测设备与系统版本"
        case .idle:
            return "应用字体时会自动激活本次会话"
        case .activating:
            return operationDetail
        case .ready:
            return "权限已就绪，可以批量应用字体"
        case .unsupported:
            return ios18LimitMessage ?? "此设备或系统版本不在当前支持范围内"
        case .failed:
            return "点击重试，技术日志仅在失败时保留"
        }
    }

    var lastAppliedSummary: String? {
        guard let lastAppliedName, let lastAppliedAt else { return nil }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .short
        return "上次应用：\(lastAppliedName) · \(formatter.localizedString(for: lastAppliedAt, relativeTo: Date()))"
    }

    private var defersLegacySandboxEscape: Bool {
        FontExploitBackend.current == .darkSword &&
            ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 26
    }

    func prepare() {
        guard activationState == .checking else { return }

        guard !isunsupported() else {
            activationState = .unsupported
            operationTitle = "设备不受支持"
            operationDetail = "请确认 iOS 版本、芯片型号与调试器状态"
            return
        }

        if FontExploitBackend.current == .aneF2 {

            _ = RemoteProfileUpdater.shared.ensureProfileForStartup()
            f2_offsets_init()
            f2_init_offsets()

            manager.hasOffsets = false
        } else {

            init_offsets()
            offsets_init()
            manager.hasOffsets = emergencyfixfunctiontobereplacedlateronquestionmark()
        }

        if manager.dsready && (manager.vfsready || manager.sbxready) {
            activationState = .ready
            progress = 1
            return
        }

        activationState = .idle
        progress = 0
    }

    func activate() {
        ensureActivated { _ in }
    }

    func apply(_ package: FontPackage, from store: FontPackageStore) {
        guard !package.files.isEmpty else {
            notice = FontAppNotice(title: "字体包为空", message: "请重新选择一个或多个字体文件。", offersRespring: false)
            return
        }

        ensureActivated { [weak self] success in
            guard success, let self else { return }
            self.performApply(package, from: store)
        }
    }

    func respring() {
        manager.respring()
    }

    func restoreOriginalFonts() {
        ensureActivated { [weak self] success in
            guard success, let self else { return }
            let backups = FontBackupStore.allBackups()
            guard !backups.isEmpty else {
                self.notice = FontAppNotice(title: "没有备份", message: "还没有可还原的原机字体。请先成功应用一次字体。", offersRespring: false)
                return
            }

            self.beginOperation(title: "正在还原字体", detail: "从 FontBackups 写回原机字体", progress: 0.1)
            DispatchQueue.global(qos: .userInitiated).async {
                if !self.defersLegacySandboxEscape { self.waitForSandboxEscape() }
                var okCount = 0
                for (index, item) in backups.enumerated() {
                    let size = (try? FileManager.default.attributesOfItem(atPath: item.backup.path)[.size] as? NSNumber)?.int64Value ?? 0
                    if self.overwriteFontFile(target: item.target, source: item.backup.path, sourceSize: size) {
                        okCount += 1
                        globallogger.log("restored \(item.target)")
                    } else {
                        globallogger.log("restore failed \(item.target)")
                    }
                    DispatchQueue.main.async {
                        self.operationDetail = "已还原 \(index + 1) / \(backups.count)"
                        self.progress = Double(index + 1) / Double(backups.count)
                    }
                }
                self.finishSystemFontMutation(didModify: okCount > 0)
                DispatchQueue.main.async {
                    self.endOperation()
                    self.notice = FontAppNotice(
                        title: okCount == backups.count ? "字体已还原" : "部分字体还原失败",
                        message: okCount > 0 ? "注销生效。" : "没有成功还原任何字体。",
                        offersRespring: okCount > 0
                    )
                }
            }
        }
    }

    private func ensureActivated(completion: @escaping (Bool) -> Void) {
        if manager.dsready && (manager.vfsready || manager.sbxready) {
            activationState = .ready
            completion(true)
            return
        }

        guard !isBusy else {
            completion(false)
            return
        }
        guard !isunsupported() else {
            activationState = .unsupported
            notice = FontAppNotice(
                title: "当前设备不受支持",
                message: ios18LimitMessage ?? "请确认系统版本、芯片型号。",
                offersRespring: false
            )
            completion(false)
            return
        }

        activationState = .activating
        beginOperation(title: "正在激活权限", detail: "正在获取系统写入权限", progress: 0.08)
        if FontExploitBackend.current == .aneF2 {

            if !lara_profile_ready() {
                _ = RemoteProfileUpdater.shared.ensureProfileForStartup()
            }
            f2_offsets_init()
            f2_init_offsets()
            if !lara_profile_ready() {

                let sem = DispatchSemaphore(value: 0)
                RemoteProfileUpdater.shared.refreshProfile { ok, status in
                    print("[profile] refreshProfile ok=\(ok) status=\(status)")
                    fflush(stdout)
                    sem.signal()
                }
                _ = sem.wait(timeout: .now() + 30)
                f2_offsets_init()
                f2_init_offsets()
            }
            guard lara_profile_ready() else {
                activationFailed("未找到适用于当前 iOS 27 设备的已签名偏移配置，请联网后重试。", completion: completion)
                return
            }
        } else {
            offsets_init()
        }

        if manager.dsready {
            prepareOffsets(completion: completion)
            return
        }

        runExploitThenPrepare(completion: completion)
    }

    private func runExploitThenPrepare(completion: @escaping (Bool) -> Void) {
        operationTitle = "正在激活权限"
        operationDetail = "正在获取系统写入权限"
        manager.run { [weak self] success in
            guard let self else { return }
            guard success else {
                self.activationFailed("内核漏洞运行失败。请关闭其他应用、重新打开全局字体后再试。", completion: completion)
                return
            }
            self.prepareOffsets(completion: completion)
        }
    }

    private func prepareOffsets(completion: @escaping (Bool) -> Void) {
        if manager.hasOffsets {
            prepareFileAccess(completion: completion)
            return
        }

        operationTitle = "正在分析内核"
        operationDetail = "读取已缓存的内核偏移"
        progress = 0.58

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var loaded = false
            if let path = fontKernelCachePath(), FileManager.default.fileExists(atPath: path) {
                loaded = dlkcache()
            }
            if !loaded {
                loaded = fetchkcache() && dlkcache()
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.manager.hasOffsets = loaded
                guard loaded else {
                    self.activationFailed("无法自动读取或解析当前设备的内核缓存。", completion: completion)
                    return
                }
                self.prepareFileAccess(completion: completion)
            }
        }
    }

    private func prepareFileAccess(completion: @escaping (Bool) -> Void) {
        operationTitle = "正在准备文件权限"
        operationDetail = "初始化字体写入权限"
        progress = 0.76

        if manager.vfsready {
            markActivated(completion: completion)
            return
        }

        manager.vfsinit { [weak self] success in
            guard let self else { return }
            if success {
                self.markActivated(completion: completion)
            } else {
                self.endOperation()
                self.activationFailed("文件权限初始化失败，请重新启动设备后再试。", completion: completion)
            }
        }
    }

    private func markActivated(completion: @escaping (Bool) -> Void) {
        endOperation()
        activationState = .ready
        progress = 1
        completion(true)
    }

    private func performApply(_ package: FontPackage, from store: FontPackageStore) {
        beginOperation(title: "正在应用 \(package.name)", detail: "准备写入 \(package.files.count) 个字体文件", progress: 0)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            if !self.defersLegacySandboxEscape { self.waitForSandboxEscape() }

            var failures: [String] = []
            var appliedPaths = 0
            var adaptedTargets = 0

            let files: [FontPackageFile]
            do {
                files = try store.preparedFiles(in: package)
            } catch {

                globallogger.log("lock screen preflight deferred: \(error.localizedDescription)")
                files = package.files
            }
            func fallbackFontRank(_ file: FontPackageFile) -> Int {
                let name = file.fileName.lowercased()
                if name == "sfui.ttf" { return 0 }
                if file.part == .latin { return 1 }
                if file.part == .chinese { return 2 }
                if file.part == .battery { return 3 }
                if file.part == .other { return 4 }
                return 10
            }
            let fallbackFontURLs = package.files
                .filter { $0.part != .clock }
                .sorted { fallbackFontRank($0) < fallbackFontRank($1) }
                .map { store.sourceURL(for: $0, in: package) }

            for (index, file) in files.enumerated() {
                let fileStart = CFAbsoluteTimeGetCurrent()
                let sourceURL = store.sourceURL(for: file, in: package)
                let targets = file.targetPaths
                let sourceSize = (try? FileManager.default.attributesOfItem(atPath: sourceURL.path)[.size] as? NSNumber)?.int64Value ?? file.byteCount

                if targets.isEmpty {
                    failures.append("\(file.fileName)（未找到匹配的系统字体路径，请改成系统字体文件名，如 SFUI.ttf、SFUIItalic.ttf、ADTNumeric.ttc）")
                } else {
                    var fileOK = false
                    var fileFailures: [String] = []
                    let sourceData = file.part != .clock && targets.contains(where: { FontPatcher.isEligibleTarget($0) })
                        ? try? Data(contentsOf: sourceURL, options: .mappedIfSafe) : nil
                    for target in targets {
                        FontBackupStore.backupIfNeeded(targetPath: target)
                        var writeSource = sourceURL.path
                        var writeSize = sourceSize
                        var temporaryURL: URL?
                        defer { if let temporaryURL { try? FileManager.default.removeItem(at: temporaryURL) } }

                        var adaptationNote: String?
                        var adaptationFailure: String?
                        let targetBasename = (target as NSString).lastPathComponent
                        let isBatteryBar = targetBasename
                            .caseInsensitiveCompare(PingFangConverter.statusBarFilename) == .orderedSame
                        let isPingFangUI = targetBasename
                            .caseInsensitiveCompare(PingFangConverter.filename) == .orderedSame
                        if file.part == .clock {
                            let liveTemplate = FontBackupStore.liveData(for: target)
                            let backupTemplate = FontBackupStore.backupData(for: target)
                            let reference = FontBackupStore.originalData(for: target) ?? liveTemplate
                            let systemMajor = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
                            let template = FontPatcher.clockTemplate(
                                live: liveTemplate, backup: backupTemplate, systemMajor: systemMajor
                            ) ?? reference

                            var clockReady = false
                            var clockDiagnostic: String?
                            if let reference {
                                if let diagnostic = FontPatcher.validateLockScreenFile(at: sourceURL, matching: reference) {
                                    clockDiagnostic = diagnostic
                                } else {
                                    clockReady = true
                                }
                            } else {
                                clockDiagnostic = "无法读取本机锁屏字体模板"
                            }

                            func tryAdaptClock(from candidate: URL, note: String) -> Bool {
                                guard let template,
                                      let candidateData = try? Data(contentsOf: candidate, options: .mappedIfSafe),
                                      case .adapted(let data, _) = FontPatcher.prepare(
                                          target: template, source: candidateData, glyphs: .clock
                                      ) else { return false }
                                let staged = self.writeAdaptedFontTemp(data, ext: "ttc")
                                guard let url = staged.url else { return false }
                                if let reason = FontPatcher.validateLockScreenFile(at: url, matching: template) {
                                    try? FileManager.default.removeItem(at: url)
                                    clockDiagnostic = "自动适配后仍不可用：\(reason)"
                                    return false
                                }
                                writeSource = url.path
                                writeSize = Int64(data.count)
                                temporaryURL = url
                                adaptationNote = note
                                return true
                            }

                            if !clockReady {
                                if let clockDiagnostic {
                                    globallogger.log("lock screen mismatch: \(clockDiagnostic); trying clock adaptation")
                                }
                                if FontPatcher.isReadableFontFile(at: sourceURL) {
                                    clockReady = tryAdaptClock(from: sourceURL, note: "已自动适配锁屏字体")
                                }
                                if !clockReady {
                                    for candidate in fallbackFontURLs {
                                        if tryAdaptClock(from: candidate, note: "已从主字体生成锁屏字体") {
                                            clockReady = true
                                            break
                                        }
                                    }
                                }
                                if !clockReady {
                                    adaptationFailure = clockDiagnostic.map { "锁屏字体不可用：\($0)" }
                                        ?? "锁屏字体不可用"
                                }
                            }
                        } else if isPingFangUI {
                            if let staged = self.repairPingFangUITemp(sourceURL) {

                                if (try? FileManager.default.replaceItemAt(sourceURL, withItemAt: staged.url)) != nil {
                                    writeSource = sourceURL.path
                                    writeSize = staged.size
                                } else {
                                    writeSource = staged.url.path
                                    writeSize = staged.size
                                    temporaryURL = staged.url
                                }
                                adaptationNote = "已修复中文标点间距"
                            }
                        } else if FontPatcher.isEligibleTarget(target), let sourceData {
                            if let template = FontBackupStore.originalData(for: target) {
                                let glyphs: TrueTypeSubset.GlyphSet = isBatteryBar
                                    ? .battery
                                    : (FontPatcher.isLatinUITarget(target) ? .nonCJK : .all)
                                switch FontPatcher.prepare(target: template, source: sourceData, glyphs: glyphs) {
                                case .unchanged:
                                    break
                                case .failed(let message):
                                    adaptationFailure = message
                                case .adapted(let data, let note):
                                    let ext = sourceURL.pathExtension.isEmpty ? "ttf" : sourceURL.pathExtension
                                    let staged = self.writeAdaptedFontTemp(data, ext: ext)
                                    if let url = staged.url {
                                        writeSource = url.path
                                        writeSize = Int64(data.count)
                                        temporaryURL = url
                                        adaptationNote = note
                                    } else {
                                        adaptationFailure = "临时字体保存失败。\(staged.error ?? "未知错误")"
                                    }
                                }
                            } else {
                                adaptationFailure = "无法读取本机原版 \((target as NSString).lastPathComponent) 作为适配模板，未写入系统字体。"
                            }
                        }

                        if let adaptationFailure {
                            let targetName = (target as NSString).lastPathComponent
                            fileFailures.append("\(file.fileName) → \(targetName)：\(adaptationFailure)")
                            globallogger.log("adapt failed \(file.fileName) -> \(target): \(adaptationFailure)")
                            continue
                        }

                        let fileScale = package.effectiveScale(for: file)
                        if !FontScaler.isDefault(fileScale),
                           let raw = try? Data(contentsOf: URL(fileURLWithPath: writeSource), options: .mappedIfSafe),
                           let scaled = FontScaler.scale(raw, by: fileScale) {
                            let ext = (writeSource as NSString).pathExtension.isEmpty ? "ttf" : (writeSource as NSString).pathExtension
                            let staged = self.writeAdaptedFontTemp(scaled, ext: ext)
                            if let url = staged.url {
                                if let oldTemp = temporaryURL { try? FileManager.default.removeItem(at: oldTemp) }
                                writeSource = url.path
                                writeSize = Int64(scaled.count)
                                temporaryURL = url
                                globallogger.log("scaled \(file.fileName) to \(Int((fileScale * 100).rounded()))%")
                            }
                        }

                        if self.overwriteFontFile(target: target, source: writeSource, sourceSize: writeSize) {
                            fileOK = true
                            appliedPaths += 1
                            if let adaptationNote {
                                adaptedTargets += 1
                                globallogger.log("adapted \(file.fileName) -> \(target): \(adaptationNote)")
                            }
                            globallogger.log(String(format: "applied %@ -> %@ (%.2fs)", file.fileName, target, CFAbsoluteTimeGetCurrent() - fileStart))
                        } else {
                            let targetSize = self.manager.vfssize(path: target)
                            if FontExploitBackend.current == .aneF2, targetSize > 0, writeSize > targetSize {
                                fileFailures.append("\(file.fileName)（\(adaptationNote == nil ? "" : "适配后")字体比系统原字体大，iOS 27 仅支持不超过原字体大小的 VFS 覆写）")
                            } else if adaptationNote != nil {
                                fileFailures.append("\(file.fileName)（适配后的字体写入失败）")
                            }
                            globallogger.log("failed \(file.fileName) -> \(target)")
                        }
                    }

                    if !fileOK {
                        if !fileFailures.isEmpty {
                            failures.append(fileFailures.joined(separator: "\n"))
                        } else {
                            failures.append(file.fileName)
                        }
                    }
                }

                let completed = index + 1
                DispatchQueue.main.async {
                    self.operationDetail = "已处理 \(completed) / \(files.count) 个字体文件"
                    self.progress = Double(completed) / Double(files.count)
                }
            }

            self.selfHealLiveSFUIIfNeeded(files: files, appliedPaths: &appliedPaths, adaptedTargets: &adaptedTargets)
            self.applyDialerFromSFUI(files: files, package: package, store: store, appliedPaths: &appliedPaths, adaptedTargets: &adaptedTargets)
            self.finishSystemFontMutation(didModify: appliedPaths > 0)

            DispatchQueue.main.async {
                self.endOperation()
                if failures.isEmpty {
                    globallogger.log("applied font package: \(package.name) paths=\(appliedPaths)")
                    self.lastAppliedName = package.name
                    self.lastAppliedAt = Date()
                    UserDefaults.standard.set(package.name, forKey: "font.lastAppliedName")
                    UserDefaults.standard.set(self.lastAppliedAt, forKey: "font.lastAppliedAt")
                    self.notice = FontAppNotice(
                        title: "字体已应用",
                        message: adaptedTargets > 0 ? "注销生效。已自动适配 \(adaptedTargets) 个目标字体。" : "注销生效。",
                        offersRespring: true
                    )
                    store.rememberApplied(package)
                } else {
                    self.notice = FontAppNotice(
                        title: "部分字体未能应用",
                        message: failures.joined(separator: "\n"),
                        offersRespring: appliedPaths > 0
                    )
                }
            }
        }
    }

    private func selfHealLiveSFUIIfNeeded(files: [FontPackageFile], appliedPaths: inout Int, adaptedTargets: inout Int) {
        guard files.contains(where: { $0.part == .chinese }),
              !files.contains(where: { $0.fileName.caseInsensitiveCompare("SFUI.ttf") == .orderedSame }) else { return }
        let sfuiTarget = FontTargetResolver.targetPath(for: "SFUI.ttf")
        guard let liveSFUI = FontBackupStore.liveData(for: sfuiTarget),
              TrueTypeSubset.hasCJKOrFullWidth(liveSFUI) else { return }
        FontBackupStore.backupIfNeeded(targetPath: sfuiTarget)
        let template = FontBackupStore.originalData(for: sfuiTarget) ?? liveSFUI
        guard case .adapted(let cleaned, let note) = FontPatcher.prepare(
            target: template, source: liveSFUI, glyphs: .nonCJK
        ) else { return }
        let staged = writeAdaptedFontTemp(cleaned, ext: "ttf")
        guard let url = staged.url else { return }
        defer { try? FileManager.default.removeItem(at: url) }
        if overwriteFontFile(target: sfuiTarget, source: url.path, sourceSize: Int64(cleaned.count)) {
            appliedPaths += 1
            adaptedTargets += 1
            globallogger.log("self-healed CJK pollution in \(sfuiTarget): \(note)")
        }
    }

    private func applyDialerFromSFUI(
        files: [FontPackageFile],
        package: FontPackage,
        store: FontPackageStore,
        appliedPaths: inout Int,
        adaptedTargets: inout Int
    ) {
        guard let sfuiFile = files.first(where: { $0.fileName.caseInsensitiveCompare("SFUI.ttf") == .orderedSame }),
              !files.contains(where: { $0.selectionKey == "phonepadtwo.ttf" }) else { return }
        let dialerTargets = FontTargetResolver.targetPaths(for: "PhonePadTwo.ttf")
        guard !dialerTargets.isEmpty,
              let sfuiData = try? Data(contentsOf: store.sourceURL(for: sfuiFile, in: package), options: .mappedIfSafe) else { return }
        let dialerScale = package.effectiveScale(for: sfuiFile)
        for dialerTarget in dialerTargets {
            FontBackupStore.backupIfNeeded(targetPath: dialerTarget)
            guard let template = FontBackupStore.originalData(for: dialerTarget),
                  case .adapted(let adaptedData, _) = FontPatcher.prepare(
                      target: template, source: sfuiData, glyphs: .nonCJK
                  ) else { continue }
            let finalData = (!FontScaler.isDefault(dialerScale) ? FontScaler.scale(adaptedData, by: dialerScale) : nil) ?? adaptedData
            let staged = writeAdaptedFontTemp(finalData, ext: "ttf")
            guard let url = staged.url else { continue }
            defer { try? FileManager.default.removeItem(at: url) }
            if overwriteFontFile(target: dialerTarget, source: url.path, sourceSize: Int64(finalData.count)) {
                appliedPaths += 1
                adaptedTargets += 1
                globallogger.log("applied dialer keypad \(dialerTarget) from SFUI.ttf")
            }
        }
    }

    private func finishSystemFontMutation(didModify: Bool) {
        if didModify {
            cleanKeyboardCache()
            if FontExploitBackend.current == .aneF2 {
                f2_flush_font_caches()
            }
        }
        FontApp.cleanupStaleTempDirectories(includeImportStaging: false)
    }

    private func cleanKeyboardCache() {
        let cacheDir = "/var/mobile/Library/Caches/com.apple.keyboards"
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: cacheDir), !entries.isEmpty else { return }
        let removed = entries.reduce(0) { count, name in
            let full = (cacheDir as NSString).appendingPathComponent(name)
            return count + ((try? fm.removeItem(atPath: full)) != nil ? 1 : 0)
        }
        if removed > 0 {
            globallogger.log("cleared \(removed) keyboard cache entries")
        }
    }

    private func stagingDirectories() -> [URL] {
        let fm = FileManager.default
        var directories: [URL] = []
        if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            let dir = docs.appendingPathComponent(".font-tmp", isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            directories.append(dir)
        }
        if let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let dir = caches.appendingPathComponent("FontAdaptedTmp", isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            directories.append(dir)
        }
        directories.append(fm.temporaryDirectory)
        return directories
    }

    private func repairPingFangUITemp(_ sourceURL: URL) -> (url: URL, size: Int64)? {
        let fm = FileManager.default
        for dir in stagingDirectories() {
            let url = dir.appendingPathComponent("pingfang-repaired-\(UUID().uuidString).ttc")
            do {
                if let size = try PingFangConverter.repairUI(sourceURL, to: url) {
                    return (url, size)
                }
                return nil
            } catch {
                try? fm.removeItem(at: url)
            }
        }
        return nil
    }

    private func writeAdaptedFontTemp(_ data: Data, ext: String) -> (url: URL?, error: String?) {
        let fm = FileManager.default
        var lastError = "无可用临时目录"
        for dir in stagingDirectories() {
            let url = dir.appendingPathComponent("font-adapted-\(UUID().uuidString).\(ext)")
            for options in [Data.WritingOptions.atomic, []] {
                do {
                    try data.write(to: url, options: options)
                    return (url, nil)
                } catch {
                    let failure = error as NSError
                    let cause = failure.userInfo[NSUnderlyingErrorKey] as? NSError ?? failure
                    lastError = "\(failure.localizedDescription)（\(cause.domain) \(cause.code)）"
                }
            }
            try? fm.removeItem(at: url)
        }
        return (nil, lastError)
    }

    private func overwriteFontFile(target: String, source: String, sourceSize: Int64) -> Bool {
        let targetSize = manager.vfssize(path: target)
        let fitsInVFS = targetSize <= 0 || sourceSize <= targetSize

        if manager.vfsready, fitsInVFS, manager.vfsoverwritefromlocalpath(target: target, source: source) {
            return true
        }

        if FontExploitBackend.current != .aneF2 {
            if defersLegacySandboxEscape, !manager.sbxready {
                waitForSandboxEscape()
            }
            if manager.sbxready {
                let result = manager.overwriteFile(target: target, source: source, fallback_vfs: false)
                if result.ok { return true }
                globallogger.log("sbx overwrite failed: \(result.message)")
            }
        }

        if manager.vfsready, !fitsInVFS {
            globallogger.log("vfs skipped (source \(sourceSize) > target \(targetSize)), sbx unavailable")
        } else if manager.vfsready {
            return manager.vfsoverwritefromlocalpath(target: target, source: source)
        }

        return false
    }

    private func waitForSandboxEscape() {

        if FontExploitBackend.current == .aneF2 { return }

        if manager.sbxready { return }

        if !manager.sbxattempted, manager.dsready, manager.hasOffsets {
            let lock = DispatchSemaphore(value: 0)
            DispatchQueue.main.sync {
                manager.sbxescape { _ in lock.signal() }
            }
            _ = lock.wait(timeout: .now() + 45)
            return
        }

        for _ in 0..<150 {
            if manager.sbxready || (!manager.sbxrunning && manager.sbxattempted) { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    private func beginOperation(title: String, detail: String, progress: Double) {
        isBusy = true
        operationTitle = title
        operationDetail = detail
        self.progress = progress
    }

    private func endOperation() {
        isBusy = false
        if activationState == .ready {
            operationTitle = "环境已激活"
            operationDetail = "可以应用字体"
            progress = 1
        }
    }

    private func activationFailed(_ message: String, completion: @escaping (Bool) -> Void) {
        endOperation()
        activationState = .failed
        notice = FontAppNotice(title: "激活失败", message: message, offersRespring: false)
        completion(false)
    }
}
