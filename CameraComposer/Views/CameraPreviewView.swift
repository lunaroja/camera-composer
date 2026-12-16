@preconcurrency import AVFoundation
import Observation
import SwiftUI

enum CameraPreviewStatus: Sendable {
    case idle, waiting, live, busy, awaitingPermission, needsPermission, unavailable

    var placeholder: String? {
        switch self {
        case .idle: "Preview inactive"
        case .waiting: "Starting preview…"
        case .live: nil
        case .busy: "Camera in use by another app"
        case .awaitingPermission: "Allow camera access in the macOS prompt"
        case .needsPermission: "Allow camera access in System Settings"
        case .unavailable: "Preview unavailable"
        }
    }
}

/// Owns the single capture session shared by every preview surface.
///
/// MenuBarExtra content can be dismantled and recreated frequently. Keeping the
/// session here prevents overlapping `startRunning`/`stopRunning` calls from
/// short-lived NSViews and allows the main-window and menu-bar layers to share
/// one camera stream.
@Observable
final class CameraPreviewController: @unchecked Sendable {
    @ObservationIgnored let session = AVCaptureSession()
    @MainActor private(set) var status: CameraPreviewStatus = .idle
    @MainActor private(set) var liveCameraID: String?
    @MainActor private(set) var focusPointCameraID: String?
    @MainActor private(set) var exposureFrame: PreviewExposureFrame?
    @MainActor private(set) var exposureUnavailable = false
    @MainActor @ObservationIgnored private var exposureRequestID: UUID?

    @ObservationIgnored private let sessionQueue = DispatchQueue(
        label: "com.lunaroja.cameracomposer.preview.session",
        qos: .userInitiated
    )
    @ObservationIgnored private let stateLock = NSLock()
    @ObservationIgnored private var isShuttingDown = false
    @ObservationIgnored private var consumers: [UUID: String] = [:]
    @ObservationIgnored private var pendingStop: DispatchWorkItem?
    @ObservationIgnored private var focusSearch: OpalFocusSearch?
    @ObservationIgnored private var exposureRequest: (cameraID: String, id: UUID)?
    @ObservationIgnored private var exposureSampler: PreviewExposureSampler?
    @ObservationIgnored private var exposureStreamID: UUID?
    @ObservationIgnored private var configuredDeviceID: String?
    @ObservationIgnored private var observedDevice: AVCaptureDevice?
    @ObservationIgnored private var deviceUsageObservation: NSKeyValueObservation?
    @ObservationIgnored private let observerBox = PreviewNotificationObserverBox()

    init() {
        session.beginConfiguration()
        if session.canSetSessionPreset(.medium) {
            // The menu-bar preview is small. Avoid running a 4K/4MP camera and
            // the macOS video-effects pipeline at full resolution for it.
            session.sessionPreset = .medium
        }
        session.commitConfiguration()

        observerBox.interruptionEnded = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.interruptionEndedNotification,
            object: session,
            queue: nil
        ) { [weak self] _ in
            self?.restartAfterInterruption()
        }

