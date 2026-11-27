import Foundation

// MARK: - Camera Preset

struct CameraPreset: Codable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var values: [String: Int]  // UVCControl.rawValue → Int
    var autoExposureEnabled: Bool?
    var whiteBalanceAutoEnabled: Bool?
    var focusAutoEnabled: Bool?
    var exposureMode: Int?
    var starter: LightingPreset?
    var thumbnailData: Data?

    init(name: String, values: [String: Int],
         autoExposureEnabled: Bool? = nil,
         whiteBalanceAutoEnabled: Bool? = nil,
         focusAutoEnabled: Bool? = nil,
         exposureMode: Int? = nil, starter: LightingPreset? = nil) {
        self.id = UUID()
        self.name = name
        self.values = values
        self.autoExposureEnabled = autoExposureEnabled
        self.whiteBalanceAutoEnabled = whiteBalanceAutoEnabled
        self.focusAutoEnabled = focusAutoEnabled
        self.exposureMode = exposureMode
        self.starter = starter
    }

    static func unusedName(_ preferred: String, existing: [String]) -> String {
        let taken = Set(existing.map { $0.folding(options: .caseInsensitive, locale: .current) })
        let base = String(preferred.prefix(PresetFile.maximumNameLength))
        var candidate = base
        var suffix = 2
        while taken.contains(candidate.folding(options: .caseInsensitive, locale: .current)) {
            let ending = " \(suffix)"
            candidate = String(base.prefix(PresetFile.maximumNameLength - ending.count)) + ending
            suffix += 1
        }
        return candidate
    }

    var hasAdjustments: Bool {
        !values.isEmpty || autoExposureEnabled != nil || exposureMode != nil
            || whiteBalanceAutoEnabled != nil || focusAutoEnabled != nil
    }
}

// MARK: - Lighting Presets

enum LightingPreset: String, Codable, CaseIterable, Sendable {
    case daylight = "Daylight"
    case warmIndoor = "Warm Indoor"
    case backlit = "Backlit"

    var editableControls: Set<UVCControl> {
        switch self {
        case .daylight, .warmIndoor: [.whiteBalanceTemperature]
        case .backlit: [.brightness]
        }
    }

    func makePreset(controls: [UVCControl: ControlState], hasAutoWhiteBalance: Bool) -> CameraPreset? {
        let control: UVCControl = self == .backlit ? .brightness : .whiteBalanceTemperature
        guard let state = controls[control], state.isSupported, self != .backlit || state.hasDefault else { return nil }
        let target: Int
        switch self {
        case .daylight: target = 5600
        case .warmIndoor: target = 3200
        case .backlit: target = state.defaultValue + max(state.resolution, (state.maximum - state.minimum) / 8)
        }
        let value = state.supportedValue(near: target)
        guard self != .backlit || value > state.defaultValue else { return nil }
        return CameraPreset(
            name: rawValue, values: [control.rawValue: value],
            whiteBalanceAutoEnabled: control == .whiteBalanceTemperature && hasAutoWhiteBalance ? false : nil,
            starter: self
        )
    }
}

// MARK: - Settings Persistence

/// Saves and restores per-camera UVC control values using UserDefaults.
/// Key format: "camera.<uniqueID>.<control.rawValue>"
struct CameraSelection: Codable, Equatable {
    let id: String
    let name: String
    let hardware: PhysicalCameraIdentity?
}

struct SettingsPersistence {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func saveSelection(_ selection: CameraSelection) {
        if let data = try? JSONEncoder().encode(selection) {
            defaults.set(data, forKey: "selectedCamera")
        }
    }

    func loadSelection() -> CameraSelection? {
        guard let data = defaults.data(forKey: "selectedCamera") else { return nil }
        return try? JSONDecoder().decode(CameraSelection.self, from: data)
    }

    private func key(for control: UVCControl, cameraID: String) -> String {
        "camera.\(cameraID).\(control.rawValue)"
    }

    func save(value: Int, for control: UVCControl, cameraID: String) {
        defaults.set(value, forKey: key(for: control, cameraID: cameraID))
    }

    func load(for control: UVCControl, cameraID: String) -> Int? {
        let k = key(for: control, cameraID: cameraID)
        guard defaults.object(forKey: k) != nil else { return nil }
        return defaults.integer(forKey: k)
    }

    func saveAll(controls: [UVCControl: Int], cameraID: String) {
        for (control, value) in controls {
            save(value: value, for: control, cameraID: cameraID)
        }
    }

    func saveExposureMode(_ mode: Int, cameraID: String) {
        defaults.set(mode, forKey: "camera.\(cameraID).exposureMode")
    }

    func loadExposureMode(cameraID: String) -> Int? {
        defaults.object(forKey: "camera.\(cameraID).exposureMode") as? Int
    }

