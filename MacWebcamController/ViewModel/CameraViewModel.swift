import Foundation
import Observation

/// Bridges UVC camera hardware state to SwiftUI.
/// All IOKit I/O is dispatched on a dedicated serial queue; UI state is updated on the main actor.
@Observable
@MainActor
final class CameraViewModel {
    var selectedCamera: CameraInfo?
    var selectedCameraID: String?
    var showingSettings: Bool = false
    private(set) var lastSelectedCameraID: String?
    private(set) var lastSelectedCameraName: String?
    private(set) var lastSelectedHardware: PhysicalCameraIdentity?
    private var focusRestoreFailed = false
    private var waitingForVideoDiscovery = false
    private var selectionGeneration = UUID()
    private(set) var isPreparingPreview = false

    var previewCameraID: String? {
        isPreparingPreview ? nil : selectedCamera?.id
    }

    var connectionSummary: String {
        guard selectedCamera != nil else {
            if waitingForVideoDiscovery { return "Detected over USB · Waiting for macOS video" }
            return lastSelectedCameraName.map { "Waiting for \($0) to reconnect" } ?? "No camera selected"
        }
        if isLoading { return "Reading camera controls" }
        if focusRestoreFailed { return "Connected · Could not restore saved focus" }
        guard hasSupportedControls else { return "Camera detected · Hardware controls unavailable" }
        if !focusAutoEnabled, let focus = controls[.focusAbsolute], focus.isSupported {
            return "Connected · Manual focus \(focus.currentValue)"
        }
        return "Connected · Hardware controls ready"
    }
    var controls: [UVCControl: ControlState] = [:]
    var errorMessage: String?
    var isLoading: Bool = false

    var hasSupportedControls: Bool {
        controls.values.contains { $0.isSupported }
    }

    // Auto-mode state
    var autoExposureEnabled: Bool = false
    var autoExposureSupported: Bool = false
    var whiteBalanceAutoEnabled: Bool = false
    var whiteBalanceAutoSupported: Bool = false
    var focusAutoEnabled: Bool = false
    var focusAutoSupported: Bool = false

    // Presets
    var presets: [CameraPreset] = []

    private let ioQueue = DispatchQueue(label: "com.macwebcamcontroller.uvc", qos: .userInitiated)

    init() {
        let previous = SettingsPersistence().loadSelection()
        lastSelectedCameraID = previous?.id
        lastSelectedCameraName = previous?.name
        lastSelectedHardware = previous?.hardware
        resetControls()
    }

    func updateDiscoveredCameras(_ cameras: [CameraInfo], usbNames: Set<String>,
                                 physicalIdentities: Set<PhysicalCameraIdentity>) {
        if let selectedCamera {
            if let current = cameras.first(where: { $0.id == selectedCamera.id && $0.mightBeCamera(lastSelectedHardware) }) {
                if current != selectedCamera { selectCamera(current) }
                return
            }
            selectCamera(nil)
        }

        if let hardware = lastSelectedHardware {
            waitingForVideoDiscovery = physicalIdentities.contains(hardware)
        } else {
            waitingForVideoDiscovery = lastSelectedCameraName.map { usbNames.contains($0) } ?? false
        }

        guard let previousID = lastSelectedCameraID else { return }
        if let current = cameras.first(where: { $0.id == previousID && $0.mightBeCamera(lastSelectedHardware) }) {
            selectCamera(current)
            return
        }

        guard let previousDevice = lastSelectedHardware else { return }
        let matches = cameras.filter { $0.uvcDevice?.physicalIdentity == previousDevice }
        guard matches.count == 1, let current = matches.first else { return }
        SettingsPersistence().migrateCameraData(from: previousID, to: current.id)
        selectCamera(current)
    }

    // MARK: - Camera Selection

