import SwiftUI
import AVFoundation
import Vision

enum ScanMode: String {
    /// barcodes and QR codes
    case code
    /// printed text, recognized with the Vision framework
    case text
}

/// Camera preview that reports detected barcodes/QR codes or - in text mode - shows every
/// recognized line of text as a frame on the camera image; tapping a frame reports its text.
/// While `paused` is true, nothing is reported.
struct BarcodeScannerView: UIViewControllerRepresentable {
    let mode: ScanMode
    let paused: Bool
    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> BarcodeScannerViewController {
        let controller = BarcodeScannerViewController()
        controller.onCode = onCode
        controller.mode = mode
        return controller
    }

    func updateUIViewController(_ controller: BarcodeScannerViewController, context: Context) {
        controller.onCode = onCode
        controller.paused = paused
        controller.mode = mode
    }
}

final class BarcodeScannerViewController: UIViewController,
    AVCaptureMetadataOutputObjectsDelegate, AVCaptureVideoDataOutputSampleBufferDelegate {

    var onCode: ((String) -> Void)?
    var paused = false {
        didSet { if paused { clearTextFrames() } }
    }
    var mode: ScanMode = .code {
        didSet { if mode != oldValue { applyMode() } }
    }

    /// minimum time between two text recognitions (seconds)
    private let recognitionInterval: CFTimeInterval = 0.35

    private let captureSession = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "systems.sieber.RemotePointer.scanner")
    private let videoQueue = DispatchQueue(label: "systems.sieber.RemotePointer.scanner.video")
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var metadataOutput: AVCaptureMetadataOutput?
    private var videoOutput: AVCaptureVideoDataOutput?
    private var configured = false

    // text mode state; only accessed on the video queue
    private var recognitionRunning = false
    private var lastRecognition: CFTimeInterval = 0
    // text mode state; only accessed on the main queue
    /// while the user touches a text frame, the frames are not replaced (the tapped frame could disappear)
    private var interacting = false
    private let textOverlay = UIView()

    private lazy var messageLabel: UILabel = {
        let label = UILabel()
        label.numberOfLines = 0
        label.textAlignment = .center
        label.textColor = .secondaryLabel
        label.text = String(localized: "camera_access_denied")
        label.translatesAutoresizingMaskIntoConstraints = false
        label.isHidden = true
        return label
    }()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        textOverlay.frame = view.bounds
        textOverlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        textOverlay.backgroundColor = .clear
        view.addSubview(textOverlay)

        view.addSubview(messageLabel)
        NSLayoutConstraint.activate([
            messageLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            messageLabel.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            messageLabel.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
        ])

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    if granted { self.configureSession() } else { self.showAccessDenied() }
                }
            }
        default:
            showAccessDenied()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
        updateOrientation()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        startRunning()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let session = captureSession
        sessionQueue.async {
            if session.isRunning { session.stopRunning() }
        }
    }

    private func showAccessDenied() {
        view.backgroundColor = .systemBackground
        messageLabel.isHidden = false
    }

    private func configureSession() {
        guard !configured,
              let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              captureSession.canAddInput(input) else {
            if !configured { showAccessDenied() }
            return
        }
        configured = true

        captureSession.beginConfiguration()
        captureSession.addInput(input)

        let metadataOutput = AVCaptureMetadataOutput()
        if captureSession.canAddOutput(metadataOutput) {
            captureSession.addOutput(metadataOutput)
            metadataOutput.setMetadataObjectsDelegate(self, queue: .main)
            self.metadataOutput = metadataOutput
        }

        // frames for the text recognition
        let videoOutput = AVCaptureVideoDataOutput()
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        if captureSession.canAddOutput(videoOutput) {
            captureSession.addOutput(videoOutput)
            self.videoOutput = videoOutput
        }
        captureSession.commitConfiguration()

        if (try? device.lockForConfiguration()) != nil {
            if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            device.unlockForConfiguration()
        }

        let layer = AVCaptureVideoPreviewLayer(session: captureSession)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.insertSublayer(layer, at: 0)
        previewLayer = layer

        updateOrientation()
        applyMode()
        startRunning()
    }

    private func startRunning() {
        guard configured else { return }
        let session = captureSession
        sessionQueue.async {
            if !session.isRunning { session.startRunning() }
        }
    }

    /// Preview and the frames for the text recognition are delivered upright,
    /// so that recognized boxes can be mapped directly onto the preview.
    private func updateOrientation() {
        let orientation: AVCaptureVideoOrientation =
            view.window?.windowScene?.interfaceOrientation == .portraitUpsideDown ? .portraitUpsideDown : .portrait
        if let connection = previewLayer?.connection, connection.isVideoOrientationSupported {
            connection.videoOrientation = orientation
        }
        if let connection = videoOutput?.connection(with: .video), connection.isVideoOrientationSupported {
            connection.videoOrientation = orientation
        }
    }

    private func applyMode() {
        guard configured else { return }
        // only detect codes in code mode
        if let metadataOutput {
            let wanted: [AVMetadataObject.ObjectType] = [
                .qr, .ean8, .ean13, .upce, .code39, .code39Mod43, .code93, .code128,
                .pdf417, .aztec, .dataMatrix, .itf14, .interleaved2of5, .codabar,
            ]
            metadataOutput.metadataObjectTypes = mode == .code
                ? wanted.filter { metadataOutput.availableMetadataObjectTypes.contains($0) }
                : []
        }
        if mode == .text {
            videoOutput?.setSampleBufferDelegate(self, queue: videoQueue)
        } else {
            videoOutput?.setSampleBufferDelegate(nil, queue: nil)
            clearTextFrames()
        }
    }

    private func report(_ text: String) {
        guard !paused else { return }
        paused = true
        onCode?(text)
    }

    // MARK: - Code mode

    func metadataOutput(_ output: AVCaptureMetadataOutput,
                        didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard mode == .code,
              let code = metadataObjects
                .compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue })
                .first else { return }
        report(code)
    }

    // MARK: - Text mode

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        // throttle: text recognition is expensive, a few results per second are enough
        let now = CACurrentMediaTime()
        guard !recognitionRunning, now - lastRecognition >= recognitionInterval,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        recognitionRunning = true
        lastRecognition = now

        let imageSize = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        let request = VNRecognizeTextRequest { [weak self] request, _ in
            let lines: [(text: String, box: CGRect)] = (request.results as? [VNRecognizedTextObservation] ?? [])
                .compactMap { observation in
                    guard let candidate = observation.topCandidates(1).first, candidate.confidence >= 0.3 else { return nil }
                    let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                    return text.isEmpty ? nil : (text: text, box: observation.boundingBox)
                }
            DispatchQueue.main.async {
                self?.showTextFrames(lines, imageSize: imageSize)
            }
        }
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        // serial numbers etc. are no words - "correcting" them would change them
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.02

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            print("Text recognition failed: \(error)")
        }
        recognitionRunning = false
    }

    /// Converts a normalized Vision box (origin bottom left) of the upright camera image
    /// into view coordinates of the preview (aspect fill).
    private func viewRect(forNormalizedBox box: CGRect, imageSize: CGSize) -> CGRect {
        let bounds = previewLayer?.frame ?? view.bounds
        let scale = max(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let scaledWidth = imageSize.width * scale
        let scaledHeight = imageSize.height * scale
        let offsetX = (bounds.width - scaledWidth) / 2
        let offsetY = (bounds.height - scaledHeight) / 2
        return CGRect(
            x: bounds.minX + offsetX + box.minX * scaledWidth,
            y: bounds.minY + offsetY + (1 - box.maxY) * scaledHeight,
            width: box.width * scaledWidth,
            height: box.height * scaledHeight
        )
    }

    private func showTextFrames(_ lines: [(text: String, box: CGRect)], imageSize: CGSize) {
        guard mode == .text, !paused, !interacting else { return }
        clearTextFrames()
        for line in lines {
            let frame = viewRect(forNormalizedBox: line.box, imageSize: imageSize).insetBy(dx: -4, dy: -4)
            // ignore text outside of the cropped preview
            guard textOverlay.bounds.intersects(frame) else { continue }
            let button = TextFrameButton(type: .custom)
            button.frame = frame
            button.layer.borderColor = UIColor.systemGreen.cgColor
            button.layer.borderWidth = 2
            button.layer.cornerRadius = 4
            button.backgroundColor = UIColor.systemGreen.withAlphaComponent(0.2)
            button.accessibilityLabel = line.text
            button.addTarget(self, action: #selector(textFrameTouchDown(_:)), for: .touchDown)
            button.addTarget(self, action: #selector(textFrameTouchCancel(_:)), for: [.touchUpOutside, .touchCancel])
            button.onTap = { [weak self] in
                self?.interacting = false
                self?.report(line.text)
            }
            textOverlay.addSubview(button)
        }
    }

    @objc private func textFrameTouchDown(_ sender: UIButton) {
        interacting = true
        sender.backgroundColor = UIColor.systemGreen.withAlphaComponent(0.5)
    }

    @objc private func textFrameTouchCancel(_ sender: UIButton) {
        interacting = false
        sender.backgroundColor = UIColor.systemGreen.withAlphaComponent(0.2)
    }

    private func clearTextFrames() {
        textOverlay.subviews.forEach { $0.removeFromSuperview() }
    }
}

/// Button for a recognized line of text.
private final class TextFrameButton: UIButton {
    var onTap: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        addTarget(self, action: #selector(tapped), for: .touchUpInside)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        addTarget(self, action: #selector(tapped), for: .touchUpInside)
    }

    @objc private func tapped() {
        onTap?()
    }
}
