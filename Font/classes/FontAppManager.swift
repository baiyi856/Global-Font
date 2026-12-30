import Combine
import Foundation
import Darwin
import notify
import UIKit
import WebKit
import SwiftUI

private func clearImmutableForOverwriteIfNeeded(path: String) -> String? {
    let majorVersion = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    guard majorVersion == 16 else { return nil }

    let fm = FileManager.default
    guard let attributes = try? fm.attributesOfItem(atPath: path) else { return nil }

    var updates: [FileAttributeKey: Any] = [:]
    if (attributes[.immutable] as? NSNumber)?.boolValue == true {
        updates[.immutable] = false
    }
    if (attributes[.appendOnly] as? NSNumber)?.boolValue == true {
        updates[.appendOnly] = false
    }
    guard !updates.isEmpty else { return nil }

    do {
        try fm.setAttributes(updates, ofItemAtPath: path)
        return nil
    } catch {
        return "clear immutable failed: \(error.localizedDescription)"
    }
}

final class FontAppManager: ObservableObject {
    @Published var log: String = ""
    @Published var hasOffsets: Bool = false
    @Published var dsrunning: Bool = false
    @Published var dsready: Bool = false
    @Published var dsattempted: Bool = false
    @Published var dsfailed: Bool = false
    @Published var dsprogress: Double = 0.0
    @Published var kernbase: UInt64 = 0
    @Published var kernslide: UInt64 = 0

    @Published var vfsready: Bool = false
    @Published var vfsinitlog: String = ""
    @Published var vfsattempted: Bool = false
    @Published var vfsfailed: Bool = false
    @Published var vfsrunning: Bool = false
    @Published var vfsprogress: Double = 0.0
    @Published var sbxready: Bool = false
    @Published var sbxattempted: Bool = false
    @Published var sbxfailed: Bool = false
    @Published var sbxrunning: Bool = false
    @Published var showrespring: Bool = false

    static let shared = FontAppManager()
    static let fontpath = "/System/Library/Fonts/Core/SFUI.ttf"
    static let italicfontpath = "/System/Library/Fonts/Core/SFUIItalic.ttf"
    static let monofontpath = "/System/Library/Fonts/Core/SFUIMono.ttf"

    var usesANEF2Backend: Bool { FontExploitBackend.current == .aneF2 }

    private let f2CleanupQueue = DispatchQueue(label: "com.baiy.Fonts.f2cleanup")
    private var f2TeardownInFlight = false
    private var f2RespringInProgress = false
    private var f2PendingTeardownReason: String?
    private var f2PendingTeardownCompletion: (() -> Void)?
    private var f2PendingTeardownWaitSeconds: Double = 3.0

    private var f2SuspendedForBackground = false
    private var f2BackgroundSuspendInFlight = false
    private var f2SceneWantsActive = true
    private var vfsOpSeq = 0
    private var sbxOpSeq = 0

    init() {}