        observerBox.runtimeError = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: session,
            queue: nil
        ) { [weak self] notification in
            let error = notification.userInfo?[AVCaptureSessionErrorKey] as? Error
            print("[Preview] Capture runtime error: \(error?.localizedDescription ?? "unknown")")
            self?.restartAfterInterruption()
        }

        observerBox.interrupted = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.wasInterruptedNotification,
            object: session,
            queue: nil
        ) { [weak self] _ in
            print("[Preview] Capture interrupted")
            self?.yieldAfterInterruption()
        }
    }

    /// Registers or updates one visible preview surface.
    func attach(_ consumerID: UUID, cameraID: String) {
        stateLock.lock()
        guard !isShuttingDown else {
            stateLock.unlock()
            return
        }
        consumers[consumerID] = cameraID
        pendingStop?.cancel()
        pendingStop = nil
        stateLock.unlock()

        sessionQueue.async { [weak self] in
            self?.configureAndStart(cameraID: cameraID)
        }
    }

    func retryPreview() {
        sessionQueue.async { [weak self] in
            guard let self, let id = self.desiredCameraID else { return }
            self.releaseCaptureGraph(clearDeviceObservation: false)
            self.configureAndStart(cameraID: id)
        }
    }

    private func publish(_ status: CameraPreviewStatus, cameraID: String?, allowsFocusPoint: Bool = false) {
        Task { @MainActor [weak self] in
            guard let self, self.desiredCameraID == cameraID else { return }
            self.status = status
            self.liveCameraID = status == .live ? cameraID : nil
            self.focusPointCameraID = status == .live && allowsFocusPoint ? cameraID : nil
        }
    }

    /// Detaches a surface. The delayed stop absorbs rapid menu-popover
    /// close/reopen cycles without tearing down the camera graph each time.
    func detach(_ consumerID: UUID, immediately: Bool = false) {
        stateLock.lock()
        guard !isShuttingDown else {
            stateLock.unlock()
            return
        }
        consumers.removeValue(forKey: consumerID)
        let remainingCameraID = consumers.values.first

        if let remainingCameraID {
            stateLock.unlock()
            sessionQueue.async { [weak self] in
                self?.configureAndStart(cameraID: remainingCameraID)
            }
            return
        }

        pendingStop?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, !self.hasConsumers else { return }
            self.releaseCaptureGraph(clearDeviceObservation: true)
            self.publish(.idle, cameraID: nil)
        }
        pendingStop = workItem
        stateLock.unlock()

        if immediately {
            sessionQueue.async(execute: workItem)
        } else {
            sessionQueue.asyncAfter(deadline: .now() + 1.0, execute: workItem)
        }
    }

    /// Prevent pending callbacks from restarting capture, then wait for the
    /// camera input to be removed before AppKit exits the process.
    func shutdown() async {
        stateLock.withLock {
            isShuttingDown = true
            consumers.removeAll()
            pendingStop?.cancel()
            pendingStop = nil
        }
        await withCheckedContinuation { continuation in
            sessionQueue.async {
                self.exposureRequest = nil
                self.releaseCaptureGraph(clearDeviceObservation: true)
                continuation.resume()
            }
        }
    }

    private var hasConsumers: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return !consumers.isEmpty
    }

    private var desiredCameraID: String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return consumers.values.first
    }

    private func configureAndStart(cameraID: String, retry: Int = 0) {
        guard desiredCameraID == cameraID else { return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined:
            publish(.awaitingPermission, cameraID: cameraID)
            AVCaptureDevice.requestAccess(for: .video) { [weak self] _ in
                self?.sessionQueue.async { [weak self] in self?.configureAndStart(cameraID: cameraID) }
            }
            return
        case .authorized:
            break
        default:
            publish(.needsPermission, cameraID: cameraID)
            return
        }

        guard let device = AVCaptureDevice(uniqueID: cameraID), device.isConnected else {
            releaseCaptureGraph(clearDeviceObservation: true)
            retryStart(cameraID: cameraID, attempt: retry)
            return
        }

        observeExternalUse(of: device)

        // The controller preview is deliberately lower priority than Teams,
        // FaceTime, OBS, or any other application using the camera.
        guard !device.isInUseByAnotherApplication else {
            releaseCaptureGraph(clearDeviceObservation: false)
            publish(.busy, cameraID: cameraID)
            return
        }

        if configuredDeviceID != cameraID {
            releaseCaptureGraph(clearDeviceObservation: false)
            session.beginConfiguration()

            guard let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input) else {
                session.commitConfiguration()
                configuredDeviceID = nil
                retryStart(cameraID: cameraID, attempt: retry)
                return
            }

            session.addInput(input)
            session.commitConfiguration()
            configuredDeviceID = cameraID
        }

        if hasConsumers, !session.isRunning {
            publish(.waiting, cameraID: cameraID)
            session.startRunning()
        }
        if session.isRunning {
            publish(.live, cameraID: cameraID, allowsFocusPoint: focusMode(for: device) != nil)
            startExposureSamplingIfNeeded()
        } else {
            releaseCaptureGraph(clearDeviceObservation: false)
            retryStart(cameraID: cameraID, attempt: retry)
        }
    }

    /// Prefer the device's continuous mode so a focus point can guide its own autofocus loop.
    private func focusMode(for device: AVCaptureDevice) -> AVCaptureDevice.FocusMode? {
        guard device.isFocusPointOfInterestSupported else { return nil }
        if device.isFocusModeSupported(.continuousAutoFocus) { return .continuousAutoFocus }
        if device.isFocusModeSupported(.autoFocus) { return .autoFocus }
        return nil
    }

    func focus(at point: CGPoint, cameraID: String) async -> Bool {
        guard (0...1).contains(point.x), (0...1).contains(point.y) else { return false }
        return await withCheckedContinuation { continuation in
            sessionQueue.async { [self] in
                guard desiredCameraID == cameraID, configuredDeviceID == cameraID, session.isRunning,
                      let device = observedDevice, device.uniqueID == cameraID,
                      device.isConnected, !device.isInUseByAnotherApplication,
                      let mode = focusMode(for: device) else {
                    continuation.resume(returning: false)
                    return
                }
                do {
                    try device.lockForConfiguration()
                    defer { device.unlockForConfiguration() }
                    device.focusPointOfInterest = point
                    device.focusMode = mode
                    continuation.resume(returning: true)
                } catch {
                    continuation.resume(returning: false)
                }
            }
        }
    }

    func startFocusSampling(_ search: OpalFocusSearch, cameraID: String) async -> Bool {
        await withCheckedContinuation { continuation in
            sessionQueue.async { [self] in
                guard !search.isCancelled, focusSearch == nil, desiredCameraID == cameraID,
                      configuredDeviceID == cameraID, session.isRunning,
                      observedDevice?.isInUseByAnotherApplication == false else {
                    continuation.resume(returning: false)
                    return
                }
                stopExposureSampling()
                guard session.canAddOutput(search.output) else {
                    startExposureSamplingIfNeeded()
                    continuation.resume(returning: false)
                    return
                }
                session.addOutput(search.output)
                focusSearch = search
                continuation.resume(returning: true)
            }
        }
    }

    func stopFocusSampling(_ search: OpalFocusSearch) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sessionQueue.async { [self] in
                if focusSearch === search {
                    session.removeOutput(search.output)
                    focusSearch = nil
                    startExposureSamplingIfNeeded()
                }
                continuation.resume()
            }
        }
    }

    @MainActor
    func setExposureScopes(cameraID: String?) {
        let id = UUID()
        exposureRequestID = id
        exposureFrame = nil
        exposureUnavailable = false
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.stopExposureSampling()
            self.exposureRequest = cameraID.map { ($0, id) }
            self.startExposureSamplingIfNeeded()
        }
    }

    private func startExposureSamplingIfNeeded() {
        guard let request = exposureRequest, exposureSampler == nil, focusSearch == nil,
              desiredCameraID == request.cameraID, configuredDeviceID == request.cameraID, session.isRunning else { return }
        let streamID = UUID()
        let sampler = PreviewExposureSampler { [weak self] frame in
            self?.sessionQueue.async { [weak self] in
                guard let self, self.exposureStreamID == streamID else { return }
                self.publishExposure(frame, for: request.id)
            }
        }
        guard session.canAddOutput(sampler.output) else {
            publishExposure(nil, for: request.id, unavailable: true)
            return
        }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.addOutput(sampler.output)
        guard sampler.choosePixelFormat() else {
            session.removeOutput(sampler.output)
            publishExposure(nil, for: request.id, unavailable: true)
            return
        }
        exposureSampler = sampler
        exposureStreamID = streamID
    }

    private func stopExposureSampling() {
        guard let exposureSampler else { return }
        exposureStreamID = nil
        session.removeOutput(exposureSampler.output)
        self.exposureSampler = nil
        if let request = exposureRequest { publishExposure(nil, for: request.id) }
    }

    private func publishExposure(_ frame: PreviewExposureFrame?, for request: UUID, unavailable: Bool = false) {
        Task { @MainActor [weak self] in
            guard let self, self.exposureRequestID == request else { return }
            self.exposureFrame = frame
            self.exposureUnavailable = unavailable
        }
    }

    private func retryStart(cameraID: String, attempt: Int) {
        guard attempt < 2 else {
            publish(.unavailable, cameraID: cameraID)
            return
        }
        publish(.waiting, cameraID: cameraID)
        sessionQueue.asyncAfter(deadline: .now() + 0.5 * Double(attempt + 1)) { [weak self] in
            self?.configureAndStart(cameraID: cameraID, retry: attempt + 1)
        }
    }

    private func observeExternalUse(of device: AVCaptureDevice) {
        guard observedDevice !== device else { return }

        deviceUsageObservation = nil
        observedDevice = device
        deviceUsageObservation = device.observe(
            \.isInUseByAnotherApplication,
            options: [.new]
        ) { [weak self] device, change in
            let cameraID = device.uniqueID
            let isInUse = change.newValue ?? device.isInUseByAnotherApplication
            self?.sessionQueue.async { [weak self] in
                self?.externalUsageChanged(cameraID: cameraID, isInUse: isInUse)
            }
        }
    }

    private func externalUsageChanged(cameraID: String, isInUse: Bool) {
        guard observedDevice?.uniqueID == cameraID else { return }

        if isInUse {
            releaseCaptureGraph(clearDeviceObservation: false)
            publish(.busy, cameraID: cameraID)
        } else if let desiredCameraID {
            configureAndStart(cameraID: desiredCameraID)
        }
    }

    private func releaseCaptureGraph(clearDeviceObservation: Bool) {
        focusSearch?.cancel()
        if session.isRunning {
            session.stopRunning()
        }

        // stopRunning() alone keeps the AVCaptureDeviceInput (and therefore
        // the UVC device) retained. Removing every input releases the camera
        // for the higher-priority conferencing application.
        session.beginConfiguration()
        session.inputs.forEach { session.removeInput($0) }
        stopExposureSampling()
        if let focusSearch {
            session.removeOutput(focusSearch.output)
            self.focusSearch = nil
        }
        session.commitConfiguration()
        configuredDeviceID = nil

        if clearDeviceObservation {
            deviceUsageObservation = nil
            observedDevice = nil
        }
    }

    private func restartAfterInterruption() {
        sessionQueue.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, !self.session.isRunning, let cameraID = self.desiredCameraID else { return }
            guard self.observedDevice?.isConnected == true else {
                self.releaseCaptureGraph(clearDeviceObservation: true)
                return
            }
            self.releaseCaptureGraph(clearDeviceObservation: false)
            self.configureAndStart(cameraID: cameraID)
        }
    }

    private func yieldAfterInterruption() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.releaseCaptureGraph(clearDeviceObservation: false)
            if let id = self.desiredCameraID {
                self.publish(.waiting, cameraID: id)
            }
        }
    }
}

