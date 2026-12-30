import SwiftUI

@main
struct FontApp: App {
    @StateObject private var manager = FontAppManager.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        UserDefaults.standard.removeObject(forKey: "keepAlive")
        if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            try? FileManager.default.removeItem(at: docs.appendingPathComponent("silent.wav"))
        }
        Self.cleanupStaleTempDirectories()
        globallogger.capture()
    }

    static func cleanupStaleTempDirectories(includeImportStaging: Bool = true) {
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default

            let tmpDir = fm.temporaryDirectory
            if let tmpEntries = try? fm.contentsOfDirectory(at: tmpDir, includingPropertiesForKeys: nil) {
                for entry in tmpEntries {
                    if !includeImportStaging && entry.lastPathComponent == "FontImportStaging" {
                        continue
                    }
                    try? fm.removeItem(at: entry)
                }
            }

            if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
                for name in [".font-tmp", "Inbox"] {
                    let dir = docs.appendingPathComponent(name, isDirectory: true)
                    if fm.fileExists(atPath: dir.path) { try? fm.removeItem(at: dir) }
                }
                let fontsDir = docs.appendingPathComponent("Fonts", isDirectory: true)
                if let fontEntries = try? fm.contentsOfDirectory(at: fontsDir, includingPropertiesForKeys: nil) {
                    for entry in fontEntries where entry.lastPathComponent.hasPrefix(".import-") {
                        try? fm.removeItem(at: entry)
                    }
                }
            }

            if let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first {
                let dir = caches.appendingPathComponent("FontAdaptedTmp", isDirectory: true)
                if fm.fileExists(atPath: dir.path) { try? fm.removeItem(at: dir) }
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(manager)
                .overlay {
                    if manager.showrespring {
                        respringview()
                            .brightness(-1.0)
                            .ignoresSafeArea()
                    }
                }

                .onChange(of: scenePhase) { newPhase in
                    manager.handleScenePhase(newPhase)
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
                    manager.terminateForF2Lifecycle()
                }
        }
    }
}

extension String: @retroactive Error {}