    func run(completion: ((Bool) -> Void)? = nil) {
        guard !dsrunning else { return }

        if usesANEF2Backend && !lara_profile_ready() {
            dsattempted = true
            dsfailed = true
            logmsg("(f2) no signed offsets profile for this device/build; connect to the internet and retry")
            completion?(false)
            return
        }

        dsrunning = true
        dsready = false
        dsfailed = false
        dsattempted = true
        dsprogress = 0.0
        log = ""

        let logCallback: @convention(c) (UnsafePointer<CChar>?) -> Void = { messageCStr in
            guard let messageCStr else { return }
            let message = String(cString: messageCStr)
            DispatchQueue.main.async {
                FontAppManager.shared.logmsg("(ds) \(message)")
            }
        }
        let progressCallback: @convention(c) (Double) -> Void = { progress in
            DispatchQueue.main.async {
                FontAppManager.shared.dsprogress = progress
            }
        }
        if usesANEF2Backend {
            f2_ds_set_log_callback(logCallback)
            f2_ds_set_progress_callback(progressCallback)
        } else {
            ds_set_log_callback(logCallback)
            ds_set_progress_callback(progressCallback)
        }

        let useF2 = usesANEF2Backend
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = useF2 ? f2_ds_run() : ds_run()

            DispatchQueue.main.async {
                guard let self else { return }
                self.dsrunning = false
                let success = result == 0 && (useF2 ? f2_ds_is_ready() : ds_is_ready())
                if success {
                    self.dsready = true
                    self.dsfailed = false
                    self.kernbase = useF2 ? f2_ds_get_kernel_base() : ds_get_kernel_base()
                    self.kernslide = useF2 ? f2_ds_get_kernel_slide() : ds_get_kernel_slide()
                    if useF2 {

                        self.hasOffsets = true

                        let mteSafe = f2_ds_hw_mte_enabled() != 0 && f2_ds_mte_carrier_only() != 0
                        let mteDegraded = f2_ds_hw_mte_enabled() != 0 && f2_ds_mte_degraded_mode() != 0
                        if mteSafe {
                            self.logmsg("MTE hardware detected: socket-carrier-only mode (ANE DMA disabled).")
                            globallogger.log("MTE hardware detected: socket-carrier-only mode (ANE DMA disabled).")
                        } else if mteDegraded {
                            self.logmsg("MTE hardware detected: socket carrier unavailable; ANE fallback active (may be unstable).")
                            globallogger.log("MTE hardware detected: socket carrier unavailable; ANE fallback active (may be unstable).")
                        }
                    }
                    self.logmsg("\n(ds) exploit success!")
                    self.logmsg(String(format: "(ds) kernel_base:  0x%llx", self.kernbase))
                    self.logmsg(String(format: "(ds) kernel_slide: 0x%llx\n", self.kernslide))
                    globallogger.log("(ds) exploit success!")
                    globallogger.log(String(format: "(ds) kernel_base:  0x%llx", self.kernbase))
                    globallogger.log(String(format: "(ds) kernel_slide: 0x%llx", self.kernslide))
                    globallogger.divider()
                } else {
                    self.dsfailed = true
                    self.logmsg("\nexploit failed.\n")
                    globallogger.log("exploit failed.")
                    globallogger.divider()
                }
                self.dsprogress = 1.0
                completion?(success)
                if useF2, let reason = self.f2PendingTeardownReason {
                    let pending = self.f2PendingTeardownCompletion
                    let pendingWait = self.f2PendingTeardownWaitSeconds
                    self.f2PendingTeardownReason = nil
                    self.f2PendingTeardownCompletion = nil
                    self.f2PendingTeardownWaitSeconds = 3.0
                    self.f2PerformTeardown(reason: reason, completion: pending, waitSeconds: pendingWait)
                }
            }
        }
    }

    func logmsg(_ message: String) {
        DispatchQueue.main.async {
            self.log += message + "\n"
            globallogger.log(message)
        }
    }

    func respring() {
        if usesANEF2Backend {

            guard !showrespring, !f2RespringInProgress else { return }
            if f2TeardownInFlight {
                logmsg("(f2) waiting for lifecycle teardown to finish...")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                    self?.respring()
                }
                return
            }
            f2RespringInProgress = true
            f2TeardownForLifecycle(reason: "respring", waitSeconds: 10.0) { [weak self] in
                guard let self else { return }
                self.f2RespringInProgress = false
                guard !self.f2TeardownInFlight else { return }
                self.logmsg("(f2) teardown complete; triggering respring overlay")
                self.showrespring = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                    guard let self, self.showrespring else { return }
                    self.showrespring = false
                }
            }
            return
        }
        showrespring = true
    }

    func vfsinit(completion: ((Bool) -> Void)? = nil) {
        guard dsready, hasOffsets, !vfsrunning else {
            completion?(false)
            return
        }
        let useF2 = usesANEF2Backend
        if useF2 {
            f2_vfs_setlogcallback(FontAppManager.vfslogcallback)
            f2_vfs_setprogresscallback { progress in
                DispatchQueue.main.async {
                    FontAppManager.shared.vfsprogress = progress
                }
            }
        } else {
            vfs_setlogcallback(FontAppManager.vfslogcallback)
            vfs_setprogresscallback { progress in
                DispatchQueue.main.async {
                    FontAppManager.shared.vfsprogress = progress
                }
            }
        }
        vfsattempted = true
        vfsfailed = false
        vfsrunning = true
        vfsprogress = 0.0
        vfsOpSeq += 1
        let vseq = vfsOpSeq
        DispatchQueue.main.asyncAfter(deadline: .now() + 25.0) { [weak self] in
            guard let self, self.vfsOpSeq == vseq, self.vfsrunning else { return }
            self.vfsOpSeq += 1
            self.vfsrunning = false
            self.vfsfailed = true
            self.vfsprogress = 1.0
            self.logmsg("\nvfs init timed out after 25s\n")
            completion?(false)
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = useF2 ? f2_vfs_init() : vfs_init()
            DispatchQueue.main.async {
                guard let self = self, self.vfsOpSeq == vseq else { return }
                self.vfsready = (r == 0 && (useF2 ? f2_vfs_isready() : vfs_isready()))
                if self.vfsready {
                    self.vfsfailed = false
                    self.logmsg("\nvfs ready!\n")
                } else {
                    self.vfsfailed = true
                    self.logmsg("\nvfs init failed.\n")
                }
                self.vfsrunning = false
                self.vfsprogress = 1.0
                completion?(self.vfsready)
            }
        }
    }

    func sbxescape(completion: ((Bool) -> Void)? = nil) {
        if usesANEF2Backend {

            sbxattempted = true
            sbxready = false
            sbxfailed = true
            logmsg("(f2) sandbox escape disabled on iOS 27 (font path uses VFS only)")
            completion?(false)
            return
        }
        guard dsready, hasOffsets, !sbxrunning else {
            completion?(false)
            return
        }
        sbxattempted = true
        sbxfailed = false
        sbxrunning = true
        sbxOpSeq += 1
        let sseq = sbxOpSeq
        DispatchQueue.main.asyncAfter(deadline: .now() + 25.0) { [weak self] in
            guard let self, self.sbxOpSeq == sseq, self.sbxrunning else { return }
            self.sbxOpSeq += 1
            self.sbxrunning = false
            self.sbxfailed = true
            self.logmsg("\nsandbox escape timed out after 25s\n")
            completion?(false)
        }

        sbx_setlogcallback(FontAppManager.sbxlogcallback)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = sbx_escape(ds_get_our_proc())
            DispatchQueue.main.async {
                guard let self, self.sbxOpSeq == sseq else { return }
                self.sbxready = (r == 0)
                if self.sbxready {
                    self.sbxfailed = false
                    self.logmsg("\nsandbox escape ready!\n")
                } else {
                    self.sbxfailed = true
                    self.logmsg("\nsandbox escape failed.\n")
                }
                self.sbxrunning = false
                completion?(self.sbxready)
            }
        }
    }

    private static let sbxlogcallback: @convention(c) (UnsafePointer<CChar>?) -> Void = { msg in
        guard let msg = msg else { return }
        let s = String(cString: msg)
        DispatchQueue.main.async {
            FontAppManager.shared.logmsg("(sbx) " + s)
        }
    }

    private static let vfslogcallback: @convention(c) (UnsafePointer<CChar>?) -> Void = { msg in
        guard let msg = msg else { return }
        let s = String(cString: msg)
        DispatchQueue.main.async {
            FontAppManager.shared.vfsinitlog += "(vfs) " + s + "\n"
            FontAppManager.shared.logmsg("(vfs) " + s)
        }
    }

    func vfssize(path: String) -> Int64 {
        var st = stat()
        if stat(path, &st) == 0, st.st_size > 0 {
            return Int64(st.st_size)
        }
        guard vfsready else { return -1 }
        return usesANEF2Backend ? f2_vfs_filesize(path) : vfs_filesize(path)
    }

    func vfsoverwritefromlocalpath(target: String, source: String) -> Bool {
        print("(vfs) target \(source) -> \(target)")

        guard vfsready else {
            print("(vfs) not ready")
            return false
        }

        guard FileManager.default.fileExists(atPath: source) else {
            print("(vfs) source file not found: \(source)")
            return false
        }

        let r = usesANEF2Backend ? f2_vfs_overwritefile(target, source) : vfs_overwritefile(target, source)

        print("(vfs) vfs_overwritefile returned: \(r)")

        if r == 0 {
            print("(vfs) file overwritten")
        } else {
            print("(vfs) failed to overwrite file")
        }

        return r == 0
    }

    private func sbxoverwrite(path: String, data: Data) -> (ok: Bool, message: String) {
        let immutableMessage = clearImmutableForOverwriteIfNeeded(path: path)
        let fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        if fd == -1 {
            let prefix = immutableMessage.map { "\($0), " } ?? ""
            return (false, "\(prefix)sbx open failed: errno=\(errno) \(String(cString: strerror(errno)))")
        }
        defer { close(fd) }

        var total = 0
        let wroteAll = data.withUnsafeBytes { ptr -> Bool in
            guard let base = ptr.baseAddress else { return ptr.count == 0 }
            while total < ptr.count {
                let n = write(fd, base.advanced(by: total), ptr.count - total)
                if n <= 0 { return false }
                total += n
            }
            return true
        }

        if !wroteAll {
            return (false, "sbx write failed: errno=\(errno) \(String(cString: strerror(errno)))")
        }

        if ftruncate(fd, off_t(total)) != 0 {
            return (false, "sbx truncate failed: errno=\(errno) \(String(cString: strerror(errno)))")
        }

        return (true, "ok (\(total) bytes)")
    }

    @discardableResult
    func overwriteFile(target: String, source: String, fallback_vfs: Bool = true) -> (ok: Bool, message: String) {
        guard FileManager.default.fileExists(atPath: source) else {
            return (false, "source file not found: \(source)")
        }

        let result: (ok: Bool, message: String)
        if sbxready {
            do {
                let data = try Data(contentsOf: URL(fileURLWithPath: source), options: .mappedIfSafe)
                result = sbxoverwrite(path: target, data: data)
            } catch {
                result = (false, "sbx read source failed: \(error.localizedDescription)")
            }
        } else {
            result = (false, "sbx not ready")
        }

        if result.ok {
            return result
        }

        guard fallback_vfs else {
            return result
        }

        guard vfsready else {
            return (false, result.message + " | vfs not ready")
        }

        let ok = vfsoverwritefromlocalpath(target: target, source: source)
        return ok ? (true, "ok (vfs overwrite)") : (false, result.message + " | vfs overwrite failed")
    }
}

