import AppKit
@main enum Companion {
    @MainActor static func main() {
        let app=NSApplication.shared
        app.setActivationPolicy(.regular)
        let window=NSWindow(contentRect:NSRect(x:820,y:100,width:360,height:310),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
        window.collectionBehavior=[.fullScreenPrimary]
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps:true)
        if Bundle.main.bundleIdentifier?.hasSuffix(".Fullscreen")==true {
            DispatchQueue.main.asyncAfter(deadline:.now()+1.5){window.toggleFullScreen(nil)}
        }
        withExtendedLifetime(window){app.run()}
    }
}
