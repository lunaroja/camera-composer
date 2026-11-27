import SwiftUI

struct MainWindowView: View {
    @Environment(CameraManager.self) private var cameraManager
    @Environment(CameraViewModel.self) private var viewModel
    @Environment(CameraPreviewController.self) private var previewController
    @State private var magnified = false
    @State private var previewPaused = false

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
                        stage
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                    previewPaused.toggle()
                } label: {
                    Label(previewPaused ? "Resume Preview" : "Pause Preview",
                          systemImage: previewPaused ? "play" : "pause")
                }
                .disabled(viewModel.selectedCamera == nil)

                Toggle(isOn: $magnified) {
                    Label("2× Focus Check", systemImage: "plus.magnifyingglass")
                }
                .toggleStyle(.button)
                .help("Magnifies the center of this preview without changing the camera output")
                .disabled(previewPaused || viewModel.selectedCamera == nil)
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

    private var stage: some View {
        GeometryReader { geometry in
            // Fit the widescreen canvas to both axes so resizing allocates extra
            // width to video without stretching or cropping the regular preview.
            let width = min(geometry.size.width, geometry.size.height * 16 / 9)
            ZStack {
                Color.black
                if let cameraID = viewModel.previewCameraID, !previewPaused {
                    CameraPreviewView(cameraID: cameraID, releaseImmediatelyWhenRemoved: true,
                                      magnification: magnified ? 2 : 1, requiresActiveWindow: false)
                    if let message = previewController.status.placeholder {
                        previewMessage(message, icon: "video.slash")
                    }
                } else if previewPaused, viewModel.selectedCamera != nil {
                    previewMessage("Preview paused", icon: "pause")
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
            if viewModel.hasSupportedControls {
                PresetShelf()
                    .id(viewModel.selectedCameraID)
                Divider()
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if viewModel.hasSupportedControls {
                        FocusSection()
                        ExposureSection()
                        WhiteBalanceSection()
                        ControlSection(title: "Image", controls: [
                            .brightness, .contrast, .saturation, .sharpness, .gamma
                        ])
                        AntiFlickerSection()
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
            }
            .scrollContentBackground(.hidden)

            if viewModel.hasSupportedControls {
                Divider()
                Button("Reset Controls") { viewModel.resetToDefaults() }
                    .controlSize(.small)
                    .keyboardShortcut("r", modifiers: .command)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
            }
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

                if hasWB, let state = viewModel.controls[.whiteBalanceTemperature] {
                    ControlSliderView(control: .whiteBalanceTemperature, state: state) { value in
                        viewModel.setValue(value, for: .whiteBalanceTemperature)
                    }
                    .disabled(viewModel.whiteBalanceAutoEnabled)
                    .opacity(viewModel.whiteBalanceAutoEnabled ? 0.4 : 1.0)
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

    private let options: [(label: String, value: Int)] = [
        ("Disabled", 0), ("50 Hz", 1), ("60 Hz", 2)
    ]

    var body: some View {
        if let state = viewModel.controls[.powerlineFrequency], state.isSupported {
            CollapsibleSection(title: "Anti-Flicker", symbol: "waveform.path") {
                HStack(spacing: 6) {
                    ForEach(options, id: \.value) { option in
                        Button(option.label) {
                            viewModel.setValue(option.value, for: .powerlineFrequency)
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .foregroundStyle(state.currentValue == option.value ? Color.white : Color.primary)
                        .background(
                            state.currentValue == option.value ? Color.accentColor : Color.secondary.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                    }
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
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Presets").font(.subheadline.weight(.semibold))
                Spacer()
                if !viewModel.presets.isEmpty {
                    Menu {
                        ForEach(viewModel.presets) { preset in
                            Menu(preset.name) {
                                Button("Update from current controls") { viewModel.updatePreset(preset) }
                                Button("Delete", role: .destructive) { viewModel.deletePreset(preset) }
                            }
                        }
                    } label: {
                        Label("Manage Presets", systemImage: "ellipsis")
                            .labelStyle(.iconOnly)
                    }
                    .help("Update or delete saved presets")
                    .menuIndicator(.hidden)
                }
                Button {
                    showingNameField.toggle()
                    newPresetName = ""
                    nameFocused = showingNameField
                } label: {
                    Label("Add Preset", systemImage: "plus")
                        .labelStyle(.iconOnly)
                }
                .help("Save current camera settings as a preset")
            }

            if showingNameField {
                HStack {
                    TextField("Preset name", text: $newPresetName)
                        .focused($nameFocused)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(savePreset)
                    Button("Save", action: savePreset)
                        .disabled(trimmedName.isEmpty)
                    Button("Cancel") { showingNameField = false }
                }
            }

            if viewModel.presets.isEmpty {
                if !showingNameField {
                    Text("No saved presets")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(viewModel.presets) { preset in
                            Button {
                                viewModel.applyPreset(preset)
                            } label: {
                                Label(preset.name, systemImage: "slider.horizontal.3")
                                    .lineLimit(1)
                                    .frame(maxWidth: 150)
                            }
                            .help("Apply \(preset.name)")
                            .accessibilityLabel("Apply \(preset.name)")
                        }
                    }
                }
                .scrollIndicators(.visible)
            }
        }
        .controlSize(.small)
        .padding(10)
    }

    private var trimmedName: String {
        newPresetName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func savePreset() {
        guard !trimmedName.isEmpty else { return }
        viewModel.savePreset(name: trimmedName)
        newPresetName = ""
        showingNameField = false
    }
}
