@preconcurrency import AVFoundation
import CoreVideo
import Foundation
import os

/// Collects only sharpness scores from new frames in the selected part of the local preview.
final class OpalFocusSearch: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let log = Logger(subsystem: "com.lunaroja.camerabench", category: "opal-focus")
    let output = AVCaptureVideoDataOutput()
    private let sampleQueue = DispatchQueue(label: "com.lunaroja.cameracomposer.focus.frames")
    private let condition = NSCondition()
    private let point: CGPoint
    private var scores: [Double] = []
    private var readyAt: TimeInterval?
    private var cancelled = false

    init(point: CGPoint) {
        self.point = point
        super.init()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: sampleQueue)
    }

    var isCancelled: Bool { condition.withLock { cancelled } }

    func cancel() {
        condition.withLock {
            cancelled = true
            condition.broadcast()
        }
    }

    /// Called on the UVC queue after a lens write has been read back. Allow it to settle,
    /// and wait for three new scores to limit the influence of any single frame.
    func measure() -> Double? {
        condition.lock()
        defer {
            readyAt = nil
            condition.unlock()
        }
        guard !cancelled else { return nil }
        scores.removeAll(keepingCapacity: true)
        readyAt = ProcessInfo.processInfo.systemUptime + 0.14
        let deadline = Date().addingTimeInterval(0.8)
        while !cancelled && scores.count < 3 && condition.wait(until: deadline) {}
        guard !cancelled, scores.count == 3 else { return nil }
        return scores.sorted()[1]
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        condition.withLock {
            guard !cancelled, let readyAt, ProcessInfo.processInfo.systemUptime >= readyAt,
                  scores.count < 3, let image = CMSampleBufferGetImageBuffer(sampleBuffer),
                  let score = Self.sharpness(image, around: point) else { return }
            scores.append(score)
            if scores.count == 3 { condition.signal() }
        }
    }

    /// Contrast of the luma edges, normalized by local brightness to reduce AE influence.
    private static func sharpness(_ image: CVPixelBuffer, around point: CGPoint) -> Double? {
        guard CVPixelBufferGetPlaneCount(image) > 0,
              CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(image, 0) else { return nil }
        let width = CVPixelBufferGetWidthOfPlane(image, 0)
        let height = CVPixelBufferGetHeightOfPlane(image, 0)
        guard width >= 64, height >= 64 else { return nil }
        let strideBytes = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
        let pixels = base.assumingMemoryBound(to: UInt8.self)
        let radius = max(8, height / 11)
        let centerX = Int(point.x * Double(width - 1))
        let centerY = Int(point.y * Double(height - 1))
        var contrast = 0.0
        var brightness = 0.0
        var count = 0.0
        for y in stride(from: max(2, centerY - radius), through: min(height - 3, centerY + radius), by: 3) {
            for x in stride(from: max(2, centerX - radius), through: min(width - 3, centerX + radius), by: 3) {
                let index = y * strideBytes + x
                let dx = Int(pixels[index + 2]) - Int(pixels[index - 2])
                let dy = Int(pixels[index + 2 * strideBytes]) - Int(pixels[index - 2 * strideBytes])
                contrast += Double(dx * dx + dy * dy)
                brightness += Double(pixels[index])
                count += 1
            }
        }
        let mean = max(32, brightness / count)
        return contrast / count / (mean * mean)
    }

    /// Uses the stock manual-focus control. Leave only the confirmed final position
    /// in place. Restore the initial lens position and auto mode on failure or cancel.
    func run(on device: UVCDevice, range: ControlState) -> Int? {
        guard !isCancelled, let wasAuto = try? device.getFocusAuto(timeout: 0.3) else {
            log.notice("Could not begin focus search or search cancelled")
            return nil
        }
        var startingPosition: Int?
        var didFinish = false
        defer {
            if !didFinish {
                if let startingPosition { try? device.setValue(startingPosition, for: .focusAbsolute, timeout: 0.3) }
                if wasAuto { try? device.setFocusAuto(true, timeout: 0.3) }
            }
        }
        if wasAuto { try? device.setFocusAuto(false, timeout: 0.3) }
        guard (try? device.getFocusAuto(timeout: 0.3)) == false,
              let baseline = try? device.getValue(for: .focusAbsolute, timeout: 0.3),
              (range.minimum...range.maximum).contains(baseline) else {
            log.notice("Could not read the starting manual lens position")
            return nil
        }
        startingPosition = baseline
        guard let baselineScore = measure() else {
            log.notice("Could not sample new preview frames")
            return nil
        }

        let coarseStep = max(range.resolution, (range.maximum - range.minimum) / 8)
        let fineStep = max(range.resolution, coarseStep / 4)
        var samples = [baseline: baselineScore]
        func measurePositions(_ positions: [Int]) -> Bool {
            for position in positions.map({ range.supportedValue(near: $0) }) where samples[position] == nil {
                guard !isCancelled else { return false }
                guard move(device, to: position) else {
                    log.info("Skipping unconfirmed lens position \(position, privacy: .private)")
                    continue
                }
                guard let score = measure() else {
                    log.notice("Preview frame sampling stopped during focus search")
                    return false
                }
                samples[position] = score
            }
            return true
        }

        let localStep = max(range.resolution, coarseStep / 2)
        let local = [-2, -1, 1, 2].map { range.supportedValue(near: baseline + $0 * localStep) }
        guard measurePositions(local) else { return nil }

        // Prefer a small change when the peak is bracketed around the saved position.
        let localPeak = samples.max(by: { $0.value < $1.value })
        let hasLocalPeak = localPeak.map { peak in
            guard let low = local.first, let high = local.last, (low..<high).contains(peak.key),
                  peak.key != low, let lowScore = samples[low], let highScore = samples[high] else { return false }
            return peak.value >= 0.0015 && peak.value > max(lowScore, highScore) * 1.07
        } ?? false
        if !hasLocalPeak {
            let coarse = Array(stride(from: range.minimum, through: range.maximum, by: coarseStep)) + [range.maximum]
            let nearFirst = coarse.sorted { abs($0 - baseline) < abs($1 - baseline) }
            guard measurePositions(nearFirst) else { return nil }
        }
        guard samples.count >= 3, let peak = samples.max(by: { $0.value < $1.value })?.key else { return nil }
        let low = max(range.minimum, peak - coarseStep)
        let high = min(range.maximum, peak + coarseStep)
        guard measurePositions(Array(stride(from: low, through: high, by: fineStep)) + [high]),
              let bestScore = samples.values.max(), bestScore >= 0.0015 else {
            log.notice("Focus search could not establish a usable contrast peak")
            return nil
        }

        // A broad peak may contain equivalent positions. Prefer the least lens motion.
        guard let best = samples.filter({ $0.value >= bestScore * 0.95 }).keys.min(by: {
            (abs($0 - baseline), $0) < (abs($1 - baseline), $1)
        }), !isCancelled, move(device, to: best), !isCancelled else { return nil }
        didFinish = true
        return best
    }

    private func move(_ device: UVCDevice, to position: Int) -> Bool {
        // Some UVC devices stall SET even when the position actually changed.
        try? device.setValue(position, for: .focusAbsolute, timeout: 0.3)
        for attempt in 0..<3 where !isCancelled {
            if attempt != 0 { Thread.sleep(forTimeInterval: 0.035) }
            if (try? device.getValue(for: .focusAbsolute, timeout: 0.3)) == position { return true }
        }
        return false
    }
}
