@preconcurrency import AVFoundation
import CoreVideo
import Foundation

/// A small, ephemeral luma sample for the local view.
struct PreviewExposureFrame: Sendable {
    let columns: Int
    let rows: Int
    let aspectRatio: CGFloat
    let levels: [UInt8]
    let histogram: [Int]
    let mean: Int
    let shadowPercent: Int
    let highlightPercent: Int

    static let shadow: UInt8 = 5
    static let highlight: UInt8 = 95

    init(columns: Int, rows: Int, aspectRatio: CGFloat, levels: [UInt8]) {
        self.columns = columns
        self.rows = rows
        self.aspectRatio = aspectRatio
        self.levels = levels
        var bins = [Int](repeating: 0, count: 32)
        var sum = 0
        var shadows = 0
        var highlights = 0
        for level in levels {
            bins[min(bins.count - 1, Int(level) * bins.count / 101)] += 1
            sum += Int(level)
            if level <= Self.shadow { shadows += 1 }
            if level >= Self.highlight { highlights += 1 }
        }
        let total = max(1, levels.count)
        histogram = bins
        mean = (sum + total / 2) / total
        shadowPercent = (shadows * 100 + total / 2) / total
        highlightPercent = (highlights * 100 + total / 2) / total
    }

    static func brightness(_ luma: UInt8, videoRange: Bool) -> UInt8 {
        let black = videoRange ? 16 : 0
        let span = videoRange ? 219 : 255
        let normalized = (100 * (Int(luma) - black) + span / 2) / span
        return UInt8(clamping: min(100, max(0, normalized)))
    }
}

final class PreviewExposureSampler: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let output = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "com.lunaroja.cameracomposer.preview.exposure")
    private let publish: @Sendable (PreviewExposureFrame) -> Void
    private var nextAnalysis: TimeInterval = 0

    init(publish: @escaping @Sendable (PreviewExposureFrame) -> Void) {
        self.publish = publish
        super.init()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
    }

    /// Call after attaching the output so the types reflect the actual input.
    func choosePixelFormat() -> Bool {
        let formats = output.availableVideoPixelFormatTypes
        guard let format = [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
            .first(where: { formats.contains($0) }) else { return false }
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: format]
        return true
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= nextAnalysis, let image = buffer.imageBuffer else { return }
        nextAnalysis = now + 0.12
        guard CVPixelBufferGetPlaneCount(image) > 0 else { return }
        let format = CVPixelBufferGetPixelFormatType(image)
        let videoRange = format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        guard videoRange || format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
              CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(image, 0) else { return }
        let width = CVPixelBufferGetWidthOfPlane(image, 0)
        let height = CVPixelBufferGetHeightOfPlane(image, 0)
        let byteStride = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
        guard width > 0, height > 0, byteStride >= width else { return }
        let pixels = base.assumingMemoryBound(to: UInt8.self)
        let columns = min(80, width)
        let rows = min(60, height)
        var levels = [UInt8]()
        levels.reserveCapacity(columns * rows)
        for row in 0..<rows {
            let offset = ((2 * row + 1) * height / (2 * rows)) * byteStride
            for column in 0..<columns {
                let x = (2 * column + 1) * width / (2 * columns)
                levels.append(PreviewExposureFrame.brightness(pixels[offset + x], videoRange: videoRange))
            }
        }
        publish(PreviewExposureFrame(columns: columns, rows: rows,
                                     aspectRatio: CGFloat(width) / CGFloat(height), levels: levels))
    }
}
