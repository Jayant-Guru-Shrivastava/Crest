import AppKit
import Foundation

@main enum SmokeLauncher {
    struct Failure: Error { let detail: String }
    @MainActor static func main() async {
        do {
            let outer=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true).resolvingSymlinksInPath()
            let inner=outer.appendingPathComponent("Contents/Resources/Crest PiP Browser.app").resolvingSymlinksInPath()
            let expected="local.crest.pip-experiment.browser"
            guard Bundle(url:inner)?.bundleIdentifier==expected,
                Bundle(url:outer)?.bundleIdentifier=="local.crest.pip-experiment.launcher",
                FileManager.default.fileExists(atPath:outer.appendingPathComponent("Contents/Resources/Picture in Picture test.html").path)
            else {throw Failure(detail:"unexpected bundle identities or missing offline video")}
            let opens=Process()
            opens.executableURL=outer.appendingPathComponent("Contents/MacOS/LaunchCrestPiP")
            try opens.run()
            for _ in 0..<150 where opens.isRunning {try await Task.sleep(for:.milliseconds(100))}
            guard !opens.isRunning && opens.terminationStatus==0 else {if opens.isRunning{opens.terminate()};throw Failure(detail:"first-launch wrapper failed")}
            var launched:NSRunningApplication?
            for _ in 0..<100 {
                launched=NSRunningApplication.runningApplications(withBundleIdentifier:expected).first {
                    $0.bundleURL?.resolvingSymlinksInPath().path==inner.path && !$0.isTerminated
                }
                if launched != nil{break}
                try await Task.sleep(for:.milliseconds(100))
            }
            guard let app=launched else {throw Failure(detail:"the exact nested Chromium app was not running")}
            defer { _=app.terminate() }
            let ps=Process(),pipe=Pipe()
            ps.executableURL=URL(fileURLWithPath:"/bin/ps")
            ps.arguments=["-p",String(app.processIdentifier),"-o","command="];ps.standardOutput=pipe
            try ps.run();ps.waitUntilExit()
            let command=String(decoding:pipe.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self)
            guard command.contains("--crest-control-plane"),command.contains("--use-mock-keychain"),
                command.contains("/Library/Application Support/Crest PiP Experiment/Chromium")
            else {throw Failure(detail:"the launcher did not select its isolated Chromium profile")}
            print("The ordinary first launch opened the exact nested Crest app with its separate Chromium profile and the bundled demo request.")
        } catch {print("Launcher smoke failed: \(error)");exit(1)}
    }
}
