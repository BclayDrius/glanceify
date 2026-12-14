import XCTest
@testable import Glanceify

/// Hits the network, so it only runs when asked:
/// `GFY_LYRICS_VIDEO=<videoID> [GFY_LYRICS_TITLE=…] [GFY_LYRICS_ARTIST=…] [GFY_LYRICS_SOURCE=…] swift test --filter LyricsLiveTests`
final class LyricsLiveTests: XCTestCase {
    func testResolveLive() async throws {
        let env = ProcessInfo.processInfo.environment
        let video = env["GFY_LYRICS_VIDEO"].flatMap { $0.isEmpty || $0 == "-" ? nil : $0 }
        let title = env["GFY_LYRICS_TITLE"] ?? ""
        guard video != nil || !title.isEmpty else {
            throw XCTSkip("set GFY_LYRICS_VIDEO or GFY_LYRICS_TITLE to run")
        }
        let report = await LyricsSelfTest.report(
            videoID: video,
            title: title,
            artist: env["GFY_LYRICS_ARTIST"] ?? "",
            source: env["GFY_LYRICS_SOURCE"] ?? (video != nil ? "YouTube" : "Spotify")
        )
        if let path = env["GFY_LYRICS_OUT"] {
            try report.write(toFile: path, atomically: true, encoding: .utf8)
        } else {
            print(report)
        }
    }
}
