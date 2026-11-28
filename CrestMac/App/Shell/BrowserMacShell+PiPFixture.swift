import AppKit
import WebKit

extension BrowserMacShell {
    enum FixtureFailure: Error { case missingWindow, missingPage, timeout(String) }

    private final class FixturePinch: NSEvent {
        let amount: CGFloat
        let gesturePhase: NSEvent.Phase
        init(_ amount: CGFloat, _ phase: NSEvent.Phase) {
            self.amount=amount;gesturePhase=phase;super.init()
        }
        required init?(coder: NSCoder) { nil }
        override var type: NSEvent.EventType { .magnify }
        override var phase: NSEvent.Phase { gesturePhase }
        override var magnification: CGFloat { amount }
    }

    @MainActor func runPiPFixture(in root: URL) async {
        let traceFile = root.appendingPathComponent("trace.txt")
        var trace: [String] = []
        func log(_ message: String) {
            trace.append(message)
            try? trace.joined(separator: "\n").write(to: traceFile, atomically: true, encoding: .utf8)
        }
        do {
            guard let windows, let context = windows.contextBringingBrowserWindowForward(),
                let window = windows.activeBrowserWindow else { throw FixtureFailure.missingWindow }
            let port = try String(contentsOf: root.appendingPathComponent("port"), encoding: .utf8)
            let base = URL(string: "http://127.0.0.1:" + port)!
            let preferences = BrowserAppPreferenceStore.shared
            preferences.automaticallyEntersPictureInPicture = true
            preferences.floatsVideoOnDesktopSwitch = true
            preferences.floatsVideoOnAppSwitch = true
            preferences.redocksVideoOnFocus = true
            @MainActor func until(_ label: String, _ test: @MainActor () async -> Bool) async throws {
                for _ in 0..<100 {
                    if await test() { log(label); return }
                    try await Task.sleep(for: .milliseconds(120))
                }
                throw FixtureFailure.timeout(label)
            }
            @MainActor func command(_ page: BrowserPage, _ body: String) async -> Any? {
                guard let view = page.webKitView else { return nil }
                return try? await view.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: .page)
            }
            try context.browser.core.send(SelectDefaultEngine(engine: .webKit))
            let source = try await sourcePage(context, base)
            log("Crest is using WKWebView with a muted MSE stream, two source buffers and custom pause/audio controls")
            let tab = source.0, page = source.1
            @MainActor func flag(_ expression: String) async -> Bool {
                await command(page, "return !!(" + expression + ");") as? Bool == true
            }
            @MainActor func isPlaying() async -> Bool {
                await flag("document.querySelector('video')?.readyState >= 2 && !document.querySelector('video').paused")
            }
            @MainActor func isFloating() async -> Bool { await flag("document.pictureInPictureElement === document.querySelector('video') || document.querySelector('video').webkitPresentationMode === 'picture-in-picture'") }
            @MainActor func prepareSource() async throws {
                context.browser.selectTab(tab)
                window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps:true)
                try await until("Source is onscreen and frontmost") { NSApp.isActive && window.isKeyWindow && window.isOnActiveSpace }
                _ = await command(page, "const v=document.querySelector('video'); if(v) await v.play(); return true;")
                try await until("WebKit video is playing, muted, and inline") {
                    guard await isPlaying(), await flag("document.querySelector('video').muted") else {return false}
                    return !(await isFloating())
                }
                try await Task.sleep(for:.milliseconds(850))
            }
            @MainActor func verifyPlayback(_ name: String) async throws {
                let began = ProcessInfo.processInfo.systemUptime
                try await until(name + " opened WebKit video PiP") {
                    guard await isFloating() else {return false}
                    return NSApp.windows.contains {
                        $0 is BrowserPictureInPictureWindow && $0.isVisible && $0.isOnActiveSpace && $0.occlusionState.contains(.visible)
                    }
                }
                let observedMilliseconds = Int((ProcessInfo.processInfo.systemUptime - began) * 1000)
                log("Observed the \(name) player \(observedMilliseconds) ms after the destination was detected (120 ms polling)")
                let first = await command(page, "return document.querySelector('video').currentTime;") as? Double ?? -100
                try await until(name + " kept the video moving in the panel") {
                    guard let time = await command(page, "return document.querySelector('video')?.currentTime;") as? Double
                    else { return false }
                    return time > first + 0.4
                }
                guard let timeline = await page.pictureInPicture?.timeline(moving: nil), timeline.end > 17,
                    let sought = await page.pictureInPicture?.timeline(moving: .init(id: timeline.id, seconds: 17, relative: false)),
                    abs(sought.position - 17) < 1, await flag("document.querySelector('#decoy').currentTime === 0")
                else { throw FixtureFailure.missingPage }
                log(name + " sought the floating video without moving the other element")
            }
            @MainActor func verifyPinch(_ name: String) async throws {
                guard let panel = NSApp.windows.compactMap({ $0 as? BrowserPictureInPictureWindow }).first(where: { $0.isVisible }) else { throw FixtureFailure.missingWindow }
                let width=panel.videoContainer.bounds.width
                let ratio=width/panel.videoContainer.bounds.height
                let wasActive=NSApp.isActive
                panel.sendEvent(FixturePinch(0,.began))
                guard let surface=panel.contentView else { throw FixtureFailure.missingWindow }
                surface.magnify(with: FixturePinch(0.2,.changed))
                panel.sendEvent(FixturePinch(0.1,.changed))
                let grown=panel.videoContainer.bounds.size
                panel.sendEvent(FixturePinch(-0.3,.changed))
                panel.sendEvent(FixturePinch(0,.ended))
                let shrunk=panel.videoContainer.bounds.size
                guard abs(grown.width-width*1.32)<1.1, shrunk.width<width, abs(shrunk.width/shrunk.height-ratio)<0.03,
                    NSApp.isActive==wasActive, await isFloating(), await isPlaying()
                else {throw FixtureFailure.timeout("trackpad magnification and playback on "+name)}
                log(name+" accepted outward and inward AppKit pinch events without interrupting the video or stealing focus")
                if name=="desktop" && !FileManager.default.fileExists(atPath:root.appendingPathComponent("floating-player.png").path) {
                    let shot=Process();shot.executableURL=URL(fileURLWithPath:"/usr/sbin/screencapture")
                    shot.arguments=["-x","-o","-l"+String(panel.windowNumber),root.appendingPathComponent("floating-player.png").path]
                    try? shot.run()
                }
            }
            @MainActor func checkPanelGesture(resize: Bool) async throws {
                guard let panel=NSApp.windows.compactMap({ $0 as? BrowserPictureInPictureWindow }).first(where: { $0.isVisible }),
                    let surface=panel.contentView, let screen=panel.screen, let main=NSScreen.screens.first
                else { throw FixtureFailure.missingWindow }
                let before=panel.frame
                let start=NSPoint(x:resize ? 2 : before.width/2, y:before.height/2)
                let global=panel.convertPoint(toScreen:start)
                let work=screen.visibleFrame
                let shift: CGFloat = resize ? (before.minX-work.minX>90 ? -64 : 48) : (before.midX>work.midX ? -84 : 84)
                let otherDisplay = resize ? nil : NSScreen.screens.first { $0 != screen }
                let dest = otherDisplay.map { NSPoint(x:$0.visibleFrame.midX,y:$0.visibleFrame.midY) }
                    ?? NSPoint(x:global.x+shift,y:global.y+(resize ? 0 : 16))
                let sourceDisplay = window.screen
                @MainActor func warp(_ pos:NSPoint) -> Bool {
                    CGWarpMouseCursorPosition(CGPoint(x:pos.x,y:main.frame.maxY-pos.y)) == .success
                }
                @MainActor func event(_ type:NSEvent.EventType, _ pos:NSPoint) -> NSEvent? {
                    NSEvent.mouseEvent(with:type, location:panel.convertPoint(fromScreen:pos), modifierFlags:[],
                        timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber,
                        context:nil,eventNumber:0,clickCount:1,pressure:1)
                }
                let originalCursor=NSEvent.mouseLocation
                defer { _=warp(originalCursor) }
                guard warp(global), let down=event(.leftMouseDown,global) else {throw FixtureFailure.missingWindow}
                surface.mouseDown(with:down)
                try await Task.sleep(for:.milliseconds(60))
                guard warp(dest), let drag=event(.leftMouseDragged,dest) else {throw FixtureFailure.missingWindow}
                surface.mouseDragged(with:drag)
                try await Task.sleep(for:.milliseconds(160))
                guard let up=event(.leftMouseUp,dest) else {throw FixtureFailure.missingWindow}
                surface.mouseUp(with:up)
                try await Task.sleep(for:.milliseconds(300))
                let after=panel.frame
                if resize {
                    guard abs(after.width-before.width)>24,abs(after.height-before.height)>8 else {throw FixtureFailure.timeout("resizing the panel from its edge")}
                    log("An edge drag resized the actual video panel from \(Int(before.width))×\(Int(before.height)) to \(Int(after.width))×\(Int(after.height))")
                } else {
                    guard hypot(after.minX-before.minX,after.minY-before.minY)>30,!NSApp.isActive else {throw FixtureFailure.timeout("moving the background panel freely")}
                    log("The panel moved to an interior position while the other app stayed active")
                    if let otherDisplay {
                        guard panel.screen == otherDisplay, window.screen == sourceDisplay,
                            after.midX > otherDisplay.visibleFrame.minX + 60,
                            after.midX < otherDisplay.visibleFrame.maxX - 60
                        else { throw FixtureFailure.timeout("crossing displays independently of the browsing window") }
                        log("Hardware display check: player moved from \(screen.localizedName) to \(otherDisplay.localizedName) while the source stayed on \(sourceDisplay?.localizedName ?? "its display")")
                    }
                }
            }
            @MainActor func companion(_ name: String) async throws -> NSRunningApplication {
                let settings = NSWorkspace.OpenConfiguration()
                settings.activates = true; settings.addsToRecentItems = false
                return try await NSWorkspace.shared.openApplication(at:root.appendingPathComponent(name+".app"),configuration:settings)
            }
            var failures=0
            var checkedEdge=false, checkedBackgroundDrag=false
            let cases = ProcessInfo.processInfo.environment["CREST_PIP_EXISTING_SPACE_ONLY"] == "1"
                ? ["swipe", "fullscreen-source"] : ["tab", "app", "desktop", "tab", "app", "desktop", "swipe", "fullscreen-source"]
            for mode in cases {
                var other: NSRunningApplication?
                var soughtFromPanel = false
                var sourceEnteredFullScreen = false
                do {
                    if mode == "swipe" {
                        preferences.automaticallyEntersPictureInPicture = false
                        preferences.floatsVideoOnAppSwitch = false
                        preferences.floatsVideoOnDesktopSwitch = false
                        try await prepareSource()
                        other = try await companion("Fullscreen")
                        try await until("Created a real destination Space before the swipe-equivalent test") { !window.isOnActiveSpace }
                    } else if mode == "fullscreen-source" {
                        preferences.automaticallyEntersPictureInPicture = false
                        preferences.floatsVideoOnAppSwitch = false
                        preferences.floatsVideoOnDesktopSwitch = false
                        try await prepareSource()
                        other = try await companion("Other")
                        try await until("An ordinary destination desktop is available") { !NSApp.isActive && window.isOnActiveSpace }
                        try await prepareSource()
                        if !window.styleMask.contains(.fullScreen) {
                            window.toggleFullScreen(nil)
                            sourceEnteredFullScreen = true
                        }
                        try await until("Crest itself was full screen on its own desktop before departure") {
                            guard window.isOnActiveSpace, window.styleMask.contains(.fullScreen), let display=window.screen else {return false}
                            return abs(window.frame.width - display.frame.width) < 2
                        }
                    }
                    try await prepareSource()
                    if mode == "desktop" || mode == "swipe" || mode == "fullscreen-source" {
                        _ = await command(page, "document.querySelector('video').controls = false; return true;")
                        guard await flag("!document.querySelector('video').controls") else { throw FixtureFailure.missingPage }
                        log("The desktop test uses a muted autoplay preview with no native control bar")
                    }
                    preferences.automaticallyEntersPictureInPicture = mode == "tab"
                    preferences.floatsVideoOnAppSwitch = mode == "app"
                    preferences.floatsVideoOnDesktopSwitch = mode == "desktop" || mode == "swipe" || mode == "fullscreen-source"
                    if mode == "tab" {
                        _ = context.browser.openNewTab(url:base.appendingPathComponent("blank"))
                        try await until("Another browser tab is selected") {context.pages.activeTabID != tab}
                    } else if mode == "swipe" || mode == "fullscreen-source", let other {
                        // Use Mission Control's normal desktop shortcut from the
                        // test browser. On a runner without keyboard-posting access,
                        // select the already-existing full-screen Space through AppKit.
                        let arrow: CGKeyCode = mode == "fullscreen-source" ? 123 : 124
                        if CGPreflightPostEventAccess(), NSApp.isActive, window.isKeyWindow,
                            let src=CGEventSource(stateID:.combinedSessionState),
                            let down=CGEvent(keyboardEventSource:src,virtualKey:arrow,keyDown:true),
                            let up=CGEvent(keyboardEventSource:src,virtualKey:arrow,keyDown:false) {
                            down.flags = .maskControl; up.flags = .maskControl
                            down.post(tap:.cghidEventTap);up.post(tap:.cghidEventTap)
                            for _ in 0..<20 where window.isOnActiveSpace { try await Task.sleep(for:.milliseconds(100)) }
                        }
                        if window.isOnActiveSpace {
                            _ = other.activate(options:[])
                            log("AppKit selected the pre-existing destination Space")
                        } else {
                            log("Mission Control's Control–" + (arrow == 123 ? "Left" : "Right") + " shortcut moved to an existing desktop")
                        }
                        try await until("The unchanged WebKit tab is now on an inactive macOS Space") {
                            !window.isOnActiveSpace && context.pages.activeTabID == tab
                        }
                    } else {
                        other = try await companion(mode == "app" ? "Other" : "Fullscreen")
                        try await until(mode + " changed actual window visibility") {
                            !NSApp.isActive && (mode == "app" ? window.isOnActiveSpace : !window.isOnActiveSpace)
                        }
                        guard context.pages.activeTabID == tab else {throw FixtureFailure.missingPage}
                    }
                    try await verifyPlayback(mode)
                    soughtFromPanel = true
                    if mode == "tab", !checkedEdge { try await checkPanelGesture(resize:true); checkedEdge=true }
                    if mode == "app", !checkedBackgroundDrag || NSScreen.screens.count>1 { try await checkPanelGesture(resize:false); checkedBackgroundDrag=true }
                    if mode != "tab" {
                        try await verifyPinch(mode)
                        guard context.pages.activeTabID == tab else { throw FixtureFailure.missingWindow }
                        if mode != "swipe" && mode != "fullscreen-source" {
                            guard !NSApp.isActive else { throw FixtureFailure.missingWindow }
                            log("The destination app stayed in front; the source tab stayed selected")
                        }
                    }
                } catch {
                    failures += 1
                    let data = await command(page, "const v=document.querySelector('video');return JSON.stringify({paused:v?.paused,t:v?.currentTime,visibility:document.visibilityState,pip:!!document.pictureInPictureElement});") as? String ?? "no document"
                    log("FAIL \(mode): \(error), sourceOnDesktop=\(window.isOnActiveSpace) \(data)")
                }
                if let other {
                    _ = other.terminate()
                    for _ in 0..<50 where !other.isTerminated {try await Task.sleep(for:.milliseconds(100))}
                }
                context.browser.selectTab(tab)
                window.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)
                do {
                    try await until("Video is inline after returning to its source") { !(await isFloating()) }
                    if soughtFromPanel {
                        try await until("The returned video kept playing from the seek position") {
                            await flag("!document.querySelector('video').paused && document.querySelector('video').currentTime >= 16.9")
                        }
                    }
                } catch {failures+=1;log("FAIL redock: \(error)")}
                if sourceEnteredFullScreen && window.styleMask.contains(.fullScreen) {
                    window.toggleFullScreen(nil)
                    do { try await until("Crest left its disposable full-screen test Space") { !window.styleMask.contains(.fullScreen) } }
                    catch { failures+=1; log("FAIL fullscreen cleanup: \(error)") }
                }
                try await Task.sleep(for:.seconds(2))
            }
            do {
                try await prepareSource()
                preferences.automaticallyEntersPictureInPicture = true
                preferences.floatsVideoOnAppSwitch = false
                preferences.floatsVideoOnDesktopSwitch = false
                _ = await command(page, "document.querySelector('video').disablePictureInPicture = true; return true;")
                _ = context.browser.openNewTab(url: base.appendingPathComponent("blank"))
                try await Task.sleep(for: .seconds(3))
                if await isFloating() { throw FixtureFailure.timeout("site opted out of PiP") }
                log("Crest respected the website's PiP opt-out")
                context.browser.selectTab(tab)
                try await until("Source visible after the opt-out check") { context.pages.activeTabID == tab }
                _ = await command(page, "const v=document.querySelector('video'); v.disablePictureInPicture=false; v.pause(); return true;")
                try await Task.sleep(for: .seconds(1))
                _ = context.browser.openNewTab(url: base.appendingPathComponent("blank"))
                try await Task.sleep(for: .seconds(3))
                if await isFloating() { throw FixtureFailure.timeout("paused video stayed inline") }
                log("A video that was already paused stayed inline")
            } catch { failures += 1; log("FAIL opt-out: \(error)") }
            log("DONE failures=\(failures)")
            exit(failures == 0 ? 0 : 1)
        } catch {log("FATAL \(error)");exit(2)}
    }

    @MainActor private func sourcePage(_ context: BrowserMacWindowContext, _ base: URL) async throws -> (UUID,BrowserPage) {
        guard let tab = context.browser.openNewTab(url:base.appendingPathComponent("video")) else {throw FixtureFailure.missingPage}
        for _ in 0..<120 {
            if context.pages.activeTabID == tab, let page=context.pages.activePage,
                let view=page.webKitView,
                let ready=try? await view.callAsyncJavaScript("const v=document.querySelector('video'); return !!(v?.videoWidth && !v.controls && v.muted && v.currentSrc.startsWith('blob:') && v.dataset.streamingPlayer && window.fixtureSource?.sourceBuffers.length === 2);", arguments: [:], in: nil, contentWorld: .page) as? Bool, ready {
                return (tab,page)
            }
            try await Task.sleep(for:.milliseconds(150))
        }
        throw FixtureFailure.missingPage
    }
}
