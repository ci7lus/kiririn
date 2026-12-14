import Foundation
import Logging
import Testing

@testable import kiririn

struct CredentialRedactingLogHandlerTests {
    @Test func preservesFullPathsAndUnrelatedLogFields() {
        for line in [
            "play(playable: file:///Users/viewer/Movies/recording%201.ts)",
            "SSE stream opening: http://[::1]:40772/api/services/123/data-broadcast/bml/events",
            "open URL accepted: https://tv.example/@live/a=b&c=d/stream",
            "statusCode=403; url=https://tv.example/live; bytes=512",
        ] {
            #expect(CredentialRedactingLogHandler.redact(line) == line)
        }
    }

    @Test func keepsOnlyParameterNamesInPlaybackIDsAndErrors() throws {
        let url = try #require(
            URL(string: "https://me:p%40ss@tv.example:8888/live/1?token=one&mode=0&%54oken=two#t=5")
        )
        let id = Playable.stableID(for: .directURL(url))
        let message = "id=\(id) HTTP 403, https://cdn.example/a.ts?custom=abc&quality=hd"
        #expect(
            CredentialRedactingLogHandler.redact(message)
                == "id=direct-https://tv.example:8888/live/1?token&mode&%54oken#t HTTP 403, https://cdn.example/a.ts?custom&quality"
        )
    }

    @Test func omitsValuesWithoutInterpretingNestedURLs() {
        for value in [
            "https://cdn.example/a?token=a?b=c",
            "https%3A%2F%2Fa%3Ab%40cdn.example%2F1%3Ftoken%3Dabc%26mode%3D2",
        ] {
            let line = "play(playable: https://tv.example/open?url=\(value)&mode=1&mode=2&flag)"
            #expect(
                CredentialRedactingLogHandler.redact(line)
                    == "play(playable: https://tv.example/open?url&mode&mode&flag)")
        }
    }

    @Test func removesPathParameterAndFragmentValuesAndMasksHeaders() {
        let text =
            "https://tv.example/live;token=abc;mode=1/stream#access_token=secret&state=ok\nAuthorization: Basic abc\nCookie:id=1; key=2\nX-Custom: xyz"
        #expect(
            CredentialRedactingLogHandler.redact(text)
                == "https://tv.example/live;token;mode/stream#access_token&state\nAuthorization: ***\nCookie: ***\nX-Custom: ***"
        )
    }

    @Test func masksHeaderValuesAndKeepsVLCContext() {
        let metadata: Logger.Metadata = [
            "headers": ["Authorization": "Bearer abc", "X-Custom": "def"],
            "url": "https://tv.example/a?api_key=secret&mode=1",
            "vlc.file": "/Users/viewer/Movies/recording.ts",
        ]
        #expect(
            CredentialRedactingLogHandler.redact(metadata) == [
                "headers": ["Authorization": "***", "X-Custom": "***"],
                "url": "https://tv.example/a?api_key&mode",
                "vlc.file": "/Users/viewer/Movies/recording.ts",
            ])
    }

    @Test func masksResponseFieldsEvenWhenThePreviewEndsInsideAString() {
        let message =
            #"response={"name":"番組","data":{"password":"p\"ass","token":123},"custom":"cut"#
        #expect(
            CredentialRedactingLogHandler.redact(message)
                == #"response={"name":"***","data":{"password":"***","token":"***"},"custom":"***""#
        )
    }
}