    func selectCamera(_ camera: CameraInfo?) {
        if let camera {
            if camera.id != lastSelectedCameraID || camera.uvcDevice?.physicalIdentity != nil {
                lastSelectedHardware = camera.uvcDevice?.physicalIdentity
            }
            lastSelectedCameraID = camera.id
            lastSelectedCameraName = camera.name
            SettingsPersistence().saveSelection(
                CameraSelection(id: camera.id, name: camera.name, hardware: lastSelectedHardware)
            )
        }
        selectionGeneration = UUID()
        selectedCamera = camera
        selectedCameraID = camera?.id
        isPreparingPreview = camera != nil
        errorMessage = camera == nil ? lastSelectedCameraName.map { "Waiting for \($0) to reconnect." } : nil
        resetControls()
        isLoading = false
        focusRestoreFailed = false
        autoExposureEnabled = false
        autoExposureSupported = false
        whiteBalanceAutoEnabled = false
        whiteBalanceAutoSupported = false
        focusAutoEnabled = false
        focusAutoSupported = false

        presets = SettingsPersistence().loadPresets(cameraID: camera?.id ?? "")

        guard let camera else { return }
        let generation = selectionGeneration
        guard let device = camera.uvcDevice else {
            settlePreview(for: generation)
            return
        }

        print("[ViewModel] selectCamera: '\(camera.name)' PU:\(device.processingUnitID) CT:\(device.cameraTerminalID) puControls:0x\(String(device.supportedPUControls, radix: 16)) ctControls:0x\(String(device.supportedCTControls, radix: 16))")
        isLoading = true
        let cameraID = camera.id
        ioQueue.async { [weak self] in
            guard let self else { return }
            self.loadControls(from: device, cameraID: cameraID, generation: generation)
        }
    }

