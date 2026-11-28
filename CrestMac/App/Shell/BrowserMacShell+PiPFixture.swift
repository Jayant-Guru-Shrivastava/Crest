import AppKit

extension BrowserMacShell {
    enum FixtureFailure: Error { case missingWindow, missingPage, timeout(String) }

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
                guard let channel = page.pageEngine.contentScripting else { return nil }
                return try? await channel.callAsyncJavaScriptInMainFrame(body,arguments: [:])
            }
            let source = try await sourcePage(context, base)
            let tab = source.0, page = source.1
            @MainActor func flag(_ expression: String) async -> Bool {
                await command(page, "return !!(" + expression + ");") as? Bool == true
            }
            @MainActor func isPlaying() async -> Bool {
                await flag("document.querySelector('video')?.readyState >= 2 && !document.querySelector('video').paused")
            }
            @MainActor func isFloating() async -> Bool { await flag("document.pictureInPictureElement === document.querySelector('video')") }
            @MainActor func prepareSource() async throws {
                context.browser.selectTab(tab)
                window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps:true)
                try await until("Source is onscreen and frontmost") { NSApp.isActive && window.isKeyWindow && window.isOnActiveSpace }
                _ = await command(page, "const v=document.querySelector('video'); if(v) await v.play(); return true;")
                try await until("Chromium video is playing, muted, and inline") {
                    guard await isPlaying(), await flag("document.querySelector('video').muted") else {return false}
                    return !(await isFloating())
                }
                try await Task.sleep(for:.milliseconds(850))
            }
            @MainActor func verifyPlayback(_ name: String) async throws {
                let began = ProcessInfo.processInfo.systemUptime
                try await until(name + " opened Chromium video PiP") {
                    guard await isFloating() else {return false}
                    return NSApp.windows.contains {
                        $0 is BrowserPictureInPictureWindow && $0.isVisible && $0.isOnActiveSpace
                    }
                }
                let observedMilliseconds = Int((ProcessInfo.processInfo.systemUptime - began) * 1000)
                log("Observed the \(name) player \(observedMilliseconds) ms after the destination was detected (120 ms polling)")
                let first = await command(page, "return document.pictureInPictureElement.currentTime;") as? Double ?? -100
                try await until(name + " kept the video moving in the panel") {
                    guard let time = await command(page, "return document.pictureInPictureElement?.currentTime;") as? Double
                    else { return false }
                    return time > first + 0.4
                }
                guard let timeline = await page.pictureInPicture?.timeline(moving: nil), timeline.end > 17,
                    let sought = await page.pictureInPicture?.timeline(moving: .init(id: timeline.id, seconds: 17, relative: false)),
                    abs(sought.position - 17) < 1, await flag("document.querySelector('#decoy').currentTime === 0")
                else { throw FixtureFailure.missingPage }
                log(name + " sought the floating video without moving the other element")
            }
            @MainActor func companion(_ name: String) async throws -> NSRunningApplication {
                let settings = NSWorkspace.OpenConfiguration()
                settings.activates = true; settings.addsToRecentItems = false
                return try await NSWorkspace.shared.openApplication(at:root.appendingPathComponent(name+".app"),configuration:settings)
            }
            var failures=0
            for mode in ["tab", "app", "desktop", "tab", "app", "desktop"] {
                var other: NSRunningApplication?
                var soughtFromPanel = false
                do {
                    try await prepareSource()
                    if mode == "desktop" {
                        _ = await command(page, "document.querySelector('video').controls = false; return true;")
                        guard await flag("!document.querySelector('video').controls") else { throw FixtureFailure.missingPage }
                        log("The desktop test uses a muted autoplay preview with no native control bar")
                    }
                    preferences.automaticallyEntersPictureInPicture = mode == "tab"
                    preferences.floatsVideoOnAppSwitch = mode == "app"
                    preferences.floatsVideoOnDesktopSwitch = mode == "desktop"
                    if mode == "tab" {
                        _ = context.browser.openNewTab(url:base.appendingPathComponent("blank"))
                        try await until("Another browser tab is selected") {context.pages.activeTabID != tab}
                    } else {
                        other = try await companion(mode == "app" ? "Other" : "Fullscreen")
                        try await until(mode + " changed actual window visibility") {
                            !NSApp.isActive && (mode == "app" ? window.isOnActiveSpace : !window.isOnActiveSpace)
                        }
                        guard context.pages.activeTabID == tab else {throw FixtureFailure.missingPage}
                    }
                    try await verifyPlayback(mode)
                    soughtFromPanel = true
                    if mode != "tab" {
                        guard !NSApp.isActive, context.pages.activeTabID == tab else { throw FixtureFailure.missingWindow }
                        log("The destination app stayed in front; the source tab stayed selected")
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
                let engine=page.pageEngine.contentScripting,
                let ready=try? await engine.callAsyncJavaScriptInMainFrame("return !!document.querySelector('video')?.videoWidth;",arguments:[:]) as? Bool, ready {
                return (tab,page)
            }
            try await Task.sleep(for:.milliseconds(150))
        }
        throw FixtureFailure.missingPage
    }
}
