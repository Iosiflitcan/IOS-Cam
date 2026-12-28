import AVFoundation
import Combine
import UIKit
import UniformTypeIdentifiers

final class StateBox {
    private let lock = NSLock()
    private var value: [String: Any] = [:]
    func set(_ newValue: [String: Any]) { lock.lock(); value = newValue; lock.unlock() }
    func get() -> [String: Any] { lock.lock(); defer { lock.unlock() }; return value }
}

/// All capture and writer operations run on captureQueue.
final class CameraEngine: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate,
                          AVCaptureAudioDataOutputSampleBufferDelegate, AVAssetWriterDelegate {
    let session = AVCaptureSession()
    let state = StateBox()
    let frames = FrameHub()
    private let captureQueue = DispatchQueue(label: "ioscamera.capture", qos: .userInitiated)
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private var input: AVCaptureDeviceInput?
    private var devices: [AVCaptureDevice] = []
    private var writer: AVAssetWriter?
    private var videoWriter: AVAssetWriterInput?
    private var audioWriter: AVAssetWriterInput?
    private var writerStarted = false
    private var audioAvailable = false
    private var ready = false
    private var live = false
    private var blank = false
    private var cameraID = ""
    private var width = 1920, height = 1080, fps = 30
    private var zoom: CGFloat = 1
    private var iso: Float = 0
    private var shutter: Double = 0
    private var focus: Float = -1
    private var torch = false
    private var message = "Permite accesul la cameră."
    private var lastPublish = 0.0
    @Published private(set) var ui: [String: Any] = [:]

    func start() {
        AVCaptureDevice.requestAccess(for: .video) { [weak self] allowed in
            guard let self = self else { return }
            guard allowed else { self.captureQueue.async { self.message = "Accesul la cameră este refuzat."; self.publish() }; return }
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] audio in
                guard let self = self else { return }
                self.captureQueue.async { self.configureInitial(audio: audio) }
            }
        }
    }
    func resume() {
        captureQueue.async { if self.ready && !self.session.isRunning { self.session.startRunning(); self.publish() } }
    }
    func suspend() {
        captureQueue.async {
            self.live = false; self.resetWriter()
            if self.session.isRunning { self.session.stopRunning() }
            self.publish()
        }
    }

    private func configureInitial(audio: Bool) {
        guard !ready else { return }
        devices = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera, .builtInTrueDepthCamera], mediaType: .video, position: .unspecified).devices
        guard let first = devices.first(where: { $0.position == .back && $0.deviceType == .builtInTripleCamera }) ??
            devices.first(where: { $0.position == .back && $0.deviceType == .builtInDualWideCamera }) ??
            devices.first(where: { $0.position == .back && $0.deviceType == .builtInWideAngleCamera }) ?? devices.first else {
            message = "Nicio cameră disponibilă."; publish(); return
        }
        if audio {
            try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .videoRecording, options: [.defaultToSpeaker, .allowBluetooth])
            try? AVAudioSession.sharedInstance().setActive(true)
        }
        do {
            try configure(device: first, width: width, height: height, fps: fps, audio: audio)
            session.startRunning(); ready = true; message = "Cameră pregătită."; publish()
        } catch { message = error.localizedDescription; publish() }
    }

    private func supports(_ device: AVCaptureDevice, _ w: Int, _ h: Int, _ rate: Int) -> AVCaptureDevice.Format? {
        device.formats.first { format in
            let d = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return Int(d.width) == w && Int(d.height) == h && format.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= Double(rate) && $0.maxFrameRate >= Double(rate)
            }
        }
    }

    private func configure(device: AVCaptureDevice, width w: Int, height h: Int, fps rate: Int, audio: Bool) throws {
        guard let format = supports(device, w, h, rate) else { throw failure("Formatul nu este disponibil pe această cameră.") }
        let next = try AVCaptureDeviceInput(device: device)
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.inputs.forEach { session.removeInput($0) }
        session.outputs.forEach { session.removeOutput($0) }
        session.sessionPreset = .inputPriority
        guard session.canAddInput(next) else { throw failure("Intrarea video nu poate fi adăugată.") }
        session.addInput(next); input = next
        try device.lockForConfiguration()
        device.activeFormat = format
        let duration = CMTime(value: 1, timescale: Int32(rate))
        device.activeVideoMinFrameDuration = duration; device.activeVideoMaxFrameDuration = duration
        device.unlockForConfiguration()
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        videoOutput.setSampleBufferDelegate(self, queue: captureQueue)
        guard session.canAddOutput(videoOutput) else { throw failure("Ieșirea video nu este disponibilă.") }
        session.addOutput(videoOutput)
        if let c = videoOutput.connection(with: .video) {
            if c.isVideoOrientationSupported { c.videoOrientation = .landscapeRight }
            if c.isVideoMirroringSupported { c.automaticallyAdjustsVideoMirroring = false; c.isVideoMirrored = false }
        }
        audioAvailable = false
        if audio, let mic = AVCaptureDevice.default(for: .audio), let micInput = try? AVCaptureDeviceInput(device: mic), session.canAddInput(micInput) {
            session.addInput(micInput)
            audioOutput.setSampleBufferDelegate(self, queue: captureQueue)
            if session.canAddOutput(audioOutput) { session.addOutput(audioOutput); audioAvailable = true }
        }
        cameraID = device.uniqueID; width = w; height = h; fps = rate
        zoom = 1; iso = 0; shutter = 0; focus = -1; torch = false
    }

    private func failure(_ text: String) -> NSError { NSError(domain: "IOSCamera", code: 1, userInfo: [NSLocalizedDescriptionKey: text]) }

    func command(_ action: String, _ body: [String: Any], completion: @escaping (String?) -> Void) {
        captureQueue.async {
            do {
                switch action {
                case "direct":
                    let enabled = body["enabled"] as? Bool ?? false
                    if enabled && !self.ready { throw self.failure("Camera nu este pregătită.") }
                    if enabled != self.live { self.live = enabled; self.resetWriter(); self.message = enabled ? "Camera IP pornită." : "Camera IP oprită." }
                case "screen": self.blank = body["blank"] as? Bool ?? false
                case "config": try self.apply(body)
                case "reset": try self.apply(["zoom": 1.0, "iso": 0, "shutter": 0, "focus": -1, "torch": false])
                default: throw self.failure("Comandă necunoscută.")
                }
                self.publish(); completion(nil)
            } catch { self.message = error.localizedDescription; self.publish(); completion(error.localizedDescription) }
        }
    }

    private func apply(_ values: [String: Any]) throws {
        guard ready, var device = input?.device else { throw failure("Camera nu este pregătită.") }
        let id = values["camera"] as? String ?? cameraID
        let w = values["width"] as? Int ?? width, h = values["height"] as? Int ?? height, rate = values["fps"] as? Int ?? fps
        if id != cameraID || w != width || h != height || rate != fps {
            guard !live else { throw failure("Oprește Camera IP înainte de schimbarea formatului.") }
            guard let target = devices.first(where: { $0.uniqueID == id }) else { throw failure("Cameră necunoscută.") }
            try configure(device: target, width: w, height: h, fps: rate, audio: audioAvailable)
            device = target
        }
        let z = CGFloat(values["zoom"] as? Double ?? Double(zoom))
        let i = Float(values["iso"] as? Double ?? Double(iso))
        let s = values["shutter"] as? Double ?? shutter
        let f = Float(values["focus"] as? Double ?? Double(focus))
        let t = values["torch"] as? Bool ?? torch
        let format = device.activeFormat
        guard z.isFinite, z >= device.minAvailableVideoZoomFactor, z <= device.maxAvailableVideoZoomFactor,
              i.isFinite, s.isFinite, f.isFinite, f >= -1, f <= 1 else { throw failure("Valori de cameră invalide.") }
        if i > 0 || s > 0 {
            guard device.isExposureModeSupported(.custom), i >= format.minISO, i <= format.maxISO,
                  s >= CMTimeGetSeconds(format.minExposureDuration), s <= min(CMTimeGetSeconds(format.maxExposureDuration), 1 / Double(fps)) else {
                throw failure("ISO sau expunerea depășește limitele camerei.")
            }
        } else if i != 0 || s != 0 { throw failure("ISO și expunerea se setează împreună.") }
        guard !t || device.hasTorch else { throw failure("Lanterna nu este disponibilă.") }
        guard f < 0 || device.isLockingFocusWithCustomLensPositionSupported else { throw failure("Focusul manual nu este disponibil.") }
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        device.videoZoomFactor = z
        if i > 0 { device.setExposureModeCustom(duration: CMTime(seconds: s, preferredTimescale: 1_000_000), iso: i, completionHandler: nil) }
        else if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
        if f >= 0 && device.isLockingFocusWithCustomLensPositionSupported {
            device.setFocusModeLocked(lensPosition: f, completionHandler: nil)
        } else if f < 0 && device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
        if device.hasTorch && device.isTorchModeSupported(t ? .on : .off) { device.torchMode = t ? .on : .off }
        zoom = z; iso = i; shutter = s; focus = f; torch = t
    }

    private func publish() {
        let device = input?.device
        let cams: [[String: Any]] = devices.map { d in
            var modes = [[String: Int]]()
            for (w,h) in [(1920,1080),(3840,2160)] { for rate in [30,60] where supports(d,w,h,rate) != nil {
                modes.append(["width":w,"height":h,"fps":rate])
            } }
            let fmt = d.activeFormat
            return ["id":d.uniqueID,"label":d.localizedName,"zoomMin":Double(d.minAvailableVideoZoomFactor),
                    "zoomMax":Double(d.maxAvailableVideoZoomFactor),"isoMin":Double(fmt.minISO),"isoMax":Double(fmt.maxISO),
                    "shutterMin":CMTimeGetSeconds(fmt.minExposureDuration),"shutterMax":CMTimeGetSeconds(fmt.maxExposureDuration),
                    "torch":d.hasTorch,"manualFocus":d.isLockingFocusWithCustomLensPositionSupported,
                    "manualExposure":d.isExposureModeSupported(.custom),"modes":modes]
        }
        let config: [String: Any] = ["camera":cameraID,"width":width,"height":height,"fps":fps,"zoom":Double(zoom),
                                    "iso":Double(iso),"shutter":shutter,"focus":Double(focus),"torch":torch]
        let snapshot: [String: Any] = ["config":config,"cameras":cams,"direct":live,"screenBlank":blank,
            "sensorIso":Double(device?.iso ?? 0),"sensorShutter":CMTimeGetSeconds(device?.exposureDuration ?? .zero),"message":message]
        state.set(snapshot)
        DispatchQueue.main.async { self.ui = snapshot }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastPublish > 1 { lastPublish = now; publish() }
        guard live, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if output === videoOutput && writer == nil { makeWriter(at: pts) }
        guard let writer = writer, writer.status == .writing, writerStarted else { return }
        let target = output === videoOutput ? videoWriter : audioWriter
        if let target = target, target.isReadyForMoreMediaData { _ = target.append(sampleBuffer) }
        if writer.status == .failed { message = writer.error?.localizedDescription ?? "Eroare de codare."; live = false; resetWriter(); publish() }
    }

    private func makeWriter(at time: CMTime) {
        let w = AVAssetWriter(contentType: UTType(AVFileType.mp4.rawValue)!)
        w.outputFileTypeProfile = .mpeg4AppleHLS
        w.preferredOutputSegmentInterval = CMTime(seconds: 1, preferredTimescale: 600)
        w.initialSegmentStartTime = time; w.delegate = self
        let settings: [String: Any] = [AVVideoCodecKey:AVVideoCodecType.h264, AVVideoWidthKey:width, AVVideoHeightKey:height,
            AVVideoCompressionPropertiesKey:[AVVideoAverageBitRateKey:width == 3840 ? 20_000_000 : 6_000_000,
                AVVideoExpectedSourceFrameRateKey:fps, AVVideoMaxKeyFrameIntervalKey:fps]]
        let v = AVAssetWriterInput(mediaType: .video, outputSettings: settings); v.expectsMediaDataInRealTime = true
        guard w.canAdd(v) else { live = false; message = "Encoder video indisponibil."; publish(); return }
        w.add(v); videoWriter = v
        if audioAvailable {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey:kAudioFormatMPEG4AAC,
                AVSampleRateKey:48000, AVNumberOfChannelsKey:1, AVEncoderBitRateKey:128000])
            a.expectsMediaDataInRealTime = true
            if w.canAdd(a) { w.add(a); audioWriter = a }
        }
        writer = w
        guard w.startWriting() else { message = w.error?.localizedDescription ?? "Codarea a eșuat."; live = false; resetWriter(); publish(); return }
        w.startSession(atSourceTime: time); writerStarted = true
    }

    private func resetWriter() {
        if writer?.status == .writing { writer?.cancelWriting() }
        writer = nil; videoWriter = nil; audioWriter = nil; writerStarted = false; frames.reset()
    }

    func assetWriter(_ writer: AVAssetWriter, didOutputSegmentData segmentData: Data,
                     segmentType: AVAssetSegmentType, segmentReport: AVAssetSegmentReport?) {
        frames.push(segmentData, initialization: segmentType == .initialization)
    }
}
