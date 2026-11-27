import Foundation

/// State for a single UVC control — current value, range, and capabilities.
struct ControlState: Sendable {
    var currentValue: Int = 0
    var minimum: Int = 0
    var maximum: Int = 1
    var resolution: Int = 1
    var defaultValue: Int = 0
    var hasDefault = false
    var isSupported: Bool = false
    var isCurrentValueKnown = false
    var isAutoSupported: Bool = false
    var isAutoEnabled: Bool = false
    var error: String?

    func supportedValue(near value: Int) -> Int {
        let step = max(1, resolution)
        let clamped = min(maximum, max(minimum, value))
        let lastStep = (maximum - minimum) / step
        let nearestStep = (clamped - minimum + step / 2) / step
        return minimum + min(lastStep, nearestStep) * step
    }
}
