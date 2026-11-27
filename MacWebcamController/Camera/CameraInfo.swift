import Foundation

/// Information about a detected camera, combining AVFoundation metadata with the UVC device.
struct CameraInfo: Identifiable, Sendable, Equatable {
    static func == (lhs: CameraInfo, rhs: CameraInfo) -> Bool {
        lhs.id == rhs.id && lhs.uvcDevice === rhs.uvcDevice
    }
    func mightBeCamera(_ previous: PhysicalCameraIdentity?) -> Bool {
        guard let previous, let current = uvcDevice?.physicalIdentity else { return true }
        return current == previous
    }

    let id: String          // AVCaptureDevice.uniqueID (persistent key for UserDefaults)
    let name: String        // User-facing device name
    let modelID: String     // Model identifier (may contain vendor:product)
    let locationID: UInt32  // USB location ID for IOKit matching
    let vendorID: UInt16
    let productID: UInt16
    /// The associated UVC device, nil if no IOKit match was found.
    let uvcDevice: UVCDevice?

    var usbRevision: String? { uvcDevice?.usbRelease.flatMap(Self.formatUSBRevision) }

    var firmwareSupport: (title: String, url: URL)? {
        let destination: (String, String)
        if uvcDevice?.isStockOpalC1 == true {
            destination = ("Opal firmware support", "https://support.opalcamera.com/troubleshooting/8yMHf2r5pRgeudCv7Tieh8/firmware-update-issues--how-to-manually-flash-firmware/5LaRXFC1j37RTAx3gDZ3Xf")
        } else if (uvcDevice?.vendorID ?? vendorID, uvcDevice?.productID ?? productID) == (0x046d, 0x085b) {
            destination = ("Logitech C925e downloads", "https://support.logi.com/hc/en-us/articles/360024689294-Download-C925e")
        } else if name == "Studio Display Camera" {
            destination = ("Apple Studio Display firmware", "https://support.apple.com/en-gb/106345")
        } else {
            return nil
        }
        return URL(string: destination.1).map { (destination.0, $0) }
    }

    static func formatUSBRevision(_ value: UInt16) -> String? {
        let digits = [12, 8, 4, 0].map { Int((value >> $0) & 0xf) }
        guard value != 0, digits.allSatisfy({ $0 <= 9 }) else { return nil }
        return "\(digits[0] * 10 + digits[1]).\(digits[2])\(digits[3])"
    }
}
