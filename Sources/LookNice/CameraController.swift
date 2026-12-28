import AVFoundation
import AppKit

protocol CameraFrameReceiver: AnyObject {
    func cameraController(_ controller: CameraController, didOutput sampleBuffer: CMSampleBuffer)
}

/// Why the feed has no frames, so the UI can explain instead of showing black.
enum CameraFeedState {
    /// Session asked to run (or the permission prompt is up); no frame yet.
    case starting
    case running
    /// Permission denied or restricted (parental controls / MDM).
    case accessDenied
    /// Session should be running but frames stopped arriving (device yanked,
    /// permission revoked mid-run, etc.).
    case stalled
}

final class CameraController: NSObject {
    let session = AVCaptureSession()
    private let videoOutputQueue = DispatchQueue(label: "looknice.camera.output")
    private let videoOutput = AVCaptureVideoDataOutput()
    private var currentInput: AVCaptureDeviceInput?
    /// Chosen before the camera was allowed, to be opened once it is.
    private var pendingDevice: AVCaptureDevice?

    weak var frameReceiver: CameraFrameReceiver?

    /// Fired on the main queue whenever the feed's availability changes.
    var onFeedStateChange: ((CameraFeedState) -> Void)?

    // Stall watchdog: lastFrameTime is written on the camera queue, read on the
    // main queue by the watchdog timer; guarded by the lock below.
    private let stateLock = NSLock()
    private var lastFrameTime: CFAbsoluteTime = 0
    private var shouldBeRunning = false
    private var reportedState: CameraFeedState = .starting
    private var stallWatchdog: Timer?
    private let stallThreshold: CFAbsoluteTime = 3.0

    init(preferredDevice: AVCaptureDevice? = nil) {
        super.init()
        configureOutput()
        let device = preferredDevice ?? AVCaptureDevice.default(for: .video)
        if let device {
            setInput(device: device)
        }
    }

    private func configureOutput() {
        session.beginConfiguration()
        session.sessionPreset = .high

        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: videoOutputQueue)
        if session.canAddOutput(videoOutput) {
            session.addOutput(videoOutput)
        }

        session.commitConfiguration()
    }

    /// Swaps the active capture device without tearing down the session, so it can
    /// be called live when a preferred camera connects/disconnects.
    func reconfigure(device: AVCaptureDevice) {
        // A camera unplugged and plugged back in keeps its ID, but the old input
        // is dead and has to be replaced.
        if let current = currentInput?.device, current.uniqueID == device.uniqueID, current.isConnected { return }
        setInput(device: device)
    }

    private func setInput(device: AVCaptureDevice) {
        // Merely creating an input makes macOS show the permission prompt, which
        // would jump in front of the welcome screen's explanation of it.
        guard Self.isAllowed else {
            pendingDevice = device
            return
        }
        pendingDevice = nil
        guard let newInput = try? AVCaptureDeviceInput(device: device) else { return }

        session.beginConfiguration()
        let previousInput = currentInput
        if let previousInput {
            session.removeInput(previousInput)
        }
        if session.canAddInput(newInput) {
            session.addInput(newInput)
            currentInput = newInput
        } else if let previousInput, session.canAddInput(previousInput) {
            // The new device was rejected — restore the old input rather than
            // leaving the session with no input at all (a permanently dead feed).
            session.addInput(previousInput)
        } else {
            currentInput = nil
        }

        if let connection = videoOutput.connection(with: .video), connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
        session.commitConfiguration()
    }

    /// Nobody has been asked for the camera yet.
    static var needsPermission: Bool { AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined }
    static var isAllowed: Bool { AVCaptureDevice.authorizationStatus(for: .video) == .authorized }

    /// Shows the macOS camera prompt. The answer comes back on the main queue.
    static func requestAccess(_ completion: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .video) { granted in
            DispatchQueue.main.async { completion(granted) }
        }
    }

    func start() {
        guard Self.isAllowed else {
            reportFeedState(.accessDenied)
            return
        }
        if let pendingDevice {
            setInput(device: pendingDevice)
        }
        startSession()
    }

    private func startSession() {
        stateLock.lock()
        shouldBeRunning = true
        lastFrameTime = CFAbsoluteTimeGetCurrent()
        stateLock.unlock()

        videoOutputQueue.async { [weak self] in
            self?.session.startRunning()
        }
        DispatchQueue.main.async { [weak self] in
            self?.startStallWatchdog()
        }
        // .running is only ever reported by an actual frame arriving.
        reportFeedState(.starting)
    }

    func stop() {
        stateLock.lock()
        shouldBeRunning = false
        stateLock.unlock()

        DispatchQueue.main.async { [weak self] in
            self?.stallWatchdog?.invalidate()
            self?.stallWatchdog = nil
        }
        videoOutputQueue.async { [weak self] in
            self?.session.stopRunning()
        }
    }

    /// Blocking stop for app termination, so the camera indicator light never
    /// outlives the app.
    func stopSync() {
        stateLock.lock()
        shouldBeRunning = false
        stateLock.unlock()

        stallWatchdog?.invalidate()
        stallWatchdog = nil
        videoOutputQueue.sync { [weak self] in
            self?.session.stopRunning()
        }
    }

    // MARK: - Stall detection

    private func startStallWatchdog() {
        stallWatchdog?.invalidate()
        stallWatchdog = Timer.scheduledTimer(withTimeInterval: stallThreshold, repeats: true) { [weak self] _ in
            self?.checkForStall()
        }
    }

    private func checkForStall() {
        stateLock.lock()
        let running = shouldBeRunning
        let sinceLastFrame = CFAbsoluteTimeGetCurrent() - lastFrameTime
        stateLock.unlock()

        guard running, sinceLastFrame > stallThreshold else { return }
        reportFeedState(.stalled)
    }

    private func reportFeedState(_ state: CameraFeedState) {
        stateLock.lock()
        let changed = reportedState != state
        reportedState = state
        stateLock.unlock()
        guard changed else { return }

        DispatchQueue.main.async { [weak self] in
            self?.onFeedStateChange?(state)
        }
    }
}

extension CameraController: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        stateLock.lock()
        lastFrameTime = CFAbsoluteTimeGetCurrent()
        let isFirstFrame = reportedState != .running && shouldBeRunning
        stateLock.unlock()
        if isFirstFrame {
            reportFeedState(.running)
        }
        frameReceiver?.cameraController(self, didOutput: sampleBuffer)
    }
}