    func saveWhiteBalanceAuto(_ enabled: Bool, cameraID: String) {
        defaults.set(enabled, forKey: "camera.\(cameraID).whiteBalanceAutoEnabled")
    }

    func loadWhiteBalanceAuto(cameraID: String) -> Bool? {
        defaults.object(forKey: "camera.\(cameraID).whiteBalanceAutoEnabled") as? Bool
    }

    func saveFocusAuto(_ enabled: Bool, cameraID: String) {
        defaults.set(enabled, forKey: "camera.\(cameraID).focusAutoEnabled")
    }

    func loadFocusAuto(cameraID: String) -> Bool? {
        defaults.object(forKey: "camera.\(cameraID).focusAutoEnabled") as? Bool
    }

    func loadAll(cameraID: String) -> [UVCControl: Int] {
        var result: [UVCControl: Int] = [:]
        for control in UVCControl.allCases {
            if let value = load(for: control, cameraID: cameraID) {
                result[control] = value
            }
        }
        return result
    }

    func clearAll(cameraID: String) {
        for control in UVCControl.allCases {
            defaults.removeObject(forKey: key(for: control, cameraID: cameraID))
        }
    }

    /// Copies persisted values and presets when the same camera reconnects with a
    /// different AVFoundation ID, for example after moving it to another USB port.
    /// The source data is retained so reconnecting on the original port also works.
    func migrateCameraData(from oldCameraID: String, to newCameraID: String) {
        guard !oldCameraID.isEmpty,
              !newCameraID.isEmpty,
              oldCameraID != newCameraID else { return }

        for control in UVCControl.allCases {
            guard load(for: control, cameraID: newCameraID) == nil,
                  let value = load(for: control, cameraID: oldCameraID) else { continue }
            save(value: value, for: control, cameraID: newCameraID)
        }

        if let mode = loadExposureMode(cameraID: oldCameraID), loadExposureMode(cameraID: newCameraID) == nil {
            saveExposureMode(mode, cameraID: newCameraID)
        }
        if let whiteBalance = loadWhiteBalanceAuto(cameraID: oldCameraID),
           loadWhiteBalanceAuto(cameraID: newCameraID) == nil {
            saveWhiteBalanceAuto(whiteBalance, cameraID: newCameraID)
        }

        if let focusAuto = loadFocusAuto(cameraID: oldCameraID), loadFocusAuto(cameraID: newCameraID) == nil {
            saveFocusAuto(focusAuto, cameraID: newCameraID)
        }

        if defaults.object(forKey: presetsKey(for: newCameraID)) == nil,
           let data = defaults.data(forKey: presetsKey(for: oldCameraID)) {
            defaults.set(data, forKey: presetsKey(for: newCameraID))
        }
        if defaults.bool(forKey: startersKey(for: oldCameraID)) {
            defaults.set(true, forKey: startersKey(for: newCameraID))
        }
        if loadPreviousSetup(cameraID: newCameraID) == nil,
           let previous = loadPreviousSetup(cameraID: oldCameraID) {
            savePreviousSetup(previous, cameraID: newCameraID)
        }
    }

    // MARK: - Named Presets

    private func presetsKey(for cameraID: String) -> String { "presets.\(cameraID)" }

    private func startersKey(for cameraID: String) -> String { "lightingPresetsSeeded.\(cameraID)" }

    func addLightingPresets(_ starters: [CameraPreset], cameraID: String) -> [CameraPreset] {
        let existing = loadPresets(cameraID: cameraID)
        guard !starters.isEmpty, !defaults.bool(forKey: startersKey(for: cameraID)) else { return existing }
        let combined = starters + existing
        savePresets(combined, cameraID: cameraID)
        defaults.set(true, forKey: startersKey(for: cameraID))
        return combined
    }

    func loadPreviousSetup(cameraID: String) -> CameraPreset? {
        guard let data = defaults.data(forKey: "previousSetup.\(cameraID)") else { return nil }
        return try? JSONDecoder().decode(CameraPreset.self, from: data)
    }

    func savePreviousSetup(_ previous: CameraPreset?, cameraID: String) {
        let data = previous.flatMap { try? JSONEncoder().encode($0) }
        defaults.set(data, forKey: "previousSetup.\(cameraID)")
    }

    func loadPresets(cameraID: String) -> [CameraPreset] {
        guard let data = defaults.data(forKey: presetsKey(for: cameraID)),
              let presets = try? JSONDecoder().decode([CameraPreset].self, from: data)
        else { return [] }
        return presets
    }

    func savePresets(_ presets: [CameraPreset], cameraID: String) {
        guard let data = try? JSONEncoder().encode(presets) else { return }
        defaults.set(data, forKey: presetsKey(for: cameraID))
    }
}
