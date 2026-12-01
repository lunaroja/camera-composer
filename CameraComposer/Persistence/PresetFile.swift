import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A preset file contains portable adjustments. Device identity and local images
/// are kept out of the file, and import gives the preset a new identity.
struct PresetFile: Codable {
    private static let currentVersion = 1
    static let maximumBytes = 16 * 1024
    static let maximumNameLength = 120

    private let version: Int
    private let name: String
    private let values: [String: Int]
    private let autoExposureEnabled: Bool?
    private let whiteBalanceAutoEnabled: Bool?
    private let focusAutoEnabled: Bool?
    private let exposureMode: Int?

    init(_ preset: CameraPreset) {
        version = Self.currentVersion
        name = preset.name
        values = preset.values
        autoExposureEnabled = preset.autoExposureEnabled
        whiteBalanceAutoEnabled = preset.whiteBalanceAutoEnabled
        focusAutoEnabled = preset.focusAutoEnabled
        exposureMode = preset.exposureMode
    }

    static func decode(_ data: Data) throws -> CameraPreset {
        guard data.count <= maximumBytes else { throw ValidationError.tooLarge }
        let file = try JSONDecoder().decode(Self.self, from: data)
        guard file.version == currentVersion else { throw ValidationError.unsupportedVersion }
        let name = file.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= maximumNameLength,
              name.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
              file.values.allSatisfy({ key, value in
                  guard let control = UVCControl(rawValue: key) else { return false }
                  let bits = 8 * control.dataLength
                  let limits = control.isSigned ? -(1 << (bits - 1))...((1 << (bits - 1)) - 1) : 0...((1 << bits) - 1)
                  return limits.contains(value)
              }),
              file.exposureMode.map({ [1, 2, 4, 8].contains($0) }) ?? true else { throw ValidationError.invalidSettings }
        let preset = CameraPreset(name: name, values: file.values,
                                  autoExposureEnabled: file.autoExposureEnabled,
                                  whiteBalanceAutoEnabled: file.whiteBalanceAutoEnabled,
                                  focusAutoEnabled: file.focusAutoEnabled, exposureMode: file.exposureMode)
        guard preset.hasAdjustments else { throw ValidationError.invalidSettings }
        return preset
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        _ = try Self.decode(data)
        return data
    }

    static func read(_ url: URL, maximumBytes: Int) throws -> Data {
        let hasScope = url.startAccessingSecurityScopedResource()
        defer { if hasScope { url.stopAccessingSecurityScopedResource() } }
        guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
            throw ValidationError.invalidSettings
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: maximumBytes + 1) ?? Data()
        guard data.count <= maximumBytes else { throw ValidationError.tooLarge }
        return data
    }

    static func thumbnail(from url: URL) throws -> Data {
        let data = try read(url, maximumBytes: 8 * 1024 * 1024)
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options), CGImageSourceGetCount(source) == 1,
              let type = CGImageSourceGetType(source) as String?, [UTType.png.identifier, UTType.jpeg.identifier].contains(type),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...4096).contains(width),
              let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...4096).contains(height),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 128,
                kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary) else { throw ValidationError.unsupportedImage }

        let result = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(result, UTType.png.identifier as CFString, 1, nil) else {
            throw ValidationError.unsupportedImage
        }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { throw ValidationError.unsupportedImage }
        return result as Data
    }

    enum ValidationError: LocalizedError {
        case tooLarge, unsupportedVersion, invalidSettings, unsupportedImage

        var errorDescription: String? {
            switch self {
            case .tooLarge: "This file is too large."
            case .unsupportedVersion: "This preset uses a version Camera Composer doesn’t support."
            case .invalidSettings: "This file doesn’t contain valid camera settings."
            case .unsupportedImage: "Choose a PNG or JPEG image no larger than 4096 pixels on either side."
            }
        }
    }
}
