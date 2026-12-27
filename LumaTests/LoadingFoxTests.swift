import AVFoundation
import XCTest

final class LoadingFoxTests: XCTestCase {
    func testBundledMovieIsShortAndSilent() async throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "LoadingFox", withExtension: "mp4"))
        let asset = AVURLAsset(url: url)
        let video = try await asset.loadTracks(withMediaType: .video)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(video.count, 1)
        XCTAssertTrue(audio.isEmpty)
        XCTAssertEqual(duration.seconds, 3, accuracy: 0.02)
    }
}
