import CoreGraphics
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
    private var isShuttingDown = false
    @ObservationIgnored private var focusVerificationTask: Task<Void, Never>?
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
            || autoExposureSupported || whiteBalanceAutoSupported || focusAutoSupported
    }

    // Auto-mode state
    var autoExposureEnabled: Bool = false
    var autoExposureSupported: Bool = false
    var whiteBalanceAutoEnabled: Bool = false
    var whiteBalanceAutoSupported: Bool = false
    var focusAutoEnabled: Bool = false
    var focusAutoSupported: Bool = false

    // Presets
    private(set) var presets: [CameraPreset] = []
    private(set) var previousSetup: CameraPreset?
    private(set) var adjustmentMessage: String?
    private(set) var isApplyingAdjustments = false
    private var focusSearch: OpalFocusSearch?
    private(set) var focusSearchMessage: String?
    private var controlRequests: [UVCControl: UUID] = [:]
    private var liveControlRanges: [UVCControl: ClosedRange<Int>] = [:]
    private var exposureMode: Int?
    private var exposureModes: [Int] = []

    var isFocusing: Bool { focusSearch != nil }

    var supportsOpalFocusSearch: Bool {
        guard let device = selectedCamera?.uvcDevice else { return false }
        return device.isStockOpalC1
            && focusAutoSupported && controls[.focusAbsolute]?.isSupported == true
    }

    func cancelFocusSearch() { focusSearch?.cancel() }

    func focusOpal(at point: CGPoint, using preview: CameraPreviewController) async -> Bool {
        guard !isShuttingDown, supportsOpalFocusSearch, canSavePreset, !isFocusing,
              let camera = selectedCamera, let device = camera.uvcDevice,
              preview.liveCameraID == camera.id, let range = controls[.focusAbsolute] else { return false }
        let generation = selectionGeneration
        let search = OpalFocusSearch(point: point)
        focusSearch = search
        focusSearchMessage = "Focusing…"
        defer { focusSearch = nil }

        let result: Int? = await withTaskCancellationHandler {
            guard await preview.startFocusSampling(search, cameraID: camera.id) else { return nil }
            let position: Int? = await withCheckedContinuation { continuation in
                ioQueue.async {
                    let position = search.run(on: device, range: range)
                    if let position {
                        let persistence = SettingsPersistence()
                        persistence.save(value: position, for: .focusAbsolute, cameraID: camera.id)
                        persistence.saveFocusAuto(false, cameraID: camera.id)
                    }
                    continuation.resume(returning: position)
                }
            }
            await preview.stopFocusSampling(search)
            return position
        } onCancel: {
            search.cancel()
        }

        guard selectionGeneration == generation else { return false }
        if let result {
            focusAutoEnabled = false
            showControlReadback(result, confirmed: true, for: .focusAbsolute)
            focusSearchMessage = "Focus held"
            return true
        }
        focusSearchMessage = search.isCancelled ? nil : "Couldn’t focus here. Try a spot with a clear edge."
        return false
    }

    var canSavePreset: Bool {
        hasSupportedControls && !isLoading && !isApplyingAdjustments && !isFocusing && controlRequests.isEmpty
    }

    private let ioQueue = DispatchQueue(label: "com.lunaroja.cameracomposer.uvc", qos: .userInitiated)

    init() {
        let previous = SettingsPersistence().loadSelection()
        lastSelectedCameraID = previous?.id
        lastSelectedCameraName = previous?.name
        lastSelectedHardware = previous?.hardware
        resetControls()
    }

    func updateDiscoveredCameras(_ cameras: [CameraInfo], usbNames: Set<String>,
                                 physicalIdentities: Set<PhysicalCameraIdentity>) {
        guard !isShuttingDown else { return }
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
        guard !isShuttingDown else { return }
        focusVerificationTask?.cancel()
        cancelFocusSearch()
        focusSearchMessage = nil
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
        exposureMode = nil
        exposureModes = []
        isApplyingAdjustments = false
        adjustmentMessage = nil
        controlRequests.removeAll()
        liveControlRanges.removeAll()

        let persistence = SettingsPersistence()
        presets = camera.map { persistence.loadPresets(cameraID: $0.id) } ?? []
        previousSetup = camera.flatMap { persistence.loadPreviousSetup(cameraID: $0.id) }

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
        var readableRanges: [UVCControl: ClosedRange<Int>] = [:]

        for control in UVCControl.allCases {
            var state = ControlState()
            state.isSupported = device.isSupported(control)

            guard state.isSupported else {
                updated[control] = state
                continue
            }

            // Probe both ends before exposing a slider or discrete setting.
            guard let minimum = try? device.getValue(for: control, request: .getMinimum),
                  let maximum = try? device.getValue(for: control, request: .getMaximum),
                  maximum >= minimum else {
                state.isSupported = false
                updated[control] = state
                continue
            }
            let info = try? device.getInfo(for: control)
            let canRead = info?.contains(.supportsGet) ?? true
            if canRead, Self.liveControls.contains(control) {
                // Zero is valid for focus and gain, but no shutter or kelvin reading.
                let lower = control == .whiteBalanceTemperature || control == .exposureAbsolute
                    ? max(1, minimum) : minimum
                if lower <= maximum { readableRanges[control] = lower...maximum }
            }
            if !canRead || info?.contains(.supportsSet) == false || maximum == minimum {
                state.isSupported = false
                updated[control] = state
                continue
            }

            state.minimum = minimum
            state.maximum = maximum
            state.resolution = max(1, (try? device.getValue(for: control, request: .getResolution)) ?? 1)
            if let reportedDefault = try? device.getValue(for: control, request: .getDefault),
               (minimum...maximum).contains(reportedDefault) {
                state.defaultValue = reportedDefault
                state.hasDefault = true
            } else {
                state.defaultValue = minimum
            }
            if let current = try? device.getValue(for: control) {
                state.currentValue = current
                state.isCurrentValueKnown = true
            } else {
                state.currentValue = state.defaultValue
            }

            print("[UVC] \(control.displayName): min=\(minimum) max=\(maximum) cur=\(state.isCurrentValueKnown ? String(state.currentValue) : "unavailable")")
            updated[control] = state
        }

        // Apply any saved settings on top
        let persistence = SettingsPersistence()
        let saved = persistence.loadAll(cameraID: cameraID)
        let savedFocusAuto = persistence.loadFocusAuto(cameraID: cameraID)

        // Restore auto modes first so the device accepts saved manual values.
        let savedExposureMode = persistence.loadExposureMode(cameraID: cameraID)
        var exposureMode: Int?
        var exposureModes: [Int] = []
        if device.isAutoExposureSupported {
            exposureMode = try? device.getAutoExposureMode()
            let formatModes = [1, 2, 8, 4]
            if let mask = try? device.getAutoExposureMode(request: .getResolution), (1...15).contains(mask) {
                exposureModes = formatModes.filter { mask & $0 != 0 }
            } else {
                exposureModes = [1, 8]
            }
            if let info = try? device.getAutoExposureMode(request: .getInfo),
               !UVCInfoCapabilities(rawValue: UInt8(info)).contains(.supportsSet) {
                exposureModes = []
            }
            if let savedExposureMode, exposureModes.contains(savedExposureMode), exposureMode != savedExposureMode {
                try? device.setAutoExposureMode(savedExposureMode)
                exposureMode = try? device.getAutoExposureMode()
            }
        }
        let aeSupported = exposureMode != nil && exposureModes.contains(1) && exposureModes.contains { $0 != 1 }
        let aeEnabled = exposureMode.map { $0 != 1 } ?? device.isAutoExposureSupported

        let savedWhiteBalance = persistence.loadWhiteBalanceAuto(cameraID: cameraID)
        var whiteBalanceAuto: Bool?
        if device.isWhiteBalanceAutoSupported {
            whiteBalanceAuto = try? device.getWhiteBalanceAuto()
            if let savedWhiteBalance, whiteBalanceAuto != savedWhiteBalance {
                try? device.setWhiteBalanceAuto(savedWhiteBalance)
                whiteBalanceAuto = try? device.getWhiteBalanceAuto()
            }
        }
        let wbAutoSupported = whiteBalanceAuto != nil
        let wbAutoEnabled = whiteBalanceAuto ?? false

        if !wbAutoEnabled, updated[.whiteBalanceTemperature]?.isSupported == true {
            let temperature = try? device.getValue(for: .whiteBalanceTemperature)
            updated[.whiteBalanceTemperature]?.isCurrentValueKnown = temperature != nil
            if let temperature { updated[.whiteBalanceTemperature]?.currentValue = temperature }
        }

        for (control, savedValue) in saved where control != .focusAbsolute {
            guard !control.isManagedAutomatically(autoExposure: aeEnabled,
                                                     autoWhiteBalance: wbAutoEnabled,
                                                     autoFocus: false) else { continue }
            if var state = updated[control], state.isSupported {
                let target = min(state.maximum, max(state.minimum, savedValue))
                if !state.isCurrentValueKnown || target != state.currentValue {
                    let result = device.applyValue(target, for: control)
                    if let actual = result.value {
                        state.currentValue = actual
                        state.isCurrentValueKnown = true
                    }
                    if !result.confirmed { state.error = "Could not restore the saved value." }
                    updated[control] = state
                }
            }
        }

        let focus = Self.restoreFocus(
            on: device, savedPosition: saved[.focusAbsolute], savedAuto: savedFocusAuto,
            state: updated[.focusAbsolute] ?? ControlState()
        )
        updated[.focusAbsolute] = focus.state

        let finalControls = updated
        let finalReadableRanges = readableRanges
        let finalExposureMode = exposureMode
        let finalExposureModes = exposureModes
        let anySupported = finalControls.values.contains { $0.isSupported }
            || aeSupported || wbAutoSupported || focus.autoSupported
        Task { @MainActor [weak self] in
            guard let self, self.selectionGeneration == generation else { return }
            self.focusRestoreFailed = focus.failed
            self.controls = finalControls
            self.liveControlRanges = finalReadableRanges
            self.autoExposureSupported = aeSupported
            self.autoExposureEnabled = aeEnabled
            self.exposureMode = finalExposureMode
            self.exposureModes = finalExposureModes
            self.whiteBalanceAutoSupported = wbAutoSupported
            self.whiteBalanceAutoEnabled = wbAutoEnabled
            self.focusAutoSupported = focus.autoSupported
            self.focusAutoEnabled = focus.autoEnabled
            // Video discovery can precede a usable control interface. Retry transient
            // probe and focus errors while preview is still suspended.
            if (!anySupported || focus.failed), retryCount < 1 {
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
                let starters = LightingPreset.allCases.compactMap {
                    $0.makePreset(controls: finalControls, hasAutoWhiteBalance: wbAutoSupported)
                }
                self.presets = SettingsPersistence().addLightingPresets(starters, cameraID: cameraID)
                self.isLoading = false
                self.scheduleFocusVerification()
                self.settlePreview(for: generation)
            }
        }
    }

    nonisolated private static func restoreFocus(
        on device: UVCDevice, savedPosition: Int?, savedAuto: Bool?, state: ControlState
    ) -> (state: ControlState, autoSupported: Bool, autoEnabled: Bool, failed: Bool) {
        var state = state
        // Focus Auto is D17 in the Camera Terminal descriptor. Some cameras omit
        // that capability bit even though selector 0x08 works, so also probe the
        // control directly before deciding whether to show the Auto Focus toggle.
        let focusAutoAdvertised = device.isFocusAutoSupported
        var focusAutoValue = try? device.getFocusAuto()
        let focusAutoSupported = focusAutoAdvertised || focusAutoValue != nil || savedAuto != nil
        var focusRestoreFailed = false
        if let savedAuto, focusAutoSupported, focusAutoValue != savedAuto {
            do {
                try device.setFocusAuto(savedAuto)
                focusAutoValue = try device.getFocusAuto()
                focusRestoreFailed = focusAutoValue != savedAuto
            } catch {
                focusRestoreFailed = true
            }
        }
        // A legacy position without a saved mode should respect active autofocus.
        if let savedPosition, savedAuto != true, focusAutoValue != true {
            if state.isSupported, focusAutoValue == false || !focusAutoSupported {
                // Preserve legacy raw focus values, including devices that accept a
                // finer step in practice than they advertise.
                let target = min(state.maximum, max(state.minimum, savedPosition))
                do {
                    // Re-read after changing modes. Some cameras move when auto is disabled.
                    if try device.getValue(for: .focusAbsolute) != target {
                        try device.setValue(target, for: .focusAbsolute)
                    }
                    state.currentValue = try device.getValue(for: .focusAbsolute)
                    state.isCurrentValueKnown = true
                    focusRestoreFailed = focusRestoreFailed || state.currentValue != target
                } catch {
                    focusRestoreFailed = true
                }
            } else {
                focusRestoreFailed = true
            }
        }
        return (state, focusAutoSupported, focusAutoValue ?? false, focusRestoreFailed)
    }

    func scheduleFocusVerification() {
        guard !isShuttingDown else { return }
        focusVerificationTask?.cancel()
        let generation = selectionGeneration
        focusVerificationTask = Task { [weak self] in
            // Some hubs and cameras reset focus after the first successful readback.
            // Recheck during settling without opening a video session or reapplying
            // unrelated controls while a meeting app may be using the camera.
            for delay in [1_500, 2_500, 4_000] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let self, self.selectionGeneration == generation else { return }
                await self.verifySavedFocus()
            }
        }
    }

    private func verifySavedFocus() async {
        guard !isShuttingDown, !isLoading, !isApplyingAdjustments, !isFocusing,
              controlRequests.isEmpty, let camera = selectedCamera, let device = camera.uvcDevice,
              let state = controls[.focusAbsolute] else { return }
        let generation = selectionGeneration
        let result = await withCheckedContinuation { continuation in
            ioQueue.async {
                let persistence = SettingsPersistence()
                let position = persistence.loadAll(cameraID: camera.id)[.focusAbsolute]
                let auto = persistence.loadFocusAuto(cameraID: camera.id)
                continuation.resume(returning: (position != nil || auto != nil)
                    ? Self.restoreFocus(on: device, savedPosition: position, savedAuto: auto, state: state)
                    : nil)
            }
        }
        guard !Task.isCancelled, selectionGeneration == generation, let result,
              !isApplyingAdjustments, !isFocusing, controlRequests.isEmpty else { return }
        focusRestoreFailed = result.failed
        focusAutoSupported = result.autoSupported
        focusAutoEnabled = result.autoEnabled
        controls[.focusAbsolute] = result.state
    }

    func finishCameraWork() async {
        isShuttingDown = true
        focusVerificationTask?.cancel()
        selectionGeneration = UUID()
        cancelFocusSearch()
        while isFocusing { try? await Task.sleep(for: .milliseconds(40)) }
        await withCheckedContinuation { continuation in
            ioQueue.async { continuation.resume() }
        }
    }

    nonisolated private static let liveControls: [UVCControl] = [.focusAbsolute, .exposureAbsolute, .gain, .whiteBalanceTemperature]

    /// A preview-only snapshot. Keep device readback separate from the editable and saved controls.
    func readLiveControls(cameraID: String) async -> [UVCControl: Int] {
        guard !isShuttingDown, !Task.isCancelled, previewCameraID == cameraID,
              !isLoading, !isApplyingAdjustments, !isFocusing, let device = selectedCamera?.uvcDevice else { return [:] }
        let generation = selectionGeneration
        let candidates = liveControlRanges

        let values: [UVCControl: Int] = await withCheckedContinuation { continuation in
            ioQueue.async {
                let sample = candidates.reduce(into: [UVCControl: Int]()) { result, candidate in
                    let (control, range) = candidate
                    guard let value = try? device.getValue(for: control, timeout: 0.2),
                          range.contains(value) else { return }
                    result[control] = value
                }
                continuation.resume(returning: sample)
            }
        }
        guard selectionGeneration == generation, !Task.isCancelled else { return [:] }
        return values
    }

    // MARK: - Setting Values

    func setValue(_ value: Int, for control: UVCControl) {
        guard !isShuttingDown, !isLoading, !isApplyingAdjustments, !isFocusing,
              let camera = selectedCamera, let device = camera.uvcDevice,
              let state = controls[control], state.isSupported,
              (state.minimum...state.maximum).contains(value),
              !isManagedAutomatically(control) else { return }

        let request = UUID()
        let generation = selectionGeneration
        let cameraID = camera.id
        controlRequests[control] = request
        controls[control]?.currentValue = value
        ioQueue.async { [weak self] in
            let result = device.applyValue(value, for: control)
            if result.confirmed {
                let persistence = SettingsPersistence()
                persistence.save(value: value, for: control, cameraID: cameraID)
                if control == .focusAbsolute, (try? device.getFocusAuto()) == false {
                    persistence.saveFocusAuto(false, cameraID: cameraID)
                }
            }
            Task { @MainActor [weak self] in
                guard let self, self.selectionGeneration == generation,
                      self.controlRequests[control] == request else { return }
                self.controlRequests[control] = nil
                self.showControlReadback(result.value, confirmed: result.confirmed, for: control)
            }
        }
    }

    private func showControlReadback(_ value: Int?, confirmed: Bool, for control: UVCControl) {
        controls[control]?.isCurrentValueKnown = value != nil
        if let value { controls[control]?.currentValue = value }
        controls[control]?.error = confirmed ? nil : control.writeFailureMessage
        if control == .focusAbsolute { focusRestoreFailed = !confirmed }
    }

    func setAutoExposure(_ enabled: Bool) {
        guard autoExposureSupported else { return }
        applyAdjustments(CameraPreset(name: "Exposure mode", values: [:], autoExposureEnabled: enabled))
    }

    func setWhiteBalanceAuto(_ enabled: Bool) {
        guard whiteBalanceAutoSupported else { return }
        applyAdjustments(CameraPreset(name: "White balance mode", values: [:], whiteBalanceAutoEnabled: enabled))
    }

    func setFocusAuto(_ enabled: Bool) {
        guard focusAutoSupported else { return }
        applyAdjustments(CameraPreset(name: "Focus mode", values: [:], focusAutoEnabled: enabled))
    }

    func resetToDefaults() {
        let values = UVCControl.allCases.reduce(into: [String: Int]()) { values, control in
            guard let state = controls[control], state.isSupported, state.hasDefault,
                  !isManagedAutomatically(control) else { return }
            values[control.rawValue] = state.defaultValue
        }
        applyAdjustments(CameraPreset(name: "Camera defaults", values: values), rememberPrevious: true)
    }

    func isManagedAutomatically(_ control: UVCControl, applying preset: CameraPreset? = nil) -> Bool {
        control.isManagedAutomatically(
            autoExposure: autoExposureSupported
                ? preset?.exposureMode.map { $0 != 1 } ?? preset?.autoExposureEnabled ?? autoExposureEnabled
                : autoExposureEnabled,
            autoWhiteBalance: whiteBalanceAutoSupported
                ? preset?.whiteBalanceAutoEnabled ?? whiteBalanceAutoEnabled : whiteBalanceAutoEnabled,
            autoFocus: focusAutoSupported ? preset?.focusAutoEnabled ?? focusAutoEnabled : focusAutoEnabled
        )
    }

    // MARK: - Presets

    func presetDetails(_ preset: CameraPreset) -> [String] {
        var details: [String] = []
        if autoExposureSupported, preset.exposureMode.map({ exposureModes.contains($0) }) ?? true,
           let auto = preset.exposureMode.map({ $0 != 1 }) ?? preset.autoExposureEnabled {
            details.append(auto ? "Auto exposure" : "Manual exposure")
        }
        if whiteBalanceAutoSupported, let auto = preset.whiteBalanceAutoEnabled {
            details.append(auto ? "Auto white balance" : "Manual white balance")
        }
        if focusAutoSupported, let auto = preset.focusAutoEnabled {
            details.append(auto ? "Auto focus" : "Manual focus")
        }
        for control in UVCControl.allCases {
            guard let value = preset.values[control.rawValue],
                  let state = controls[control], state.isSupported,
                  !isManagedAutomatically(control, applying: preset) else { continue }
            let target = min(state.maximum, max(state.minimum, value))
            details.append("\(control.displayName) · \(control.valueLabel(target))")
        }
        return details
    }

    private func currentPreset(name: String, starter: LightingPreset? = nil) -> CameraPreset {
        var values: [String: Int] = [:]
        for (control, state) in controls {
            guard state.isSupported, state.isCurrentValueKnown, !isManagedAutomatically(control),
                  starter?.editableControls.contains(control) ?? true else { continue }
            values[control.rawValue] = state.currentValue
        }
        let includesWhiteBalance = starter?.editableControls.contains(.whiteBalanceTemperature) ?? true
        return CameraPreset(
            name: name, values: values,
            autoExposureEnabled: starter == nil && autoExposureSupported ? autoExposureEnabled : nil,
            whiteBalanceAutoEnabled: includesWhiteBalance && whiteBalanceAutoSupported ? whiteBalanceAutoEnabled : nil,
            focusAutoEnabled: starter == nil && focusAutoSupported ? focusAutoEnabled : nil,
            exposureMode: starter == nil && autoExposureSupported ? exposureMode : nil, starter: starter
        )
    }

    func savePreset(name: String) {
        guard canSavePreset, let cameraID = selectedCamera?.id else { return }
        let availableName = CameraPreset.unusedName(name, existing: presets.map(\.name))
        let preset = currentPreset(name: availableName)
        guard preset.hasAdjustments else { return }
        presets.append(preset)
        SettingsPersistence().savePresets(presets, cameraID: cameraID)
    }

    func applyPreset(_ preset: CameraPreset) {
        applyAdjustments(preset, rememberPrevious: true)
    }

    func restorePreviousSetup() {
        guard let previousSetup else { return }
        applyAdjustments(previousSetup, restoring: true)
    }

    func updatePreset(_ preset: CameraPreset) {
        guard canSavePreset, let cameraID = selectedCamera?.id,
              let index = presets.firstIndex(where: { $0.id == preset.id }) else { return }
        var updated = currentPreset(name: preset.name, starter: preset.starter)
        guard updated.hasAdjustments else { return }
        updated.id = preset.id
        updated.thumbnailData = presets[index].thumbnailData
        presets[index] = updated
        SettingsPersistence().savePresets(presets, cameraID: cameraID)
    }

    func duplicatePreset(_ preset: CameraPreset) {
        guard let cameraID = selectedCamera?.id else { return }
        var copy = preset
        copy.name = String(preset.name.prefix(PresetFile.maximumNameLength - 5)) + " Copy"
        copy.starter = nil
        addPreset(copy, cameraID: cameraID)
    }

    func addPreset(_ preset: CameraPreset, cameraID: String) {
        guard canSavePreset, selectedCamera?.id == cameraID else { return }
        var added = preset
        added.id = UUID()
        added.name = CameraPreset.unusedName(preset.name, existing: presets.map(\.name))
        presets.append(added)
        SettingsPersistence().savePresets(presets, cameraID: cameraID)
        adjustmentMessage = "Added \(added.name)."
    }

    func setPresetThumbnail(_ data: Data?, presetID: UUID, cameraID: String) {
        guard selectedCamera?.id == cameraID,
              let index = presets.firstIndex(where: { $0.id == presetID }) else { return }
        presets[index].thumbnailData = data
        SettingsPersistence().savePresets(presets, cameraID: cameraID)
    }

    func unsupportedSettings(in preset: CameraPreset) -> [String] {
        var names = UVCControl.allCases.filter {
            preset.values[$0.rawValue] != nil && controls[$0]?.isSupported != true
        }.map(\.displayName)
        if (preset.exposureMode != nil || preset.autoExposureEnabled != nil)
            && (!autoExposureSupported || preset.exposureMode.map { !exposureModes.contains($0) } == true) {
            names.append("Exposure mode")
        }
        if preset.whiteBalanceAutoEnabled != nil, !whiteBalanceAutoSupported { names.append("White balance mode") }
        if preset.focusAutoEnabled != nil, !focusAutoSupported { names.append("Focus mode") }
        return names
    }

    func deletePreset(_ preset: CameraPreset) {
        guard canSavePreset, let cameraID = selectedCamera?.id else { return }
        presets.removeAll { $0.id == preset.id }
        SettingsPersistence().savePresets(presets, cameraID: cameraID)
    }

    // MARK: - Batch camera adjustments

    private func applyAdjustments(_ preset: CameraPreset, rememberPrevious: Bool = false, restoring: Bool = false) {
        guard !isShuttingDown, !isLoading, !isApplyingAdjustments, !isFocusing, controlRequests.isEmpty,
              let camera = selectedCamera, let device = camera.uvcDevice, preset.hasAdjustments else { return }
        isApplyingAdjustments = true
        adjustmentMessage = nil
        let generation = selectionGeneration
        let ranges = controls.filter { control, state in
            state.isSupported && (CameraMode(controlling: control) != .exposure || exposureMode != nil || !autoExposureEnabled)
        }
        let exposureModes = exposureModes
        let expectedModes = [
            CameraMode.exposure: exposureMode,
            .whiteBalance: whiteBalanceAutoSupported ? (whiteBalanceAutoEnabled ? 1 : 0) : nil,
            .focus: focusAutoSupported ? (focusAutoEnabled ? 1 : 0) : nil
        ].compactMapValues { $0 }
        ioQueue.async { [weak self] in
            let result = Self.applyToCamera(
                preset, device: device, cameraID: camera.id, ranges: ranges, expectedModes: expectedModes,
                exposureModes: exposureModes, rememberPrevious: rememberPrevious, restoring: restoring
            )
            Task { @MainActor [weak self] in
                guard let self, self.selectionGeneration == generation else { return }
                for (control, readback) in result.readbacks {
                    self.showControlReadback(readback.value, confirmed: readback.confirmed, for: control)
                }
                for (control, value) in result.refreshed {
                    self.controls[control]?.currentValue = value
                    self.controls[control]?.isCurrentValueKnown = true
                    self.controls[control]?.error = nil
                }
                if let mode = result.modes[.exposure] {
                    self.exposureMode = mode
                    self.autoExposureEnabled = mode != 1
                }
                if let mode = result.modes[.whiteBalance] {
                    self.whiteBalanceAutoEnabled = mode != 0
                }
                for control in result.unreadableControls {
                    self.controls[control]?.isCurrentValueKnown = false
                }
                if let mode = result.modes[.focus] { self.focusAutoEnabled = mode != 0 }
                self.previousSetup = SettingsPersistence().loadPreviousSetup(cameraID: camera.id)
                self.adjustmentMessage = result.failed.isEmpty
                    ? (restoring ? "Previous setup restored." : nil)
                    : "Could not verify \(result.failed.joined(separator: ", "))."
                self.isApplyingAdjustments = false
            }
        }
    }

    nonisolated private static func applyToCamera(
        _ preset: CameraPreset, device: UVCDevice, cameraID: String, ranges: [UVCControl: ControlState],
        expectedModes: [CameraMode: Int], exposureModes: [Int], rememberPrevious: Bool, restoring: Bool
    ) -> AdjustmentResult {
        let persistence = SettingsPersistence()
        var result = AdjustmentResult()
        var originalModes: [CameraMode: Int] = [:]
        var requestedModes: [CameraMode: Int] = [:]
        var unreadableModes: Set<CameraMode> = []
        for mode in CameraMode.allCases {
            guard expectedModes[mode] != nil else {
                if restoring, mode.hasSetting(in: preset) { result.failed.append(mode.label) }
                continue
            }
            guard let current = try? mode.read(from: device) else {
                unreadableModes.insert(mode)
                if mode.hasSetting(in: preset) { result.failed.append(mode.label) }
                continue
            }
            originalModes[mode] = current
            if let target = mode.target(in: preset, current: current, exposureModes: exposureModes) {
                if target != current { requestedModes[mode] = target }
            } else if restoring, mode.hasSetting(in: preset) {
                result.failed.append(mode.label)
            }
        }

        let plannedModes = originalModes.merging(requestedModes) { _, target in target }
        var previous = CameraPreset(name: "Previous setup", values: [:])
        for mode in CameraMode.allCases {
            if requestedModes[mode] != nil, let original = originalModes[mode] {
                mode.record(original, in: &previous)
            }
        }

        var targets: [UVCControl: Int] = [:]
        for control in UVCControl.allCases {
            let requestedValue = preset.values[control.rawValue]
            guard let state = ranges[control] else {
                if restoring, requestedValue != nil { result.failed.append(control.displayName) }
                continue
            }
            let mode = CameraMode(controlling: control)
            let switchesMode = mode.map { requestedModes[$0] != nil } ?? false
            let wasAutomatic = control.isManagedAutomatically(in: originalModes)
            // Restore the camera's prior manual temperature before returning it
            // to Auto White Balance. Other preset values follow their target mode.
            let restoreHiddenTemperature = restoring && control == .whiteBalanceTemperature
                && originalModes[.whiteBalance] == 0 && requestedModes[.whiteBalance] == 1
            let canWrite = restoreHiddenTemperature || !control.isManagedAutomatically(in: plannedModes)
            guard switchesMode || (requestedValue != nil && canWrite) else { continue }
            let current = try? device.getValue(for: control)
            let target = requestedValue.map { min(state.maximum, max(state.minimum, $0)) }
            let changesValue = canWrite && target != nil && (target != current || switchesMode)
            if rememberPrevious, !wasAutomatic, (switchesMode || changesValue), let current {
                previous.values[control.rawValue] = current
                if let mode, let original = originalModes[mode] { mode.record(original, in: &previous) }
            }
            guard changesValue, let target else { continue }
            if mode.map({ unreadableModes.contains($0) }) == true || (rememberPrevious && !wasAutomatic && current == nil) {
                result.failed.append(control.displayName)
                continue
            }
            targets[control] = target
        }

        if rememberPrevious, previous.hasAdjustments, !targets.isEmpty || !requestedModes.isEmpty {
            // Persist the original readbacks before issuing any writes.
            persistence.savePreviousSetup(previous, cameraID: cameraID)
        }

        var failedModes = unreadableModes
        result.modes = originalModes
        func applyMode(_ mode: CameraMode, target: Int) {
            try? mode.write(target, to: device)
            let confirmed = try? mode.read(from: device)
            result.modes[mode] = confirmed ?? originalModes[mode]
            if confirmed == target {
                mode.persist(target, cameraID: cameraID, in: persistence)
            } else {
                failedModes.insert(mode)
                result.failed.append(mode.label)
            }
        }
        let restoreTemperatureBeforeAuto = restoring && targets[.whiteBalanceTemperature] != nil
            && requestedModes[.whiteBalance] == 1
        for mode in CameraMode.allCases {
            guard let target = requestedModes[mode], mode != .whiteBalance || !restoreTemperatureBeforeAuto else { continue }
            applyMode(mode, target: target)
        }

        if rememberPrevious, targets[.whiteBalanceTemperature] != nil,
           originalModes[.whiteBalance] == 1, result.modes[.whiteBalance] == 0,
           let temperature = try? device.getValue(for: .whiteBalanceTemperature) {
            previous.values[UVCControl.whiteBalanceTemperature.rawValue] = temperature
            persistence.savePreviousSetup(previous, cameraID: cameraID)
        }

        for control in UVCControl.allCases {
            guard let target = targets[control],
                  CameraMode(controlling: control).map({ !failedModes.contains($0) }) ?? true,
                  !control.isManagedAutomatically(in: result.modes) else { continue }
            let applied = device.applyValue(target, for: control)
            result.readbacks[control] = applied
            if applied.confirmed {
                persistence.save(value: target, for: control, cameraID: cameraID)
            } else {
                result.failed.append(control.displayName)
                // A lighting preset that cannot set manual temperature should
                // leave working auto white balance available.
                if preset.starter != nil, control == .whiteBalanceTemperature, originalModes[.whiteBalance] == 1 {
                    try? CameraMode.whiteBalance.write(1, to: device)
                    if let auto = try? CameraMode.whiteBalance.read(from: device) {
                        result.modes[.whiteBalance] = auto
                        CameraMode.whiteBalance.persist(auto, cameraID: cameraID, in: persistence)
                    }
                }
            }
        }

        if restoreTemperatureBeforeAuto {
            applyMode(.whiteBalance, target: 1)
        }

        for control in UVCControl.allCases where ranges[control] != nil && result.readbacks[control] == nil {
            guard let mode = CameraMode(controlling: control), requestedModes[mode] != nil,
                  !failedModes.contains(mode), !control.isManagedAutomatically(in: result.modes) else { continue }
            if let value = try? device.getValue(for: control) {
                result.refreshed[control] = value
            } else {
                result.unreadableControls.insert(control)
            }
        }

        if restoring, result.failed.isEmpty { persistence.savePreviousSetup(nil, cameraID: cameraID) }
        if result.modes[.whiteBalance] == 1 {
            result.unreadableControls.insert(.whiteBalanceTemperature)
        }
        return result
    }
}

