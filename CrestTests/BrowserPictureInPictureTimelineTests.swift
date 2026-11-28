import Testing
import WebKit

@testable import Crest

@MainActor
@Suite("Picture in Picture seeking")
struct BrowserPictureInPictureTimelineTests {
    private func previewWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(
            PreviewMessages(), contentWorld: .defaultClient, name: "crestPictureInPicture")
        return WKWebView(frame: CGRect(x: 0, y: 0, width: 640, height: 360), configuration: configuration)
    }

    @Test("A mirrored trailer floats the foreground player that owns the visible timeline")
    func mirroredTrailerChoosesTheForegroundPlayer() async throws {
        let view = previewWebView()
        let choices = try #require(
            try await view.callAsyncJavaScript(
                """
                const sources = ['https://example.org/trailer', 'https://example.org/trailer'];
                const playing = [true, true];
                document.body.innerHTML = '<video controls style="position:absolute;inset:0;width:640px;height:360px;filter:blur(24px)"></video>'
                  + '<video controls style="position:absolute;left:100px;top:45px;width:400px;height:240px"></video>';
                Array.from(document.querySelectorAll('video')).forEach((video, i) => {
                  Object.defineProperties(video, {
                    currentSrc: { get: () => sources[i] }, paused: { get: () => !playing[i] },
                    readyState: { value: 4 }, videoWidth: { value: 640 }, videoHeight: { value: 360 },
                    webkitSupportsPresentationMode: { value: () => true }
                  });
                });
                \(BrowserPictureInPictureScript.source)
                const pick = () => globalThis.__crestPictureInPicture.snapshot().videoID || '';
                const paired = pick();
                playing[0] = false;
                const front = pick();
                playing[0] = true;
                sources[1] = 'https://example.org/unrelated';
                const unrelated = pick();
                playing[1] = false;
                return [paired, front, unrelated, pick()];
                """, arguments: [:], in: nil, contentWorld: .defaultClient) as? [String])
        try #require(choices.count == 4 && choices.allSatisfy { !$0.isEmpty })
        #expect(choices[0] == choices[1])
        #expect(choices[0] != choices[3])
        #expect(choices[2] == choices[3])
    }

    @Test("A Space transition keeps its muted preview only when the same video was playing before it hid")
    func remembersOnlyPlaybackPausedOnDeparture() async throws {
        let view = previewWebView()
        let snapshots = try #require(
            try await view.callAsyncJavaScript(
                """
                let hidden = false, paused = false, clock = 100, src = 'https://example.org/trailer';
                Object.defineProperty(document, 'hidden', { get: () => hidden });
                Object.defineProperty(performance, 'now', { value: () => clock });
                document.body.innerHTML = '<video controls muted style="width:400px;height:240px"></video>';
                const video = document.querySelector('video');
                Object.defineProperties(video, {
                  currentSrc: { get: () => src }, paused: { get: () => paused },
                  readyState: { value: 4 }, videoWidth: { value: 640 }, videoHeight: { value: 360 },
                  webkitSupportsPresentationMode: { value: () => true }
                });
                \(BrowserPictureInPictureScript.source)
                const eligible = () => globalThis.__crestPictureInPicture.snapshot().eligible;
                const visibility = value => { hidden = value; document.dispatchEvent(new Event('visibilitychange')); };
                const visible = eligible();
                paused = true; visibility(true); video.dispatchEvent(new Event('pause'));
                const departure = eligible();
                clock += 2500;
                const expired = eligible();
                paused = false; visibility(false); eligible();
                paused = true; visibility(true); src += '?new';
                const changed = eligible();
                paused = false; visibility(false); eligible();
                paused = true; video.dispatchEvent(new Event('pause')); visibility(true);
                return [visible, departure, expired, changed, eligible()];
                """, arguments: [:], in: nil, contentWorld: .defaultClient) as? [Bool])
        #expect(snapshots == [true, true, false, false, false])
    }

    @Test("A muted trailer can show Play and Unmute while its preview is already running")
    func distinguishesPreviewTransportFromBackgroundDecoration() async throws {
        let view = previewWebView()
        let states = try #require(
            try await view.callAsyncJavaScript(
                """
                \(BrowserMediaPlayerPolicyScript.source)
                document.body.innerHTML = '<main><video muted style="width:400px;height:240px"></video>'
                  + '<button aria-label="Play"></button><button aria-label="Unmute"></button></main>';
                const v = document.querySelector('video');
                const [play, audio] = document.querySelectorAll('button');
                const preview = () => hasPlayerControls(v, false, true);
                const playAndUnmute = preview(), normalSession = hasPlayerControls(v);
                play.setAttribute('aria-label', 'Replay trailer');
                audio.setAttribute('aria-label', 'Turn sound on');
                const replay = preview();
                play.setAttribute('aria-label', 'More information');
                const missingTransport = preview();
                audio.remove(); play.setAttribute('aria-label', 'Play or unmute background animation');
                return [playAndUnmute, normalSession, replay, missingTransport, preview()];
                """, arguments: [:], in: nil, contentWorld: .defaultClient) as? [Bool])
        #expect(states == [true, false, true, false, false])
    }

    @Test("A delayed seek cannot move the next floating video")
    func seekStaysWithItsPresentation() async throws {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        let world = WKContentWorld.defaultClient
        _ = try await view.callAsyncJavaScript(
            """
            const players = Array.from({ length: 2 }, () => {
              const player = document.createElement('video');
              document.documentElement.append(player);
              Object.defineProperties(player, {
                currentTime: { value: 12, writable: true },
                seekable: { value: { length: 1, start: () => 0, end: () => 90 } }
              });
              return player;
            });
            globalThis.players = players;
            Object.defineProperty(document, 'pictureInPictureElement', { get: () => players[0] });
            """, arguments: [:], in: nil, contentWorld: world)
        func read(_ seek: BrowserPictureInPictureTimeline.Seek? = nil) async -> BrowserPictureInPictureTimeline? {
            await BrowserPictureInPictureTimeline.read(moving: seek) { body, arguments in
                try await view.callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: world)
            }
        }

        let first = try #require(await read())
        let skip = BrowserPictureInPictureTimeline.Seek(id: first.id, seconds: 10, relative: true)
        #expect(await read(skip)?.position == 22)
        _ = try await view.callAsyncJavaScript(
            "players.reverse();", arguments: [:], in: nil, contentWorld: world)
        #expect(await read(skip) == nil)
        let second = try #require(await read())
        #expect(second.id != first.id)
        #expect(second.position == 12)
    }
}

private final class PreviewMessages: NSObject, WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {}
}