extension FontAppManager {

    func handleScenePhase(_ phase: ScenePhase) {
        guard usesANEF2Backend else { return }
        switch phase {
        case .inactive:

            handleF2Background(reason: "inactive")
        case .background:
            var bgTask = UIBackgroundTaskIdentifier.invalid
            bgTask = UIApplication.shared.beginBackgroundTask(
                withName: "font-lifecycle-suspend",
                expirationHandler: {
                    if bgTask != .invalid {
                        UIApplication.shared.endBackgroundTask(bgTask)
                        bgTask = .invalid
                    }
                })
            handleF2Background(reason: "background") {
                if bgTask != .invalid {
                    UIApplication.shared.endBackgroundTask(bgTask)
                    bgTask = .invalid
                }
            }
        case .active:
            if showrespring { showrespring = false }
            resumeF2AfterBackground()
        @unknown default:
            break
        }
    }

    private func handleF2Background(reason: String, completion: (() -> Void)? = nil) {
        f2SceneWantsActive = false
        guard !f2TeardownInFlight else { completion?(); return }
        if f2SuspendedForBackground || f2BackgroundSuspendInFlight {
            completion?()
            return
        }
        f2BackgroundSuspendInFlight = true
        logmsg("(f2) scene \(reason): suspending carrier (exploit context preserved)")
        f2CleanupQueue.async {

            if f2_ds_mte_carrier_only() != 0 {
                print("[lifecycle] suspendForBackground: MTE carrier-only mode; keeping socket carrier active")
                fflush(stdout)
            } else {
                f2_ds_suspend_carrier()
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.f2BackgroundSuspendInFlight = false
                self.f2SuspendedForBackground = true
                self.logmsg("(f2) carrier suspended (\(reason))")
                completion?()
                if self.f2SceneWantsActive, self.dsready {
                    self.resumeF2AfterBackground()
                }
            }
        }
    }

