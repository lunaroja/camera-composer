import CoreAudio
import Foundation

/// The USB audio endpoint of the selected stock C1. This never acquires an audio stream.
enum OpalMicrophone {
    struct State: Sendable {
        var muted: Bool?
        var level: Int?
    }

    enum Change: Sendable {
        case mute(Bool)
        case level(Int)
    }

    private static let queue = DispatchQueue(label: "com.lunaroja.cameracomposer.microphone")

    static func read(serial: String) async -> State? {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: device(serial: serial).map(read(from:)))
            }
        }
    }

    static func apply(_ change: Change, serial: String) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                guard let id = device(serial: serial) else {
                    continuation.resume(returning: false)
                    return
                }
                switch change {
                case .mute(let muted):
                    continuation.resume(returning: set(UInt32(muted ? 1 : 0), kAudioDevicePropertyMute, on: id))
                case .level(let level):
                    continuation.resume(returning: set(Float32(level) / 100, kAudioDevicePropertyVolumeScalar, on: id))
                }
            }
        }
    }

    private static func device(serial: String) -> AudioDeviceID? {
        var address = global(kAudioHardwarePropertyDevices)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        let stride = UInt32(MemoryLayout<AudioDeviceID>.stride)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr,
              size > 0, size.isMultiple(of: stride) else { return nil }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size / stride))
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return nil }

        let matches = ids.prefix(Int(size / stride)).filter { id in
            guard get(id, global(kAudioDevicePropertyTransportType), UInt32(0)) == kAudioDeviceTransportTypeUSB,
                  string(id, kAudioObjectPropertyName) == "Opal C1 Audio Mic",
                  let uid = string(id, kAudioDevicePropertyDeviceUID) else { return false }
            // Apple TN3190. Use the serial field, with no fallback to a name or default input.
            let parts = uid.split(separator: ":", omittingEmptySubsequences: false)
            return parts.count == 5 && parts[0] == "AppleUSBAudioEngine" && parts[3] == serial
        }
        return matches.count == 1 ? matches[0] : nil
    }

    private static func read(from id: AudioDeviceID) -> State {
        let muted = isWritable(kAudioDevicePropertyMute, on: id)
            ? get(id, input(kAudioDevicePropertyMute), UInt32(0)).map { $0 != 0 } : nil
        let level = isWritable(kAudioDevicePropertyVolumeScalar, on: id)
            ? get(id, input(kAudioDevicePropertyVolumeScalar), Float32(0)).flatMap { value in
                (0...1).contains(value) ? Int((value * 100).rounded()) : nil
            } : nil
        return State(muted: muted, level: level)
    }

    private static func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        let result = get(id, global(selector), nil as Unmanaged<CFString>?) ?? nil
        return result?.takeRetainedValue() as String?
    }

    private static func get<T>(_ id: AudioDeviceID, _ property: AudioObjectPropertyAddress, _ initial: T) -> T? {
        var address = property
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0)
        }
        return status == noErr && size == MemoryLayout<T>.size ? value : nil
    }

    private static func set<T>(_ value: T, _ selector: AudioObjectPropertySelector, on id: AudioDeviceID) -> Bool {
        guard isWritable(selector, on: id) else { return false }
        var address = input(selector)
        return withUnsafePointer(to: value) {
            AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<T>.size), $0) == noErr
        }
    }

    private static func isWritable(_ selector: AudioObjectPropertySelector, on id: AudioDeviceID) -> Bool {
        var address = input(selector)
        var writable = DarwinBoolean(false)
        return AudioObjectHasProperty(id, &address)
            && AudioObjectIsPropertySettable(id, &address, &writable) == noErr && writable.boolValue
    }

    private static func input(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeInput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func global(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }
}
