import XCTest
@testable import MacWebcamController

final class PreviewExposureTests: XCTestCase {
    func testNormalizesVideoAndFullRangeLuma() {
        XCTAssertEqual(PreviewExposureFrame.brightness(0, videoRange: true), 0)
        XCTAssertEqual(PreviewExposureFrame.brightness(16, videoRange: true), 0)
        XCTAssertEqual(PreviewExposureFrame.brightness(235, videoRange: true), 100)
        XCTAssertEqual(PreviewExposureFrame.brightness(255, videoRange: true), 100)
        XCTAssertEqual(PreviewExposureFrame.brightness(16, videoRange: false), 6)
        XCTAssertEqual(PreviewExposureFrame.brightness(235, videoRange: false), 92)
    }

    func testCountsBothZebraThresholdsAndPreservesHistogramEndpoints() {
        let frame = PreviewExposureFrame(columns: 3, rows: 2, aspectRatio: 1.5, levels: [0, 5, 6, 94, 95, 100])
        XCTAssertEqual(frame.histogram.first, 1)
        XCTAssertEqual(frame.histogram.last, 1)
        XCTAssertEqual(frame.histogram.reduce(0, +), 6)
        XCTAssertEqual(frame.mean, 50)
        XCTAssertEqual(frame.shadowPercent, 33)
        XCTAssertEqual(frame.highlightPercent, 33)
        XCTAssertTrue(PreviewZebras.highlights.marks(95))
        XCTAssertFalse(PreviewZebras.highlights.marks(94))
        XCTAssertTrue(PreviewZebras.shadows.marks(5))
        XCTAssertFalse(PreviewZebras.shadows.marks(6))
    }
}