    private func settlePreview(for generation: UUID) {
        // A hub can publish a camera before its connection is stable. Restart the
        // wait after each selection and keep capture closed until restoration runs.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1_500))
            guard let self, self.selectionGeneration == generation else { return }
            self.isPreparingPreview = false
        }
    }

    // MARK: - Control Loading

    private func resetControls() {
        controls = Dictionary(uniqueKeysWithValues:
            UVCControl.allCases.map { ($0, ControlState()) }
        )
    }

    /// Reads all control values and ranges from the UVC device (runs on ioQueue).
    nonisolated private func loadControls(
        from device: UVCDevice,
        cameraID: String,
        generation: UUID,
        retryCount: Int = 0
    ) {
        var updated: [UVCControl: ControlState] = [:]

        for control in UVCControl.allCases {
            var state = ControlState()
            state.isSupported = device.isSupported(control)

            guard state.isSupported else {
                updated[control] = state
                continue
            }

            // Try to get minimum first — if this fails the control is truly unsupported.
            let minimum: Int
            do {
                minimum = try device.getValue(for: control, request: .getMinimum)
            } catch {
                state.isSupported = false
                print("[UVC] \(control.displayName) not supported (GET_MIN failed): \(error)")
                updated[control] = state
                continue
            }

            // GET_MAX, GET_RES, GET_DEF — use fallbacks if individual requests fail.
            let maximum      = (try? device.getValue(for: control, request: .getMaximum)) ?? minimum + 100
            let resolution   = (try? device.getValue(for: control, request: .getResolution)) ?? 1
            let defaultValue = (try? device.getValue(for: control, request: .getDefault)) ?? ((minimum + maximum) / 2)
            let current      = (try? device.getValue(for: control)) ?? defaultValue

            // Degenerate range means the camera responded but doesn't actually
            // support adjusting this control (e.g. Sony ZV-E10 returns 6/6).
            if maximum <= minimum {
                state.isSupported = false
                print("[UVC] \(control.displayName) degenerate range [\(minimum)…\(maximum)], marking unsupported")
                updated[control] = state
                continue
            }

            state.minimum      = minimum
            state.maximum      = maximum
            state.resolution   = max(1, resolution)
            state.defaultValue = defaultValue
            state.currentValue = current

            print("[UVC] \(control.displayName): min=\(minimum) max=\(maximum) cur=\(current)")
            updated[control] = state
        }

        // Apply any saved settings on top
        let persistence = SettingsPersistence()
        let saved = persistence.loadAll(cameraID: cameraID)
        let savedFocusAuto = persistence.loadFocusAuto(cameraID: cameraID)

        // Restore auto modes first so the device accepts saved manual values.
        let aeSupported = device.isAutoExposureSupported
        let savedExposureMode = persistence.loadExposureMode(cameraID: cameraID)
        var exposureMode: Int?
        if aeSupported {
            exposureMode = try? device.getAutoExposureMode()
            if let savedExposureMode, exposureMode != savedExposureMode {
                try? device.setAutoExposureMode(savedExposureMode)
                exposureMode = try? device.getAutoExposureMode()
            }
        }
        let aeEnabled = exposureMode.map { $0 != 1 } ?? false

        let wbAutoSupported = device.isWhiteBalanceAutoSupported
        let savedWhiteBalance = persistence.loadWhiteBalanceAuto(cameraID: cameraID)
        var whiteBalanceAuto: Bool?
        if wbAutoSupported {
            whiteBalanceAuto = try? device.getWhiteBalanceAuto()
            if let savedWhiteBalance, whiteBalanceAuto != savedWhiteBalance {
                try? device.setWhiteBalanceAuto(savedWhiteBalance)
                whiteBalanceAuto = try? device.getWhiteBalanceAuto()
            }
        }
        let wbAutoEnabled = whiteBalanceAuto ?? false

        for (control, savedValue) in saved where control != .focusAbsolute {
            guard !control.isManagedAutomatically(autoExposure: aeEnabled,
                                                     autoWhiteBalance: wbAutoEnabled,
                                                     autoFocus: false) else { continue }
            if var state = updated[control], state.isSupported {
                let clamped = max(state.minimum, min(state.maximum, savedValue))
                if clamped != state.currentValue {
                    do {
                        try device.setValue(clamped, for: control)
                        state.currentValue = clamped
                        updated[control] = state
                    } catch {
                        print("[UVC] Could not restore \(control.displayName): \(error)")
                    }
                }
            }
        }

        // Focus Auto is D17 in the Camera Terminal descriptor. Some cameras omit
        // that capability bit even though selector 0x08 works, so also probe the
        // control directly before deciding whether to show the Auto Focus toggle.
        let focusAutoAdvertised = device.isFocusAutoSupported
        var focusAutoValue = try? device.getFocusAuto()
        let focusAutoSupported = focusAutoAdvertised || focusAutoValue != nil
        var focusRestoreFailed = false
        if let savedFocusAuto, focusAutoSupported, focusAutoValue != savedFocusAuto {
            do {
                try device.setFocusAuto(savedFocusAuto)
                focusAutoValue = try device.getFocusAuto()
                focusRestoreFailed = focusAutoValue != savedFocusAuto
            } catch {
                focusRestoreFailed = true
            }
        }
        if let savedFocus = saved[.focusAbsolute],
           focusAutoValue == false || !focusAutoSupported {
            if var state = updated[.focusAbsolute], state.isSupported {
                let target = min(state.maximum, max(state.minimum, savedFocus))
                // Re-read after restoring the mode; some cameras change position when
                // auto is disabled. Confirm the value even if it already seems correct.
                do {
                    if try device.getValue(for: .focusAbsolute) != target {
                        try device.setValue(target, for: .focusAbsolute)
                    }
                    state.currentValue = try device.getValue(for: .focusAbsolute)
                    updated[.focusAbsolute] = state
                    focusRestoreFailed = focusRestoreFailed || state.currentValue != target
                } catch {
                    focusRestoreFailed = true
                }
            } else {
                focusRestoreFailed = true
            }
        }
        let focusAutoEnabled = focusAutoValue ?? false
        let restoreFailed = focusRestoreFailed

        let finalControls = updated
        let anySupported = finalControls.values.contains { $0.isSupported }
        Task { @MainActor [weak self] in
            guard let self, self.selectionGeneration == generation else { return }
            self.focusRestoreFailed = restoreFailed
            self.controls = finalControls
            self.autoExposureSupported = aeSupported
            self.autoExposureEnabled = aeEnabled
            self.whiteBalanceAutoSupported = wbAutoSupported
            self.whiteBalanceAutoEnabled = wbAutoEnabled
            self.focusAutoSupported = focusAutoSupported
            self.focusAutoEnabled = focusAutoEnabled
            // Video discovery can precede a usable control interface. Retry transient
            // probe and focus errors while preview is still suspended.
            if (!anySupported || restoreFailed), retryCount < 1 {
                try? await Task.sleep(for: .milliseconds(1_500))
                guard self.selectionGeneration == generation else { return }
                self.ioQueue.async { [weak self] in
                    self?.loadControls(
                        from: device,
                        cameraID: cameraID,
                        generation: generation,
                        retryCount: retryCount + 1
                    )
                }
            } else {
                self.isLoading = false
                self.settlePreview(for: generation)
            }
        }
    }

    // MARK: - Setting Values

    func setValue(_ value: Int, for control: UVCControl) {
        guard let camera = selectedCamera, let device = camera.uvcDevice else { return }

        // Optimistic UI update
        controls[control]?.currentValue = value

        // Capture Sendable values before crossing actor boundary
        let cameraID = camera.id
        ioQueue.async { [weak self] in
            do {
                try device.setValue(value, for: control)
                print("[UVC] SET_CUR \(control.displayName) = \(value) OK")
                let actual = control == .focusAbsolute ? try device.getValue(for: control) : value
                let persistence = SettingsPersistence()
                if actual == value {
                    persistence.save(value: actual, for: control, cameraID: cameraID)
                    if control == .focusAbsolute, (try? device.getFocusAuto()) == false {
                        persistence.saveFocusAuto(false, cameraID: cameraID)
                    }
                }
                Task { @MainActor [weak self] in
                    guard let self, self.selectedCamera?.uvcDevice === device,
                          self.controls[control]?.currentValue == value else { return }
                    self.controls[control]?.currentValue = actual
                    self.controls[control]?.error = actual == value ? nil : "The camera reported a different value."
                    if control == .focusAbsolute { self.focusRestoreFailed = actual != value }
                }
            } catch {
                print("[UVC] SET_CUR \(control.displayName) = \(value) FAILED: \(error)")

                // When a control rejects SET_CUR, re-check whether its auto mode is actually
                // on — some camera firmware reports auto disabled via GET_CUR but still locks
                // the control. Detecting this lets us self-correct the toggle state and show
                // a clear message instead of a raw USB error.
                var autoLocked = false
                switch control {
                case .whiteBalanceTemperature:
                    if let isAuto = try? device.getWhiteBalanceAuto(), isAuto {
                        autoLocked = true
                        Task { @MainActor [weak self] in
                            guard let self, self.selectedCamera?.id == cameraID else { return }
                            self.whiteBalanceAutoEnabled = true
                        }
                    }
                case .exposureAbsolute:
                    if let mode = try? device.getAutoExposureMode(), mode != 1 {
                        autoLocked = true
                        Task { @MainActor [weak self] in
                            guard let self, self.selectedCamera?.id == cameraID else { return }
                            self.autoExposureEnabled = true
                        }
                    }
                case .focusAbsolute:
                    if let isAuto = try? device.getFocusAuto(), isAuto {
                        autoLocked = true
                        Task { @MainActor [weak self] in
                            guard let self, self.selectedCamera?.id == cameraID else { return }
                            self.focusAutoSupported = true
                            self.focusAutoEnabled = true
                        }
                    }
                default:
                    break
                }

                // Revert optimistic update and show an appropriate error message
                let errorMessage = autoLocked
                    ? "Disable auto mode first to adjust manually."
                    : "Set failed: \(error.localizedDescription)"
                if let actualValue = try? device.getValue(for: control) {
                    if actualValue == value && !autoLocked {
                        // Camera applied the value despite the USB error (firmware quirk) — treat as success.
                        SettingsPersistence().save(value: value, for: control, cameraID: cameraID)
                        Task { @MainActor [weak self] in
                            guard let self, self.selectedCamera?.id == cameraID else { return }
                            self.controls[control]?.currentValue = actualValue
                            self.controls[control]?.error = nil
                        }
                    } else {
                        Task { @MainActor [weak self] in
                            guard let self, self.selectedCamera?.id == cameraID else { return }
                            self.controls[control]?.currentValue = actualValue
                            self.controls[control]?.error = errorMessage
                        }
                    }
                }
            }
        }
    }

    func setAutoExposure(_ enabled: Bool) {
        guard let camera = selectedCamera,
              let device = camera.uvcDevice,
              autoExposureSupported else { return }
        autoExposureEnabled = enabled
        let cameraID = camera.id

        ioQueue.async { [weak self] in
            do {
                // 1 = Manual, 8 = Aperture Priority (most cameras use this for "auto")
                try device.setAutoExposureMode(enabled ? 8 : 1)
                let mode = try device.getAutoExposureMode()
                let actual = mode != 1
                if actual == enabled {
                    SettingsPersistence().saveExposureMode(mode, cameraID: cameraID)
                }
                Task { @MainActor [weak self] in
                    guard let self, self.selectedCamera?.uvcDevice === device,
                          self.autoExposureEnabled == enabled else { return }
                    self.autoExposureEnabled = actual
                }
            } catch {
                print("[UVC] setAutoExposureMode failed: \(error)")
                Task { @MainActor [weak self] in
                    guard let self, self.selectedCamera?.uvcDevice === device,
                          self.autoExposureEnabled == enabled else { return }
                    self.autoExposureEnabled = !enabled
                }
            }
        }
    }

    func setWhiteBalanceAuto(_ enabled: Bool) {
        guard let camera = selectedCamera,
              let device = camera.uvcDevice,
              whiteBalanceAutoSupported else { return }
        whiteBalanceAutoEnabled = enabled
        let cameraID = camera.id

        ioQueue.async { [weak self] in
            do {
                try device.setWhiteBalanceAuto(enabled)
                let actual = try device.getWhiteBalanceAuto()
                if actual == enabled {
                    SettingsPersistence().saveWhiteBalanceAuto(actual, cameraID: cameraID)
                }
                Task { @MainActor [weak self] in
                    guard let self, self.selectedCamera?.uvcDevice === device,
                          self.whiteBalanceAutoEnabled == enabled else { return }
                    self.whiteBalanceAutoEnabled = actual
                }
            } catch {
                print("[UVC] setWhiteBalanceAuto failed: \(error)")
                Task { @MainActor [weak self] in
                    guard let self, self.selectedCamera?.uvcDevice === device,
                          self.whiteBalanceAutoEnabled == enabled else { return }
                    self.whiteBalanceAutoEnabled = !enabled
                }
            }
        }
    }

    func setFocusAuto(_ enabled: Bool) {
        guard let camera = selectedCamera,
              let device = camera.uvcDevice,
              focusAutoSupported else { return }
        focusAutoEnabled = enabled
        let cameraID = camera.id

        ioQueue.async { [weak self] in
            do {
                try device.setFocusAuto(enabled)
                let actual = try device.getFocusAuto()
                if actual == enabled {
                    SettingsPersistence().saveFocusAuto(actual, cameraID: cameraID)
                }
                Task { @MainActor [weak self] in
                    guard let self, self.selectedCamera?.uvcDevice === device,
                          self.focusAutoEnabled == enabled else { return }
                    self.focusAutoEnabled = actual
                    self.focusRestoreFailed = actual != enabled
                }
            } catch {
                print("[UVC] setFocusAuto failed: \(error)")
                Task { @MainActor [weak self] in
                    guard let self, self.selectedCamera?.id == cameraID else { return }
                    self.focusAutoEnabled = !enabled
                }
            }
        }
    }

    func resetToDefaults() {
        for control in UVCControl.allCases {
            guard let state = controls[control], state.isSupported else { continue }
            guard !control.isManagedAutomatically(
                autoExposure: autoExposureEnabled,
                autoWhiteBalance: whiteBalanceAutoEnabled,
                autoFocus: focusAutoEnabled
            ) else { continue }
            setValue(state.defaultValue, for: control)
        }
    }

    func resetControl(_ control: UVCControl) {
        guard let state = controls[control], state.isSupported else { return }
        guard !control.isManagedAutomatically(
            autoExposure: autoExposureEnabled,
            autoWhiteBalance: whiteBalanceAutoEnabled,
            autoFocus: focusAutoEnabled
        ) else { return }
        setValue(state.defaultValue, for: control)
    }

    // MARK: - Presets

    private func currentPresetValues() -> [String: Int] {
        controls.reduce(into: [String: Int]()) { values, entry in
            let (control, state) = entry
            guard state.isSupported,
                  !control.isManagedAutomatically(
                      autoExposure: autoExposureEnabled,
                      autoWhiteBalance: whiteBalanceAutoEnabled,
                      autoFocus: focusAutoEnabled
                  ) else { return }
            values[control.rawValue] = state.currentValue
        }
    }

    func savePreset(name: String) {
        guard let cameraID = selectedCamera?.id else { return }
        let preset = CameraPreset(
            name: name,
            values: currentPresetValues(),
            autoExposureEnabled: autoExposureSupported ? autoExposureEnabled : nil,
            whiteBalanceAutoEnabled: whiteBalanceAutoSupported ? whiteBalanceAutoEnabled : nil,
            focusAutoEnabled: focusAutoSupported ? focusAutoEnabled : nil
        )
        presets.append(preset)
        SettingsPersistence().savePresets(presets, cameraID: cameraID)
    }

    func applyPreset(_ preset: CameraPreset) {
        // Disable automatic modes before applying their manual values. All USB
        // operations use the same serial queue, so this ordering also reaches the
        // camera in the correct sequence. Automatic modes are enabled afterwards,
        // allowing the saved manual baseline to be restored first.
        if preset.autoExposureEnabled == false, autoExposureSupported {
            setAutoExposure(false)
        }
        if preset.whiteBalanceAutoEnabled == false, whiteBalanceAutoSupported {
            setWhiteBalanceAuto(false)
        }
        if preset.focusAutoEnabled == false, focusAutoSupported {
            setFocusAuto(false)
        }

        // A nil mode is from an older preset. In that case retain the current
        // mode and avoid writing a manual value while that mode is active.
        let effectiveAutoExposure = preset.autoExposureEnabled ?? autoExposureEnabled
        let effectiveAutoWhiteBalance = preset.whiteBalanceAutoEnabled ?? whiteBalanceAutoEnabled
        let effectiveAutoFocus = preset.focusAutoEnabled ?? focusAutoEnabled

        for (rawValue, value) in preset.values {
            guard let control = UVCControl(rawValue: rawValue) else { continue }
            guard !control.isManagedAutomatically(
                autoExposure: effectiveAutoExposure,
                autoWhiteBalance: effectiveAutoWhiteBalance,
                autoFocus: effectiveAutoFocus
            ) else { continue }
            setValue(value, for: control)
        }

        if preset.autoExposureEnabled == true, autoExposureSupported {
            setAutoExposure(true)
        }
        if preset.whiteBalanceAutoEnabled == true, whiteBalanceAutoSupported {
            setWhiteBalanceAuto(true)
        }
        if preset.focusAutoEnabled == true, focusAutoSupported {
            setFocusAuto(true)
        }
    }

    func updatePreset(_ preset: CameraPreset) {
        guard let cameraID = selectedCamera?.id,
              let index = presets.firstIndex(where: { $0.id == preset.id }) else { return }
        presets[index].values = currentPresetValues()
        presets[index].autoExposureEnabled = autoExposureSupported ? autoExposureEnabled : nil
        presets[index].whiteBalanceAutoEnabled = whiteBalanceAutoSupported ? whiteBalanceAutoEnabled : nil
        presets[index].focusAutoEnabled = focusAutoSupported ? focusAutoEnabled : nil
        SettingsPersistence().savePresets(presets, cameraID: cameraID)
    }

    func deletePreset(_ preset: CameraPreset) {
        guard let cameraID = selectedCamera?.id else { return }
        presets.removeAll { $0.id == preset.id }
        SettingsPersistence().savePresets(presets, cameraID: cameraID)
    }
}