private final class PreviewNotificationObserverBox: @unchecked Sendable {
    var interrupted: NSObjectProtocol?
    var interruptionEnded: NSObjectProtocol?
    var runtimeError: NSObjectProtocol?

    deinit {
        if let interrupted { NotificationCenter.default.removeObserver(interrupted) }
        if let interruptionEnded { NotificationCenter.default.removeObserver(interruptionEnded) }
        if let runtimeError { NotificationCenter.default.removeObserver(runtimeError) }
    }
}

/// Live video preview for a selected camera using the shared capture session.
struct CameraPreviewView: NSViewRepresentable {
    @Environment(CameraPreviewController.self) private var previewController
    let cameraID: String?
    let releaseImmediatelyWhenRemoved: Bool
    let magnification: CGFloat
    let requiresActiveWindow: Bool
    let allowsTapToFocus: Bool
    let focusPointHandler: (@MainActor (CGPoint) async -> Bool)?

    init(cameraID: String?, releaseImmediatelyWhenRemoved: Bool = false,
         magnification: CGFloat = 1, requiresActiveWindow: Bool = true, allowsTapToFocus: Bool = false,
         focusPointHandler: (@MainActor (CGPoint) async -> Bool)? = nil) {
        self.cameraID = cameraID
        self.releaseImmediatelyWhenRemoved = releaseImmediatelyWhenRemoved
        self.magnification = magnification
        self.requiresActiveWindow = requiresActiveWindow
        self.allowsTapToFocus = allowsTapToFocus
        self.focusPointHandler = focusPointHandler
    }

