import SwiftUI
import UniformTypeIdentifiers

struct MainWindowView: View {
    @Environment(CameraManager.self) private var cameraManager
    @Environment(CameraViewModel.self) private var viewModel
    @Environment(CameraPreviewController.self) private var previewController
    @State private var magnified = false
    @State private var isPreviewActive = false
    @State private var showHistogram = false
    @State private var zebras = PreviewZebras.off

    private var scopesCameraID: String? {
        guard isPreviewActive, !viewModel.showingSettings, showHistogram || zebras != .off else { return nil }
        return viewModel.previewCameraID
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if viewModel.showingSettings {
                ScrollView {
                    SettingsView()
                        .frame(maxWidth: 640)
                        .padding(24)
                        .frame(maxWidth: .infinity)
                }
            } else {
                GeometryReader { geometry in
                    HStack(spacing: 0) {
                        VStack(spacing: 0) {
                            stage
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            if let id = viewModel.previewCameraID, isPreviewActive, previewController.liveCameraID == id,
                               viewModel.selectedCamera?.uvcDevice != nil {
                                LiveCameraReadings(cameraID: id)
                                    .id(id)
                            }
                        }
                        Divider()
                        controlRail
                            .frame(width: min(336, max(272, geometry.size.width * 0.28)))
                    }
                }
                Divider()
                connectionBar
            }
        }
        .frame(minWidth: 700, minHeight: 460)
        .navigationTitle("Camera Composer")
        .tint(.indigo)
        .onChange(of: scopesCameraID, initial: true) { _, id in
            previewController.setExposureScopes(cameraID: id)
        }
        .onDisappear {
            isPreviewActive = false
            previewController.setExposureScopes(cameraID: nil)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            Image(systemName: "camera.aperture")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(.indigo)
                .accessibilityHidden(true)
            if viewModel.showingSettings {
                Text("Settings").font(.headline)
            } else {
                cameraMenu
            }
            Spacer(minLength: 12)
            if !viewModel.showingSettings {
                Button {
                    isPreviewActive.toggle()
                } label: {
                    Label(isPreviewActive ? "Stop Preview" : "Start Preview",
                          systemImage: isPreviewActive ? "stop" : "play")
                }
                .disabled(viewModel.selectedCamera == nil)

                Menu {
                    Toggle("Histogram", isOn: $showHistogram)
                    Picker("Zebras", selection: $zebras) {
                        ForEach(PreviewZebras.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                } label: {
                    Label("Scopes", systemImage: "chart.bar.xaxis")
                }
                .help("Histogram and exposure zebras for the local preview")
                .disabled(!isPreviewActive || viewModel.selectedCamera == nil)

                Toggle(isOn: $magnified) {
                    Label("2× Focus Check", systemImage: "plus.magnifyingglass")
                }
                .toggleStyle(.button)
                .help("Magnifies the center of this preview without changing the camera output")
                .disabled(!isPreviewActive || viewModel.selectedCamera == nil)
            }
            Button {
                viewModel.showingSettings.toggle()
            } label: {
                Label(viewModel.showingSettings ? "Back to camera" : "Settings",
                      systemImage: viewModel.showingSettings ? "arrow.left" : "gearshape")
                    .labelStyle(.iconOnly)
            }
            .help(viewModel.showingSettings ? "Back to camera" : "Settings")
            .keyboardShortcut(",", modifiers: .command)
        }
        .controlSize(.small)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var cameraMenu: some View {
        Menu {
            ForEach(cameraManager.cameras) { camera in
                Button {
                    viewModel.selectCamera(camera)
                } label: {
                    if viewModel.selectedCameraID == camera.id {
                        Label(camera.name, systemImage: "checkmark")
                    } else {
                        Text(camera.name)
                    }
                }
            }
        } label: {
            Label(viewModel.selectedCamera?.name ?? "Select a camera…", systemImage: "video")
                .lineLimit(1)
        }
        .disabled(cameraManager.cameras.isEmpty)
    }

    private func allowsTapToFocus(cameraID: String) -> Bool {
        guard previewController.liveCameraID == cameraID, !viewModel.isFocusing, !viewModel.isApplyingAdjustments else {
            return false
        }
        if viewModel.supportsOpalFocusSearch { return viewModel.canSavePreset }
        return previewController.focusPointCameraID == cameraID
            && (!viewModel.focusAutoSupported || viewModel.focusAutoEnabled)
    }

    private func focusOpal(_ point: CGPoint) async -> Bool {
        await viewModel.focusOpal(at: point, using: previewController)
    }

    private func focusPrompt(cameraID: String) -> String? {
        guard previewController.liveCameraID == cameraID else { return nil }
        if viewModel.isFocusing { return "Focusing…" }
        guard allowsTapToFocus(cameraID: cameraID) else { return nil }
        return viewModel.focusSearchMessage ?? "Click to focus"
    }

    private var stage: some View {
        GeometryReader { geometry in
            // Fit the widescreen canvas to both axes so resizing allocates extra
            // width to video without stretching or cropping the regular preview.
            let width = min(geometry.size.width, geometry.size.height * 16 / 9)
            ZStack {
                Color.black
                if let cameraID = viewModel.previewCameraID, isPreviewActive {
                    CameraPreviewView(cameraID: cameraID, releaseImmediatelyWhenRemoved: true,
                                      magnification: magnified ? 2 : 1, requiresActiveWindow: false,
                                      allowsTapToFocus: allowsTapToFocus(cameraID: cameraID),
                                      focusPointHandler: viewModel.supportsOpalFocusSearch ? focusOpal : nil)
                    if scopesCameraID == cameraID, previewController.liveCameraID == cameraID {
                        if let frame = previewController.exposureFrame {
                            PreviewScopesView(frame: frame, histogram: showHistogram, zebras: zebras,
                                              magnification: magnified ? 2 : 1)
                        } else if previewController.exposureUnavailable {
                            previewMessage("Scopes unavailable for this preview", icon: "chart.bar.xaxis")
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                .padding(8)
                        }
                    }
                    if let prompt = focusPrompt(cameraID: cameraID) {
                        previewMessage(prompt, icon: "viewfinder")
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                            .padding(8)
                    }
                    if let message = previewController.status.placeholder {
                        previewMessage(message, icon: "video.slash")
                    }
                } else if !isPreviewActive, viewModel.selectedCamera != nil {
                    previewMessage("Preview off", icon: "video.slash")
                } else if viewModel.isPreparingPreview {
                    previewMessage("Waiting for camera to settle", icon: "video.slash")
                } else {
                    previewMessage(viewModel.lastSelectedCameraID == nil ? "Choose a camera" : "Waiting for camera",
                                   icon: "video.slash")
                }
            }
            .frame(width: width, height: width * 9 / 16)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(10)
        .background(Color(red: 0.10, green: 0.12, blue: 0.16))
    }

    private func previewMessage(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.callout.weight(.medium))
            .foregroundStyle(.white)
            .padding(10)
            .background(.black.opacity(0.75), in: Capsule())
            .allowsHitTesting(false)
    }

    private var controlRail: some View {
        VStack(spacing: 0) {
            if viewModel.hasSupportedControls && !viewModel.isLoading {
                PresetShelf()
                    .id(viewModel.selectedCameraID)
                Divider()
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if viewModel.hasSupportedControls && !viewModel.isLoading {
                        FocusSection()
                        ExposureSection()
                        WhiteBalanceSection()
                        ControlSection(title: "Image", controls: [
                            .brightness, .contrast, .saturation, .hue, .sharpness, .gamma
                        ])
                        AntiFlickerSection()
                        if let device = viewModel.selectedCamera?.uvcDevice, device.isStockOpalC1,
                           let serial = device.physicalIdentity?.serialNumber {
                            OpalMicrophoneSection(serial: serial)
                                .id(device.registryID)
                        }
                    } else if viewModel.isLoading {
                        ProgressView("Reading camera controls…")
                            .frame(maxWidth: .infinity)
                    } else {
                        Text(viewModel.selectedCamera == nil ? "Connect and select a camera to adjust its settings."
                             : "Hardware controls are unavailable for this camera.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(10)
                .disabled(viewModel.isApplyingAdjustments || viewModel.isFocusing)
            }
            .scrollContentBackground(.hidden)

        }
        .background(.background.secondary)
    }

    private var connectionBar: some View {
        HStack(spacing: 8) {
            Image(systemName: viewModel.hasSupportedControls ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(viewModel.hasSupportedControls ? Color.indigo : Color.secondary)
                .accessibilityHidden(true)
            Text(viewModel.connectionSummary)
                .lineLimit(1)
                .help(viewModel.connectionSummary)
            Spacer()
            Button {
                cameraManager.retryDiscovery()
                previewController.retryPreview()
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .help("Check for cameras and retry the selected preview")
        }
        .font(.caption)
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
    }
}

private struct LiveCameraReadings: View {
    @Environment(CameraViewModel.self) private var viewModel
    @Environment(CameraPreviewController.self) private var previewController
    let cameraID: String
    @State private var sample: [UVCControl: Int] = [:]

    var body: some View {
        HStack(spacing: 12) {
            Text("Camera readback")
                .fontWeight(.medium)
            value(.focusAbsolute)
            value(.exposureAbsolute)
            value(.gain)
            value(.whiteBalanceTemperature, label: "WB")
        }
        .font(.caption.monospacedDigit())
        .lineLimit(1)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7)
        .padding(.horizontal, 8)
        .help("Camera-reported USB values. Some cameras return fixed values in auto mode. A dash means unavailable.")
        .task {
            while !Task.isCancelled, previewController.liveCameraID == cameraID {
                let values = await viewModel.readLiveControls(cameraID: cameraID)
                guard !Task.isCancelled, previewController.liveCameraID == cameraID else { return }
                sample = values
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func value(_ control: UVCControl, label: String? = nil) -> some View {
        let reading = sample[control].map(control.valueLabel)
        return Text("\(label ?? control.displayName) \(reading ?? "—")")
            .accessibilityLabel("\(control.displayName) \(reading ?? "unavailable")")
    }
}

private struct OpalMicrophoneSection: View {
    let serial: String
    @State private var state: OpalMicrophone.State?
    @State private var requestedLevel = 100
    @State private var failed = false
    @State private var writing = false
    @State private var adjustingLevel = false

    var body: some View {
        VStack(spacing: 0) {
            if let state, state.muted != nil || state.level != nil {
                CollapsibleSection(title: "Opal Microphone", symbol: "mic") {
                    if let muted = state.muted {
                        Toggle("Mute microphone", isOn: Binding(
                            get: { muted }, set: { apply(.mute($0)) }
                        ))
                    }
                    if state.level != nil {
                        HStack {
                            Slider(value: Binding(
                                get: { Double(requestedLevel) },
                                set: { value in
                                    requestedLevel = Int(value)
                                    if !adjustingLevel { apply(.level(requestedLevel)) }
                                }
                            ), in: 0...100, step: 1) {
                                Text("Input level")
                            } onEditingChanged: { editing in
                                adjustingLevel = editing
                                if !editing { apply(.level(requestedLevel)) }
                            }
                            Text("\(requestedLevel)%")
                                .monospacedDigit()
                        }
                    }
                    if failed {
                        Text("The Opal microphone didn’t confirm the change.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(writing)
            } else {
                Color.clear.frame(height: 0).accessibilityHidden(true)
            }
        }
        .task { await refresh() }
    }

    private func refresh() async {
        state = await OpalMicrophone.read(serial: serial)
        if let level = state?.level { requestedLevel = level }
    }

    private func apply(_ change: OpalMicrophone.Change) {
        guard !writing else { return }
        writing = true
        Task {
            let accepted = await OpalMicrophone.apply(change, serial: serial)
            try? await Task.sleep(for: .milliseconds(120)) // Allow HAL to publish its new value.
            await refresh()
            switch change {
            case .mute(let expected): failed = !accepted || state?.muted != expected
            case .level(let expected): failed = !accepted || (state?.level.map { abs($0 - expected) > 1 } ?? true)
            }
            writing = false
        }
    }
}

// MARK: - Collapsible Section

private struct CollapsibleSection<Content: View>: View {
    let title: String
    let symbol: String
    @State private var isExpanded: Bool = true
    let content: Content

    init(
        title: String,
        symbol: String,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.symbol = symbol
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack {
                    Label(title, systemImage: symbol)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "chevron.down")
                        .imageScale(.small)
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 0 : -90))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    content
                }
                .padding(.top, 10)
            }
        }
        .padding(12)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Control Section

private struct ControlSection: View {
    let title: String
    let controls: [UVCControl]

    @Environment(CameraViewModel.self) private var viewModel

    var body: some View {
        let visible = controls.filter { viewModel.controls[$0]?.isSupported == true }
        if !visible.isEmpty {
            CollapsibleSection(title: title, symbol: "slider.horizontal.3") {
                ForEach(visible) { control in
                    if let state = viewModel.controls[control] {
                        ControlSliderView(control: control, state: state) { value in
                            viewModel.setValue(value, for: control)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Exposure Section (with Auto toggle)

private struct ExposureSection: View {
    @Environment(CameraViewModel.self) private var viewModel

    var body: some View {
        let hasExposure = viewModel.controls[.exposureAbsolute]?.isSupported == true
        let hasGain = viewModel.controls[.gain]?.isSupported == true
        let hasBacklight = viewModel.controls[.backlightCompensation]?.isSupported == true
        let hasAuto = viewModel.autoExposureSupported

        if hasExposure || hasGain || hasBacklight || hasAuto {
            CollapsibleSection(title: "Exposure & Gain", symbol: "sun.max") {
                if hasAuto {
                    Toggle("Auto Exposure", isOn: Binding(
                        get: { viewModel.autoExposureEnabled },
                        set: { viewModel.setAutoExposure($0) }
                    ))
                }

                if hasExposure, let state = viewModel.controls[.exposureAbsolute] {
                    ControlSliderView(control: .exposureAbsolute, state: state) { value in
                        viewModel.setValue(value, for: .exposureAbsolute)
                    }
                    .disabled(viewModel.autoExposureEnabled)
                    .opacity(viewModel.autoExposureEnabled ? 0.4 : 1.0)
                }

                if hasGain, let state = viewModel.controls[.gain] {
                    ControlSliderView(control: .gain, state: state) { value in
                        viewModel.setValue(value, for: .gain)
                    }
                    .disabled(viewModel.autoExposureEnabled)
                    .opacity(viewModel.autoExposureEnabled ? 0.4 : 1.0)
                }

                if hasBacklight, let state = viewModel.controls[.backlightCompensation] {
                    ControlSliderView(control: .backlightCompensation, state: state) { value in
                        viewModel.setValue(value, for: .backlightCompensation)
                    }
                    .disabled(viewModel.autoExposureEnabled)
                    .opacity(viewModel.autoExposureEnabled ? 0.4 : 1.0)
                }
            }
        }
    }
}

// MARK: - White Balance Section (with Auto toggle)

private struct WhiteBalanceSection: View {
    @Environment(CameraViewModel.self) private var viewModel

    var body: some View {
        let hasWB = viewModel.controls[.whiteBalanceTemperature]?.isSupported == true
        let hasAuto = viewModel.whiteBalanceAutoSupported

        if hasWB || hasAuto {
            CollapsibleSection(title: "White Balance", symbol: "drop.halffull") {
                if hasAuto {
                    Toggle("Auto White Balance", isOn: Binding(
                        get: { viewModel.whiteBalanceAutoEnabled },
                        set: { viewModel.setWhiteBalanceAuto($0) }
                    ))
                }

                if hasWB, let state = viewModel.controls[.whiteBalanceTemperature],
                   state.isCurrentValueKnown || viewModel.whiteBalanceAutoEnabled {
                    ControlSliderView(control: .whiteBalanceTemperature, state: state) { value in
                        viewModel.setValue(value, for: .whiteBalanceTemperature)
                    }
                    .disabled(viewModel.whiteBalanceAutoEnabled)
                    .opacity(viewModel.whiteBalanceAutoEnabled ? 0.4 : 1.0)
                } else {
                    Text(hasAuto ? "Manual temperature unavailable. Use Auto White Balance."
                         : "Manual temperature unavailable.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Focus Section (with Auto toggle)

private struct FocusSection: View {
    @Environment(CameraViewModel.self) private var viewModel

    var body: some View {
        let hasFocus = viewModel.controls[.focusAbsolute]?.isSupported == true
        let hasAuto = viewModel.focusAutoSupported

        if hasFocus || hasAuto {
            CollapsibleSection(title: "Focus", symbol: "viewfinder") {
                if hasAuto {
                    Toggle("Auto Focus", isOn: Binding(
                        get: { viewModel.focusAutoEnabled },
                        set: { viewModel.setFocusAuto($0) }
                    ))
                }

                if hasFocus, let state = viewModel.controls[.focusAbsolute] {
                    ControlSliderView(control: .focusAbsolute, state: state) { value in
                        viewModel.setValue(value, for: .focusAbsolute)
                    }
                    .disabled(viewModel.focusAutoEnabled)
                    .opacity(viewModel.focusAutoEnabled ? 0.4 : 1.0)
                }
            }
        }
    }
}

// MARK: - Anti-Flicker (Powerline Frequency) Section

private struct AntiFlickerSection: View {
    @Environment(CameraViewModel.self) private var viewModel

    var body: some View {
        if let state = viewModel.controls[.powerlineFrequency], state.isSupported {
            let options = (0...3).filter { ($0 >= state.minimum && $0 <= state.maximum)
                && state.supportedValue(near: $0) == $0 }
            CollapsibleSection(title: "Anti-Flicker", symbol: "waveform.path") {
                Picker("Anti-Flicker", selection: Binding(
                    get: { state.isCurrentValueKnown ? state.currentValue : -1 },
                    set: { viewModel.setValue($0, for: .powerlineFrequency) }
                )) {
                    ForEach(options, id: \.self) { option in
                        Text(UVCControl.powerlineFrequency.valueLabel(option)).tag(option)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)

                if let error = state.error {
                    Text(error).font(.caption2).foregroundStyle(.red)
                }
            }
        }
    }
}

// MARK: - Presets

private struct PresetShelf: View {
    @Environment(CameraViewModel.self) private var viewModel
    @State private var newPresetName = ""
    @State private var showingNameField = false
    @State private var selectedPreset: UUID?
    @State private var fileError: String?
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Presets").font(.subheadline.weight(.semibold))
                Spacer()
                Button(action: importPreset) {
                    Label("Import Preset", systemImage: "square.and.arrow.down")
                        .labelStyle(.iconOnly)
                }
                .help("Import a Camera Composer preset file")
                .disabled(!viewModel.canSavePreset)
                Button {
                    showingNameField.toggle()
                    newPresetName = ""
                    nameFocused = showingNameField
                } label: {
                    Label("Add Preset", systemImage: "plus")
                        .labelStyle(.iconOnly)
                }
                .help("Save current camera settings as a preset")
                .disabled(!viewModel.canSavePreset)
            }

            if showingNameField {
                HStack {
                    TextField("Preset name", text: $newPresetName)
                        .focused($nameFocused)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(savePreset)
                    Button("Save", action: savePreset)
                        .disabled(trimmedName.isEmpty || !viewModel.canSavePreset)
                    Button("Cancel") { showingNameField = false }
                }
            }

            if !viewModel.presets.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(viewModel.presets) { preset in
                            Button {
                                selectedPreset = preset.id
                            } label: {
                                VStack(spacing: 3) {
                                    if let data = preset.thumbnailData, let thumbnail = NSImage(data: data) {
                                        Image(nsImage: thumbnail)
                                            .resizable()
                                            .scaledToFit()
                                            .frame(width: 60, height: 32)
                                            .accessibilityHidden(true)
                                    }
                                    Text(preset.name).lineLimit(1)
                                }
                            }
                                .help("Review and apply \(preset.name)")
                                .popover(isPresented: Binding(
                                    get: { selectedPreset == preset.id },
                                    set: { if !$0 { selectedPreset = nil } }
                                )) {
                                    presetActions(preset)
                                }
                        }
                    }
                }
                .scrollIndicators(.visible)
                .disabled(viewModel.isApplyingAdjustments || viewModel.isFocusing)
            }

            HStack {
                Button {
                    viewModel.resetToDefaults()
                } label: {
                    Label("Reset Controls", systemImage: "arrow.counterclockwise")
                }
                .keyboardShortcut("r", modifiers: .command)
                .help("Restore camera defaults for adjustable controls and keep current auto modes")
                .disabled(!viewModel.canSavePreset)
                Spacer()
                if viewModel.previousSetup != nil {
                    Button("Restore Previous") { viewModel.restorePreviousSetup() }
                        .help("Restore the settings before the last preset or reset")
                        .disabled(!viewModel.canSavePreset)
                }
            }

            if viewModel.isApplyingAdjustments {
                ProgressView().controlSize(.mini)
                    .accessibilityLabel("Applying camera settings")
            } else if let message = viewModel.adjustmentMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("adjustmentFeedback")
            }
        }
        .controlSize(.small)
        .padding(10)
        .alert("Preset File", isPresented: Binding(
            get: { fileError != nil }, set: { if !$0 { fileError = nil } }
        )) {
            Button("OK", role: .cancel) { fileError = nil }
        } message: {
            Text(fileError ?? "")
        }
    }

    private func presetActions(_ preset: CameraPreset) -> some View {
        let unavailable = viewModel.unsupportedSettings(in: preset)
        let details = viewModel.presetDetails(preset)
        return VStack(alignment: .leading, spacing: 10) {
            Text(preset.name).font(.headline)
            if details.isEmpty {
                Text("No adjustable settings are available.").foregroundStyle(.secondary)
            } else {
                ForEach(details, id: \.self) { detail in
                    Text(detail).foregroundStyle(.secondary)
                }
            }
            if !unavailable.isEmpty {
                Text("Unavailable on this camera: \(unavailable.joined(separator: ", "))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Apply") {
                    selectedPreset = nil
                    viewModel.applyPreset(preset)
                }
                .buttonStyle(.borderedProminent)
                .disabled(details.isEmpty || !viewModel.canSavePreset)
                Button("Update from Current") {
                    selectedPreset = nil
                    viewModel.updatePreset(preset)
                }
                .disabled(!viewModel.canSavePreset)
                Menu {
                    Button("Duplicate Preset") {
                        selectedPreset = nil
                        viewModel.duplicatePreset(preset)
                    }
                    Button("Export Preset…") {
                        selectedPreset = nil
                        exportPreset(preset)
                    }
                    Button("Choose Thumbnail…") {
                        selectedPreset = nil
                        chooseThumbnail(for: preset)
                    }
                    if preset.thumbnailData != nil {
                        Button("Remove Thumbnail") {
                            if let id = viewModel.selectedCameraID {
                                viewModel.setPresetThumbnail(nil, presetID: preset.id, cameraID: id)
                            }
                            selectedPreset = nil
                        }
                    }
                    Divider()
                    Button("Delete Preset", role: .destructive) {
                        selectedPreset = nil
                        viewModel.deletePreset(preset)
                    }
                } label: {
                    Label("Preset Options", systemImage: "ellipsis")
                        .labelStyle(.iconOnly)
                }
                .menuIndicator(.hidden)
            }
        }
        .padding(14)
    }

    private func importPreset() {
        guard let cameraID = viewModel.selectedCameraID else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.prompt = "Import"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let data = try PresetFile.read(url, maximumBytes: PresetFile.maximumBytes)
                viewModel.addPreset(try PresetFile.decode(data), cameraID: cameraID)
            } catch {
                fileError = (error as? PresetFile.ValidationError)?.errorDescription ?? "Couldn’t read this preset file."
            }
        }
    }

    private func exportPreset(_ preset: CameraPreset) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Camera Composer Preset.json"
        panel.prompt = "Export"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let hasScope = url.startAccessingSecurityScopedResource()
                defer { if hasScope { url.stopAccessingSecurityScopedResource() } }
                try PresetFile(preset).encoded().write(to: url, options: .atomic)
            } catch {
                fileError = "Couldn’t export this preset."
            }
        }
    }

    private func chooseThumbnail(for preset: CameraPreset) {
        guard let cameraID = viewModel.selectedCameraID else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.prompt = "Choose Thumbnail"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let data = try PresetFile.thumbnail(from: url)
                viewModel.setPresetThumbnail(data, presetID: preset.id, cameraID: cameraID)
            } catch {
                fileError = (error as? PresetFile.ValidationError)?.errorDescription ?? "Couldn’t read this thumbnail."
            }
        }
    }

    private var trimmedName: String {
        newPresetName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func savePreset() {
        guard !trimmedName.isEmpty, viewModel.canSavePreset else { return }
        viewModel.savePreset(name: trimmedName)
        newPresetName = ""
        showingNameField = false
    }
}
