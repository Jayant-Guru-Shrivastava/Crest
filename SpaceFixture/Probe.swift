import AppKit
import WebKit

struct AppPreferences: Sendable {
    var automaticallyEntersPictureInPicture = false
    var floatsVideoOnAppSwitch = true
    var floatsVideoOnDesktopSwitch = false
}
@MainActor final class BrowserAppPreferenceStore {
    static let shared = BrowserAppPreferenceStore()
    var preferences = AppPreferences()
}
@MainActor enum BrowserPictureInPicturePresenter { static func refreshVideoSurface() {} }
@MainActor final class BrowserSpaceAccessController {}
@MainActor protocol BrowserPagePictureInPictureController: AnyObject {}
@MainActor final class BrowserPagePool {
    var presentationWindow: NSWindow?
    let activeTabID: UUID? = UUID()
    var controller: BrowserPictureInPicturePageController?
    weak var view: WKWebView?
    func requestAutomaticPictureInPicture(for trigger: BrowserAutomaticPictureInPictureCoordinator.Trigger, access: BrowserSpaceAccessController) {
        print("Native departure, source on active desktop:", presentationWindow?.isOnActiveSpace as Any)
        controller?.requestAutomaticEntry(for: trigger)
    }
    func returnPictureInPictureToVisibleSources() {
        controller?.returnToTab {}
        if controller?.isPictureInPictureActive == true { view?.closeAllMediaPresentations(completionHandler: {}) }
    }
}
@main enum Probe {
    struct Failure: Error { var message: String }
    @MainActor static func main() {
        let app=NSApplication.shared
        app.setActivationPolicy(.regular)
        let win=NSWindow(contentRect:NSRect(x:160,y:140,width:680,height:440),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
        win.title=Bundle.main.bundleIdentifier ?? "Crest PiP fixture"
        if CommandLine.arguments.contains("--companion") {
            win.collectionBehavior=[.fullScreenPrimary];win.makeKeyAndOrderFront(nil);app.activate(ignoringOtherApps:true)
            if CommandLine.arguments.contains("--fullscreen") {
                DispatchQueue.main.asyncAfter(deadline:.now()+1.5){win.toggleFullScreen(nil)}
            }
            withExtendedLifetime(win){app.run()};return
        }
        let config=WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = []
        guard BrowserDesktopPictureInPictureAccess.enable(in:config.preferences) else {exit(30)}
        BrowserPictureInPictureContentBridge.shared.install(in:config.userContentController)
        let view=WKWebView(frame:win.contentLayoutRect,configuration:config)
        let pool=BrowserPagePool()
        pool.presentationWindow=win;pool.view=view;pool.controller=BrowserPictureInPicturePageController(webView:view)
        let activity=BrowserMacPictureInPictureActivity(spaceAccess:BrowserSpaceAccessController()) { candidate in candidate === win ? pool : nil }
        win.contentView=view;win.makeKeyAndOrderFront(nil);app.activate(ignoringOtherApps:true)
        let folder=URL(fileURLWithPath:CommandLine.arguments[1])
        view.loadFileURL(folder.appendingPathComponent("clip.html"),allowingReadAccessTo:folder)
        Task { @MainActor in
            @MainActor func until(_ description:String, _ test:@MainActor () async -> Bool) async throws {
                for _ in 0..<180 { if await test(){print(description);return}; try await Task.sleep(for:.milliseconds(100)) }
                throw Failure(message: description)
            }
            @MainActor func inPiP() async -> Bool {
                (try? await view.evaluateJavaScript("!!document.pictureInPictureElement")) as? Bool == true
            }
            @MainActor func openCompanion(full:Bool) async throws -> NSRunningApplication {
                let config=NSWorkspace.OpenConfiguration()
                config.arguments=full ? ["--companion","--fullscreen"]:["--companion"]
                return try await NSWorkspace.shared.openApplication(at:folder.appendingPathComponent("Other.app"),configuration:config)
            }
            do {
                try await until("Source is in front, muted trailer eligible") { app.isActive && win.isKeyWindow && pool.controller?.canAutomaticallyEnterPictureInPicture == true }
                let other=try await openCompanion(full:false)
                try await until("App switch on the same desktop floated the still-selected video") { guard !app.isActive && win.isOnActiveSpace else { return false }; return await inPiP() }
                _=other.terminate()
                win.makeKeyAndOrderFront(nil);app.activate(ignoringOtherApps:true)
                try await until("Source regained focus and video returned inline") { guard app.isActive else { return false }; return !(await inPiP()) }
                BrowserAppPreferenceStore.shared.preferences.floatsVideoOnAppSwitch=false
                BrowserAppPreferenceStore.shared.preferences.floatsVideoOnDesktopSwitch=true
                try await until("The same video is playing again") { pool.controller?.canAutomaticallyEnterPictureInPicture == true }
                let full=try await openCompanion(full:true)
                try await until("A real full-screen macOS Space put the source off-desktop and floated the same tab") { guard !win.isOnActiveSpace else {return false};return await inPiP() }
                _=full.terminate()
                withExtendedLifetime(activity) {}; exit(0)
            } catch {print("Could not verify:",error,"source active:",app.isActive,"source key:",win.isKeyWindow,"on desktop:",win.isOnActiveSpace,"PiP:",await inPiP());exit(1)}
        }
        withExtendedLifetime(activity){app.run()}
    }
}