    func makeNSView(context: Context) -> CameraPreviewNSView {
        CameraPreviewNSView(
            controller: previewController,
            releaseImmediatelyWhenRemoved: releaseImmediatelyWhenRemoved,
            requiresActiveWindow: requiresActiveWindow
        )
    }

    func updateNSView(_ nsView: CameraPreviewNSView, context: Context) {
        nsView.allowsTapToFocus = allowsTapToFocus
        nsView.focusPointHandler = focusPointHandler
        nsView.updateMagnification(magnification)
        nsView.updateDevice(cameraID)
    }

    static func dismantleNSView(_ nsView: CameraPreviewNSView, coordinator: ()) {
        nsView.detach()
    }
}

// MARK: - NSView

@MainActor
final class CameraPreviewNSView: NSView {
    private let consumerID = UUID()
    private let controller: CameraPreviewController
    private let releaseImmediatelyWhenRemoved: Bool
    private var currentDeviceID: String?
    private var isAttached = false
    private var isObservingApplication = false
    private weak var observedWindow: NSWindow?
    private let requiresActiveWindow: Bool
    private let previewLayer: AVCaptureVideoPreviewLayer
    private var magnification: CGFloat = 1
    var allowsTapToFocus = false
    var focusPointHandler: (@MainActor (CGPoint) async -> Bool)?
    private var focusMarker: Task<Void, Never>?
    private let focusRing = CAShapeLayer()