private struct AdjustmentResult: Sendable {
    var readbacks: [UVCControl: (value: Int?, confirmed: Bool)] = [:]
    var refreshed: [UVCControl: Int] = [:]
    var unreadableControls: Set<UVCControl> = []
    var modes: [CameraMode: Int] = [:]
    var failed: [String] = []
}

private enum CameraMode: CaseIterable, Sendable {
    case exposure, whiteBalance, focus

    init?(controlling control: UVCControl) {
        switch control {
        case .exposureAbsolute, .gain, .backlightCompensation: self = .exposure
        case .whiteBalanceTemperature: self = .whiteBalance
        case .focusAbsolute: self = .focus
        default: return nil
        }
    }

    var label: String {
        switch self {
        case .exposure: "exposure mode"
        case .whiteBalance: "white balance mode"
        case .focus: "focus mode"
        }
    }

    func hasSetting(in preset: CameraPreset) -> Bool {
        switch self {
        case .exposure: preset.exposureMode != nil || preset.autoExposureEnabled != nil
        case .whiteBalance: preset.whiteBalanceAutoEnabled != nil
        case .focus: preset.focusAutoEnabled != nil
        }
    }

    func target(in preset: CameraPreset, current: Int, exposureModes: [Int]) -> Int? {
        switch self {
        case .exposure:
            let target: Int?
            if let exact = preset.exposureMode {
                target = exact
            } else if let auto = preset.autoExposureEnabled {
                target = auto ? (current == 1 ? exposureModes.first { $0 != 1 } : current) : 1
            } else {
                target = nil
            }
            return target.flatMap { $0 == current || exposureModes.contains($0) ? $0 : nil }
        case .whiteBalance: return preset.whiteBalanceAutoEnabled.map { $0 ? 1 : 0 }
        case .focus: return preset.focusAutoEnabled.map { $0 ? 1 : 0 }
        }
    }