    private func resumeF2AfterBackground() {
        f2SceneWantsActive = true
        guard usesANEF2Backend, dsready, !f2TeardownInFlight else { return }
        if f2BackgroundSuspendInFlight || !f2SuspendedForBackground { return }
        logmsg("(f2) scene active: resuming carrier (exploit preserved)")
        f2CleanupQueue.async {
            let r = f2_ds_resume_carrier()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.f2SuspendedForBackground = false
                self.logmsg("(f2) carrier resumed r=\(r)")
            }
        }
    }

    func terminateForF2Lifecycle() {
        guard usesANEF2Backend else { return }
        guard dsready || dsrunning || vfsready || sbxready else { return }
        if dsrunning { f2_ds_request_cancel() }
        f2_ds_fini()
        dsready = false
        vfsready = false
        sbxready = false
    }

    private func f2TeardownForLifecycle(reason: String, waitSeconds: Double = 3.0,
                                        completion: (() -> Void)? = nil) {
        guard !f2TeardownInFlight else { completion?(); return }
        if dsrunning {
            f2PendingTeardownReason = reason
            f2PendingTeardownCompletion = completion
            f2PendingTeardownWaitSeconds = waitSeconds
            f2_ds_request_cancel()
            logmsg("(f2) teardown deferred until exploit init exits (\(reason))")
            return
        }
        f2PerformTeardown(reason: reason, completion: completion, waitSeconds: waitSeconds)
    }

    fileprivate func f2PerformTeardown(reason: String, completion: (() -> Void)? = nil,
                                       waitSeconds: Double = 3.0) {
        guard !f2TeardownInFlight else { completion?(); return }
        f2TeardownInFlight = true
        f2SuspendedForBackground = false
        f2BackgroundSuspendInFlight = false
        f2SceneWantsActive = true
        dsready = false
        vfsready = false
        sbxready = false
        vfsattempted = false
        vfsfailed = false
        vfsrunning = false
        sbxattempted = false
        sbxfailed = false
        sbxrunning = false
        dsattempted = false
        dsfailed = false
        logmsg("(f2) lifecycle teardown (\(reason))")

        let sem = DispatchSemaphore(value: 0)
        f2CleanupQueue.async {
            f2_ds_fini()
            sem.signal()
        }
        if sem.wait(timeout: .now() + waitSeconds) == .timedOut {
            logmsg("(f2) lifecycle teardown timed out (\(reason)); waiting for cleanup to finish")

            f2CleanupQueue.async { [weak self] in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.f2TeardownInFlight = false
                    self.logmsg("(f2) lifecycle teardown finished late (\(reason))")
                    completion?()
                }
            }
            return
        }
        f2TeardownInFlight = false
        completion?()
    }
}
