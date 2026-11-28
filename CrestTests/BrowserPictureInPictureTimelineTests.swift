import Testing
import WebKit

@testable import Crest

@MainActor
@Suite("Picture in Picture seeking")
struct BrowserPictureInPictureTimelineTests {
    @Test("A mirrored trailer floats the foreground player that owns the visible timeline")
    func mirroredTrailerChoosesTheForegroundPlayer() async throws {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let world = WKContentWorld.defaultClient
        configuration.userContentController.add(PreviewMessages(), contentWorld: world, name: "crestPictureInPicture")
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 640, height: 360), configuration: configuration)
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
                """, arguments: [:], in: nil, contentWorld: world) as? [String])
        try #require(choices.count == 4 && choices.allSatisfy { !$0.isEmpty })
        #expect(choices[0] == choices[1])
        #expect(choices[0] != choices[3])
        #expect(choices[2] == choices[3])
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