    func read(from device: UVCDevice) throws -> Int {
        switch self {
        case .exposure: try device.getAutoExposureMode()
        case .whiteBalance: try device.getWhiteBalanceAuto() ? 1 : 0
        case .focus: try device.getFocusAuto() ? 1 : 0
        }
    }

    func write(_ value: Int, to device: UVCDevice) throws {
        switch self {
        case .exposure: try device.setAutoExposureMode(value)
        case .whiteBalance: try device.setWhiteBalanceAuto(value != 0)
        case .focus: try device.setFocusAuto(value != 0)
        }
    }

    func record(_ value: Int, in preset: inout CameraPreset) {
        switch self {
        case .exposure: preset.exposureMode = value
        case .whiteBalance: preset.whiteBalanceAutoEnabled = value != 0
        case .focus: preset.focusAutoEnabled = value != 0
        }
    }

    func persist(_ value: Int, cameraID: String, in persistence: SettingsPersistence) {
        switch self {
        case .exposure: persistence.saveExposureMode(value, cameraID: cameraID)
        case .whiteBalance: persistence.saveWhiteBalanceAuto(value != 0, cameraID: cameraID)
        case .focus: persistence.saveFocusAuto(value != 0, cameraID: cameraID)
        }
    }
}

private extension UVCControl {
    func isManagedAutomatically(in modes: [CameraMode: Int]) -> Bool {
        isManagedAutomatically(
            autoExposure: modes[.exposure].map { $0 != 1 } ?? false,
            autoWhiteBalance: modes[.whiteBalance] == 1,
            autoFocus: modes[.focus] == 1
        )
    }

    var writeFailureMessage: String {
        self == .whiteBalanceTemperature
            ? "The camera did not confirm the temperature. Try Auto White Balance."
            : "The camera did not confirm this value."
    }
}
