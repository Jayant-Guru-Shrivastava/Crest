import AppKit
import WebKit

extension BrowserMacShell {
    enum LivePreviewError: Error { case noWindow, timeout(String) }

    @MainActor func runPiPFixture(in root: URL) async {
        let traceURL = root.appendingPathComponent("trace.txt")
        var trace: [String] = []
        func record(_ text: String) {
            trace.append(text)
            try? trace.joined(separator: "\n").write(to: traceURL, atomically: true, encoding: .utf8)
        }
        @MainActor func waitFor(_ label: String, seconds: Int = 15, _ check: @MainActor () async -> Bool) async throws {
            for _ in 0..<(seconds * 5) {
                if await check() { record(label); return }
                try await Task.sleep(for: .milliseconds(200))
            }
            throw LivePreviewError.timeout(label)
        }
        do {
            guard let windows, let context = windows.contextBringingBrowserWindowForward(),
                  let window = windows.activeBrowserWindow else { throw LivePreviewError.noWindow }
            let preferences = BrowserAppPreferenceStore.shared
            preferences.redocksVideoOnFocus = true
            try context.browser.core.send(SelectDefaultEngine(engine: .chromium))
            let url = URL(string: "https://www.netflix.com/title/80057281")!
            guard let origin=SiteOrigin(url:url) else {throw LivePreviewError.noWindow}
            try context.browser.core.send(EditEngineRule(previousOrigin:nil,origin:origin,engine:.chromium))
            guard let tab = context.browser.openNewTab(url: url) else { throw LivePreviewError.noWindow }
            try await waitFor("Public Netflix tab created") { context.pages.activeTabID == tab && context.pages.activePage != nil }
            guard let page = context.pages.activePage else { throw LivePreviewError.noWindow }
            @MainActor func script(_ body: String) async -> Any? {
                if let web = page.webKitView { return try? await web.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: .defaultClient) }
                if let chromium = page.pageEngine.contentScripting { return try? await chromium.callAsyncJavaScriptInMainFrame(body, arguments: [:]) }
                return nil
            }
            let players = "Array.from(document.querySelectorAll('video'))"
            let floating = "document.pictureInPictureElement || " + players + ".find(v => v.webkitPresentationMode === 'picture-in-picture')"
            @MainActor func ownsFloatingVideo() async -> Bool {
                await script("return !!(" + floating + ");") as? Bool == true
            }
            @MainActor func describe() async -> String {
                await script("return JSON.stringify({title:document.title,urlHost:location.hostname,visible:document.visibilityState,videos:" + players + ".map(v=>({muted:v.muted,time:Math.round(v.currentTime),duration:Math.round(v.duration),playing:!v.paused,allowed:!v.disablePictureInPicture,size:v.videoWidth,rect:Math.round(v.getBoundingClientRect().width)}))});") as? String ?? "No page readback"
            }
            @MainActor func playingPublicPreview() async -> Bool {
                await script("return location.hostname==='www.netflix.com' && " + players + ".some(v=>v.muted&&!v.paused&&v.currentTime>0.25&&v.readyState>=2&&!v.disablePictureInPicture&&v.videoWidth>=160);") as? Bool == true
            }
            record(page.webKitView == nil ? "Netflix used Chromium" : "Netflix used the built-in WebKit site route with Chromium selected as the browser default")
            do {
                try await waitFor("A public Netflix player loaded", seconds: 45) {
                    await script("return " + players + ".some(v=>v.videoWidth>=160&&!v.disablePictureInPicture);") as? Bool == true
                }
                _ = await script("const v=" + players + ".find(v=>v.getBoundingClientRect().width>160&&!v.disablePictureInPicture);v?.scrollIntoView({block:'center'});return true;")
                do {
                    try await waitFor("The public Netflix preview started on its own when visible", seconds: 8, playingPublicPreview)
                } catch {
                    let point = await script("""
                        const play = Array.from(document.querySelectorAll('button,[role=button]')).find(b=>{
                          const label=(b.getAttribute('aria-label')||b.textContent||'').trim();
                          const r=b.getBoundingClientRect(),x=r.x+r.width/2,y=r.y+r.height/2;
                          return /^(play|play trailer|play preview|resume)$/i.test(label) && r.width>0 && r.height>0
                            && x>=0 && x<innerWidth && y>=0 && y<innerHeight && b.contains(document.elementFromPoint(x,y));
                        });
                        if (!play) return null;
                        const r=play.getBoundingClientRect();return [r.x+r.width/2,r.y+r.height/2,innerWidth,innerHeight];
                        """) as? [Double]
                    if let web=page.webKitView, let p=point, p.count==4, p[2]>0, p[3]>0 {
                        let x=web.bounds.minX+p[0]*web.bounds.width/p[2]
                        let dy=p[1]*web.bounds.height/p[3]
                        let local=NSPoint(x:x,y:web.isFlipped ? web.bounds.minY+dy : web.bounds.maxY-dy)
                        let whereInWindow=web.convert(local,to:nil)
                        for type: NSEvent.EventType in [.leftMouseDown,.leftMouseUp] {
                            if let event=NSEvent.mouseEvent(with:type,location:whereInWindow,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1) {
                                window.sendEvent(event)
                            }
                        }
                        record("Clicked the public trailer’s visible Play button in the real browser window")
                        for _ in 0..<18 {
                            if await playingPublicPreview() { break }
                            try await Task.sleep(for:.milliseconds(160))
                        }
                    }
                    if !(await playingPublicPreview()) {
                        // An explicit media play request tests departure from a playing
                        // preview on hosts where the site leaves its trailer paused.
                        let played=await script("const v="+players+".find(v=>v.muted&&!v.disablePictureInPicture&&v.getBoundingClientRect().width>=160);if(!v)return 'unavailable';try{await v.play();return 'started'}catch(e){return e.name};") as? String
                        record("Explicit ordinary video.play() on the permitted public trailer: "+(played ?? "no result"))
                    }
                    try await waitFor("The permitted public Netflix preview is playing after starting it", seconds: 15, playingPublicPreview)
                }
            } catch { record(await describe()); throw error }
            guard page.webKitView == nil, page.pageEngine.contentScripting != nil else { throw LivePreviewError.timeout("The public site rule did not select Chromium") }
            record("Confirmed the original Netflix title is running in the patched Chromium engine")
            record(await describe())
            @MainActor func rendererState() async -> String {
                guard let web=page.webKitView else {return "Chromium route"}
                let body=BrowserMediaPlayerPolicyScript.source + """
                \nreturn JSON.stringify({ready:globalThis.__crestPictureInPicture?.snapshot(),visibility:document.visibilityState,
                  players:Array.from(document.querySelectorAll('video')).map(v=>({playing:!v.paused,muted:v.muted,allowed:!v.disablePictureInPicture,
                  supports:v.webkitSupportsPresentationMode?.('picture-in-picture'),decorative:isDecorative(v),controls:hasPlayerControls(v,false,true),
                  actions:(()=>{let e=v;for(let i=0;i<6&&e;i++,e=e.parentElement){const bs=Array.from(e.querySelectorAll('button,[role=button]')).map(b=>(b.getAttribute('aria-label')||b.textContent||'').trim()).filter(n=>/^(play|pause|replay|unmute|mute|sound|volume|audio)\\b/i.test(n)).slice(0,4);if(bs.length)return bs}return []})(),
                  box:[v.getBoundingClientRect().x,v.getBoundingClientRect().y,v.getBoundingClientRect().width,v.getBoundingClientRect().height].map(Math.round)}))});
                """
                return (try? await web.callAsyncJavaScript(body,arguments:[:],in:nil,contentWorld:BrowserPictureInPictureContentBridge.contentWorld)) as? String ?? "No snapshot"
            }
            var failures = 0
            let trial = ProcessInfo.processInfo.environment["CREST_PUBLIC_NETFLIX_TRIAL"]
            let modes = trial.map { [$0] } ?? ["tab", "app", "desktop", "manual-before-tab"]
            for mode in modes {
                var helper: NSRunningApplication?
                do {
                    context.browser.selectTab(tab)
                    window.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps: true)
                    try await waitFor("The source is back on screen for "+mode) { NSApp.isActive && window.isOnActiveSpace && context.pages.activeTabID==tab }
                    try await waitFor("The Netflix source is ready again for "+mode,seconds:20) {
                        await script("return "+players+".some(v=>v.videoWidth>0&&!v.disablePictureInPicture&&v.getBoundingClientRect().width>=160);") as? Bool == true
                    }
                    if !(await playingPublicPreview()) {
                        let started=await script("const v="+players+".find(v=>v.muted&&!v.disablePictureInPicture&&v.getBoundingClientRect().width>=160&&getComputedStyle(v).filter==='none');if(!v)return 'unavailable';try{await v.play();return 'started'}catch(e){return e.name};") as? String
                        record("Started this independent public trailer trial on "+mode+": "+(started ?? "unavailable"))
                    }
                    try await waitFor("Source is visible, frontmost and playing before "+mode) {
                        guard NSApp.isActive && window.isOnActiveSpace else { return false }
                        return await script("return "+players+".some(v=>!v.paused&&v.muted&&!v.disablePictureInPicture&&v.currentTime>0.25);") as? Bool == true
                    }
                    // A public title may navigate again as it initializes its
                    // trailer. A paused or replaced preview isn't a departure
                    // from a playing video. Observe the same live DOM player
                    // advancing and wait for Crest to know it before leaving.
                    for attempt in 0..<3 {
                        let fingerprint = await script("""
                          const vs=Array.from(document.querySelectorAll('video'));
                          const v=vs.find(x=>x.muted&&!x.disablePictureInPicture&&x.getBoundingClientRect().width>=160&&getComputedStyle(x).filter==='none');
                          if(!v)return null;
                          if(v.paused)try{await v.play()}catch(e){return null}
                          globalThis.__crestStablePublicPreview={v,src:v.currentSrc,t:v.currentTime};
                          return performance.timeOrigin;
                          """) as? Double
                        try await Task.sleep(for:.milliseconds(1600))
                        let stable = await script("""
                          const s=globalThis.__crestStablePublicPreview;
                          return !!(s&&s.v.isConnected&&!s.v.paused&&s.v.readyState>=2&&s.v.muted&&!s.v.disablePictureInPicture
                            &&s.src===s.v.currentSrc&&s.v.currentTime>s.t+0.7);
                          """) as? Bool == true
                        let native = (page.pictureInPicture as? any BrowserAutomaticPictureInPictureClient)?.canAutomaticallyEnterPictureInPicture == true
                        if stable && native, let fingerprint {
                            record("Same permitted Netflix foreground video advancing before "+mode+", document "+String(format:"%.0f",fingerprint))
                            break
                        }
                        if attempt==2 {throw LivePreviewError.timeout("The public site did not keep an eligible foreground video playing before "+mode)}
                    }
                    _ = await script("""
                globalThis.__crestPublicEvents = [];
                for(const type of ['visibilitychange','pause','playing','emptied','enterpictureinpicture','leavepictureinpicture','webkitpresentationmodechanged'])
                  document.addEventListener(type,e=>{const v=e.target.tagName==='VIDEO'?e.target:null;globalThis.__crestPublicEvents.push({event:type,at:Math.round(performance.now()),hidden:document.hidden,v:v?Array.from(document.querySelectorAll('video')).indexOf(v):-1,playing:v?!v.paused:false,loaded:v?v.readyState:-1,pip:!!document.pictureInPictureElement});},true);
                return true;
                """)
                    let expected = await script("""
                        const candidates = Array.from(document.querySelectorAll('video')).filter(v => !v.paused && !v.disablePictureInPicture && v.videoWidth > 0);
                        const sharp = candidates.find(v => !getComputedStyle(v).filter.includes('blur') && candidates.some(other => other !== v && other.currentSrc === v.currentSrc && getComputedStyle(other).filter.includes('blur')));
                        globalThis.__crestExpectedNetflixPreview = sharp || (candidates.length === 1 ? candidates[0] : null);
                        return sharp ? 'foreground of a mirrored trailer' : candidates.length === 1 ? 'single playing trailer' : 'multiple players';
                        """) as? String ?? "unknown"
                    record("Netflix source layout on " + mode + " was " + expected)
                    preferences.automaticallyEntersPictureInPicture = mode == "tab"
                    preferences.floatsVideoOnAppSwitch = mode == "app"
                    preferences.floatsVideoOnDesktopSwitch = mode == "desktop"
                    record("Public player eligibility before "+mode+" "+(await rendererState()))
                    if mode=="manual-before-tab",let view=page.webKitView {
                        let body="const candidates="+players+";const v=globalThis.__crestExpectedNetflixPreview || candidates.find(x=>!x.paused&&!x.disablePictureInPicture&&x.getBoundingClientRect().width>=160); if(v&&!v.disablePictureInPicture){v.requestPictureInPicture().catch(()=>{});} true;"
                        _ = try? await view.evaluateJavaScript(body,in:nil,in:.defaultClient)
                        try await waitFor("Manual foreground Netflix PiP opened BEFORE the source tab departed") { await ownsFloatingVideo() }
                    }
                    if mode == "tab" || mode == "manual-before-tab" {
                        _ = context.browser.openNewTab(url: URL(string: "about:blank")!)
                        try await waitFor("Crest selected a different tab") { context.pages.activeTabID != tab }
                    } else {
                        let options = NSWorkspace.OpenConfiguration()
                        options.activates = true
                        options.addsToRecentItems = false
                        helper = try await NSWorkspace.shared.openApplication(at: root.appendingPathComponent(mode == "app" ? "Other.app" : "Fullscreen.app"), configuration: options)
                        try await waitFor("The destination app or Space became active for " + mode) { !NSApp.isActive && (mode == "app" ? window.isOnActiveSpace : !window.isOnActiveSpace) && context.pages.activeTabID == tab }
                    }
                    try await waitFor("Netflix automatically opened a real visible floating player on " + mode) {
                        guard await ownsFloatingVideo() else { return false }
                        return NSApp.windows.contains { $0 is BrowserPictureInPictureWindow && $0.isOnActiveSpace && $0.isVisible && $0.occlusionState.contains(.visible) }
                    }
                    guard await script("const v="+floating+";return !!v && (!globalThis.__crestExpectedNetflixPreview || globalThis.__crestExpectedNetflixPreview===v);") as? Bool == true else {
                        throw LivePreviewError.timeout("Netflix floated the backdrop copy instead of the foreground trailer on "+mode)
                    }
                    record("PiP owns the original Netflix preview the viewer saw on "+mode)
                    let before = await script("const v="+floating+";return v?.currentTime;") as? Double ?? -1
                    try await waitFor("The Netflix preview kept playing in the panel on " + mode) {
                        guard let value = await script("const v="+floating+";return v&&!v.paused ? v.currentTime : -1;") as? Double else { return false }
                        return before >= 0 && value > before + 0.4
                    }
                    if let timeline = await page.pictureInPicture?.timeline(moving: nil), timeline.end-timeline.start>5 {
                        let target = timeline.position < timeline.end-4 ? timeline.position+2 : timeline.start+1
                        guard let actual = await page.pictureInPicture?.timeline(moving: .init(id: timeline.id, seconds: target, relative: false)), abs(actual.position-target)<1 else { throw LivePreviewError.timeout("Seeking the real Netflix preview on "+mode) }
                        try await waitFor("The same Netflix video kept playing AFTER the seek on "+mode,seconds:5) {
                            guard let t=await script("const v="+floating+";return v&&!v.paused ? v.currentTime : -1;") as? Double else{return false}
                            return t>target+0.35 && t<target+6
                        }
                        record("The floating Netflix preview accepted a seek on "+mode)
                    }
                } catch { failures+=1;record("FAIL "+mode+" "+String(describing:error));record(await describe());record("Events "+mode+" "+((await script("return JSON.stringify(globalThis.__crestPublicEvents?.slice(-18));")) as? String ?? "none"));record("Late state "+(await rendererState())) }
                if let helper {
                    _ = helper.terminate()
                    for _ in 0..<50 where !helper.isTerminated {try await Task.sleep(for:.milliseconds(100))}
                }
                context.browser.selectTab(tab)
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps:true)
                do { try await waitFor("The preview returned inline on "+mode) { !(await ownsFloatingVideo()) } }
                catch { failures+=1;record("FAIL redock "+mode) }
            }
            record("DONE failures=\(failures)")
            exit(failures == 0 ? 0 : 1)
        } catch { record("FATAL "+String(describing:error));exit(2) }
    }
}
