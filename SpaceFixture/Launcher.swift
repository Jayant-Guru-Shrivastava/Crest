import AppKit
import Foundation

@main
enum LaunchPiPExperiment {
    @MainActor static func main() {
        let fileManager = FileManager.default
        guard let resources = Bundle.main.resourceURL,
            let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return }
        let browser = resources.appendingPathComponent("Crest PiP Browser.app", isDirectory: true)
        let profile = support.appendingPathComponent("Crest PiP Experiment/Chromium", isDirectory: true)
        do {
            try fileManager.createDirectory(at: profile, withIntermediateDirectories: true)
            let background = CommandLine.arguments.contains("--background")
            let config = NSWorkspace.OpenConfiguration()
            config.activates = !background
            config.arguments = ["--crest-control-plane", "--user-data-dir=" + profile.path,
                                "--use-mock-keychain", "--no-first-run"]
            config.environment = [
                "CREST_ISOLATED_SESSION": "1",
                "CREST_ISOLATED_PERSISTENCE_ID": "jayant-pip-preview",
                "CREST_USE_IN_MEMORY_CREDENTIALS": "1",
            ]
            if background {
                var environment = config.environment
                environment["CREST_BACKGROUND_LAUNCH"] = "1"
                config.environment = environment
            }
            config.addsToRecentItems = false
            let demo = resources.appendingPathComponent("Picture in Picture test.html")
            let opensDemo = !background && !UserDefaults.standard.bool(forKey: "openedPiPTest") && fileManager.fileExists(atPath: demo.path)
            let finished: @Sendable (NSRunningApplication?, Error?) -> Void = { _, error in
                Task { @MainActor in
                    if let error { fail(error) }
                    if opensDemo { UserDefaults.standard.set(true, forKey: "openedPiPTest") }
                    exit(0)
                }
            }
            if opensDemo {
                NSWorkspace.shared.open([demo], withApplicationAt: browser, configuration: config, completionHandler: finished)
            } else {
                NSWorkspace.shared.openApplication(at: browser, configuration: config, completionHandler: finished)
            }
            RunLoop.main.run()
        } catch { fail(error) }
    }

    @MainActor private static func fail(_ error: Error) {
        let alert = NSAlert(error: error)
        alert.messageText = "Crest PiP Experiment couldn’t open"
        alert.runModal()
        exit(1)
    }
}