    init(controller: CameraPreviewController, releaseImmediatelyWhenRemoved: Bool,
         requiresActiveWindow: Bool) {
        self.controller = controller
        self.releaseImmediatelyWhenRemoved = releaseImmediatelyWhenRemoved
        self.requiresActiveWindow = requiresActiveWindow
        self.previewLayer = AVCaptureVideoPreviewLayer()
        super.init(frame: .zero)

        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true

        previewLayer.videoGravity = .resizeAspect
        previewLayer.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(previewLayer)
        focusRing.fillColor = nil
        focusRing.strokeColor = NSColor.white.cgColor
        focusRing.lineWidth = 2
        layer?.addSublayer(focusRing)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let width = bounds.width * magnification
        let height = bounds.height * magnification
        previewLayer.frame = CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2,
                                    width: width, height: height)
        CATransaction.commit()
    }

    override func mouseDown(with event: NSEvent) {
        let handler = focusPointHandler
        guard allowsTapToFocus, let cameraID = currentDeviceID,
              handler != nil || controller.focusPointCameraID == cameraID,
              let layer, previewLayer.connection?.isActive == true else {
            super.mouseDown(with: event)
            return
        }
        let local = convert(event.locationInWindow, from: nil)
        let layerPoint = previewLayer.convert(local, from: layer)
        let videoRect = previewLayer.layerRectConverted(fromMetadataOutputRect: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard videoRect.contains(layerPoint) else { return }
        let point = previewLayer.captureDevicePointConverted(fromLayerPoint: layerPoint)
        guard (0...1).contains(point.x), (0...1).contains(point.y) else { return }

        focusMarker?.cancel()
        let mark = CGRect(x: local.x - 17, y: local.y - 17, width: 34, height: 34)
        focusRing.path = CGPath(roundedRect: mark, cornerWidth: 5, cornerHeight: 5, transform: nil)
        focusMarker = Task { [weak self, controller] in
            let focused: Bool
            if let handler { focused = await handler(point) }
            else { focused = await controller.focus(at: point, cameraID: cameraID) }
            if focused { try? await Task.sleep(for: .seconds(1)) }
            guard !Task.isCancelled, let self, self.currentDeviceID == cameraID else { return }
            self.focusRing.path = nil
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeWindow(window)
        updatePresentationState()
    }

    func updateMagnification(_ value: CGFloat) {
        guard magnification != value else { return }
        magnification = value
        needsLayout = true
    }

    func updateDevice(_ deviceID: String?) {
        if deviceID != currentDeviceID {
            focusMarker?.cancel()
            focusRing.path = nil
            detachFromSession(immediately: false)
            currentDeviceID = deviceID
        }

        updatePresentationState()
    }

    func detach() {
        focusMarker?.cancel()
        focusRing.path = nil
        observeWindow(nil)
        detachFromSession(immediately: releaseImmediatelyWhenRemoved)
        currentDeviceID = nil
    }

    private func observeWindow(_ newWindow: NSWindow?) {
        if let observedWindow {
            NotificationCenter.default.removeObserver(
                self,
                name: NSWindow.didMiniaturizeNotification,
                object: observedWindow
            )
            NotificationCenter.default.removeObserver(
                self,
                name: NSWindow.didDeminiaturizeNotification,
                object: observedWindow
            )
            NotificationCenter.default.removeObserver(
                self,
                name: NSWindow.willCloseNotification,
                object: observedWindow
            )
            NotificationCenter.default.removeObserver(
                self,
                name: NSWindow.didBecomeKeyNotification,
                object: observedWindow
            )
            NotificationCenter.default.removeObserver(
                self,
                name: NSWindow.didResignKeyNotification,
                object: observedWindow
            )
        }

        observedWindow = newWindow
        guard let newWindow else {
            stopObservingApplication()
            return
        }

        startObservingApplication()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidMiniaturize),
            name: NSWindow.didMiniaturizeNotification,
            object: newWindow
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidDeminiaturize),
            name: NSWindow.didDeminiaturizeNotification,
            object: newWindow
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowWillClose),
            name: NSWindow.willCloseNotification,
            object: newWindow
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidBecomeKey),
            name: NSWindow.didBecomeKeyNotification,
            object: newWindow
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidResignKey),
            name: NSWindow.didResignKeyNotification,
            object: newWindow
        )
    }

    private func startObservingApplication() {
        guard !isObservingApplication else { return }
        isObservingApplication = true

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationDidBecomeActive),
            name: NSApplication.didBecomeActiveNotification,
            object: NSApp
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationDidResignActive),
            name: NSApplication.didResignActiveNotification,
            object: NSApp
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationDidBecomeActive),
            name: NSApplication.didUnhideNotification,
            object: NSApp
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationDidResignActive),
            name: NSApplication.didHideNotification,
            object: NSApp
        )
    }

    private func stopObservingApplication() {
        guard isObservingApplication else { return }
        isObservingApplication = false
        NotificationCenter.default.removeObserver(
            self,
            name: NSApplication.didBecomeActiveNotification,
            object: NSApp
        )
        NotificationCenter.default.removeObserver(
            self,
            name: NSApplication.didResignActiveNotification,
            object: NSApp
        )
        NotificationCenter.default.removeObserver(
            self,
            name: NSApplication.didUnhideNotification,
            object: NSApp
        )
        NotificationCenter.default.removeObserver(
            self,
            name: NSApplication.didHideNotification,
            object: NSApp
        )
    }

    private func updatePresentationState() {
        guard let deviceID = currentDeviceID,
              let window,
              !window.isMiniaturized,
              !NSApp.isHidden,
              !requiresActiveWindow || (window.isKeyWindow && NSApp.isActive) else {
            let shouldReleaseImmediately = window?.isMiniaturized == true || NSApp.isHidden ||
                (requiresActiveWindow && (window?.isKeyWindow == false || !NSApp.isActive))
            detachFromSession(immediately: shouldReleaseImmediately)
            return
        }

        guard !isAttached else { return }
        isAttached = true
        previewLayer.session = controller.session
        controller.attach(consumerID, cameraID: deviceID)
    }

    private func detachFromSession(immediately: Bool) {
        focusMarker?.cancel()
        focusRing.path = nil
        // Clear the layer even if this view never finished attaching (for
        // example, when it was created while its window was minimized).
        previewLayer.session = nil
        guard isAttached else { return }
        isAttached = false
        controller.detach(consumerID, immediately: immediately)
    }

    @objc private func windowDidMiniaturize(_ notification: Notification) {
        detachFromSession(immediately: true)
    }

    @objc private func windowDidDeminiaturize(_ notification: Notification) {
        updatePresentationState()
    }

    @objc private func windowWillClose(_ notification: Notification) {
        detachFromSession(immediately: true)
    }

    @objc private func windowDidBecomeKey(_ notification: Notification) {
        updatePresentationState()
    }

    @objc private func windowDidResignKey(_ notification: Notification) {
        updatePresentationState()
    }

    @objc private func applicationDidBecomeActive(_ notification: Notification) {
        updatePresentationState()
    }

    @objc private func applicationDidResignActive(_ notification: Notification) {
        updatePresentationState()
    }
}
