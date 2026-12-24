import Flutter
import UIKit
import AVFoundation
import AVKit
import Speech
import Photos
import CoreMedia
import CoreVideo
import AudioToolbox
import CoreLocation

/// 原生采集 / 识别侧抛出的错误：code 与 message 都会透传给 Dart，details 携带辅助数据（如候选语种列表）。
struct CaptureEngineError: Error {
    let code: String
    let message: String
    let details: Any?

    init(code: String, message: String, details: Any? = nil) {
        self.code = code
        self.message = message
        self.details = details
    }
}

/// 语种解析结果。
private struct ResolvedLocale {
    let identifier: String
    let onDevice: Bool
    let displayName: String
}

/// 自拍提词原生引擎：
/// - 前置相机视频 + 麦克风音频共用同一个 `AVCaptureSession`；
/// - 视频经 `AVAssetWriter` 写 H.264/AAC 的 .mp4；
/// - 音频一路写 mp4 音轨，另一路经 `AVAudioConverter` 转 16k/Int16 PCM，
///   喂给 `SFSpeechAudioBufferRecognitionRequest` 做流式识别（partial results）；
/// - 识别语种跟随系统首选语言，每次启动识别重新解析，不写死单一语言；
/// - 全 App 只有本引擎占用 `AVAudioSession`，识别器不另起音频会话。
/// 一次性取当前地名（城市名，如“怡保城”）：定位一次 + 反查，8 秒超时。
/// 只在用户点“保存”后调用；定位权限拒绝 / 定位服务关闭 / 反查不到时
/// 返回 nil，不打断保存。地名优先取 locality（城市），其次 subLocality、
/// administrativeArea（省 / 州）、country。
final class PlaceNameFetcher: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private let geocoder = CLGeocoder()
    private var completion: ((String?) -> Void)?
    private var finished = false
    private var timer: DispatchWorkItem?

    func fetch(completion: @escaping (String?) -> Void) {
        self.completion = completion
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        // 8 秒拿不到就放弃，不让保存一直等。
        let work = DispatchWorkItem { [weak self] in self?.finish(nil) }
        timer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: work)
        let status = manager.authorizationStatus
        if status == .notDetermined {
            // 弹定位权限框；用户点了允许后在 didChangeAuthorization 里再定位。
            manager.requestWhenInUseAuthorization()
        } else if status == .authorizedWhenInUse || status == .authorizedAlways {
            manager.requestLocation()
        } else {
            finish(nil)
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        if status == .authorizedWhenInUse || status == .authorizedAlways {
            manager.requestLocation()
        } else if status == .denied || status == .restricted {
            finish(nil)
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { finish(nil); return }
        geocoder.reverseGeocodeLocation(location) { [weak self] placemarks, _ in
            guard let self = self else { return }
            let place = placemarks?.first
            let name = place?.locality ?? place?.subLocality ?? place?.administrativeArea ?? place?.country
            self.finish(name)
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        finish(nil)
    }

    private func finish(_ name: String?) {
        guard !finished else { return }
        finished = true
        timer?.cancel()
        timer = nil
        completion?(name)
        completion = nil
    }
}

final class PromptCaptureEngine: NSObject {
    static let shared = PromptCaptureEngine()

    private let sessionQueue = DispatchQueue(label: "prompt.capture.session", qos: .userInitiated)
    private let outputQueue = DispatchQueue(label: "prompt.capture.output", qos: .userInitiated)
    private var fastSpeechInput: ((AVAudioPCMBuffer) -> Void)?
    private var finishFastSpeech: (() -> Void)?
    private var fastSpeechTask: Task<Void, Never>?
    private var fastSpeechGeneration = 0
    /// 语种匹配 / 识别器创建放到该串行后台队列，避免阻塞主线程。
    private let localeQueue = DispatchQueue(label: "prompt.capture.locale", qos: .userInitiated)
    private var cachedSupportedLocales: Set<Locale>?
    private var cachedLocaleKey: [String]?
    private var cachedResolved: ResolvedLocale?

    private var session: AVCaptureSession?
    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var videoOutput: AVCaptureVideoDataOutput?
    /// 镜像偏好：看到什么录什么，预览与录进文件的画面一致（前置才镜像）。
    private var mirrorPreference = true
    private var audioOutput: AVCaptureAudioDataOutput?

    private var writer: AVAssetWriter?
    private var videoWriterInput: AVAssetWriterInput?
    private var audioWriterInput: AVAssetWriterInput?
    private var writerStarted = false
    /// 录制开始时先丢掉的帧数：按下录制那一刻改了连接旋转/镜像，
    /// 紧跟着的头几帧是黑的，写进文件就是首帧黑画面。
    private var warmupFramesLeft = 0
    private var recording = false
    /// 纯音频录制进行中（与录像互斥）。
    private var audioRecording = false
    private var recordStartDate: Date?
    private var outputURL: URL?

    /// 分段录：暂停结束当前段、继续新起一段、停止时拼成一个文件。
    /// 录像与录音互斥，分段状态共用一套。
    private var paused = false
    private var segmentURLs: [URL] = []
    private var segmentDurations: [Double] = []
    private var segmentStartDate: Date?
    /// 录像开始时锁定的竖屏标志，续录建新 writer 时沿用。
    private var recordPortrait = false

    private var recognizer: SFSpeechRecognizer?
    /// Dart 侧指定的识别语种覆盖（BCP-47）；nil 为跟随系统。
    private var localeOverride: String?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var recognitionRenewalTimer: Timer?
    private var recognitionStartAt: Date?
    private var recognitionBufferCount = 0
    private var recognitionTapCount = 0
    private var recognitionResultCount = 0
    private var recognitionLastErrorDomain: String?
    private var recognitionLastErrorCode: Int?
    private var recognitionLastErrorDesc: String?
    private var recognitionFormatLogged = false
    private var firstPartialEmitted = false
    private var recognizing = false
    // 电平表从录像采集的 PCM 样本计算，每 50ms 更新一次。
    private var lastLevelEmitAt: Date = Date(timeIntervalSince1970: 0)
    /// 收尾流程：endAudio 后先等 final / 错误，超时兜底，再 cancel 清理。
    private var recognitionStopAt: Date?
    private var recognitionCleanedUp = false
    private var recognitionStopWatchdog: Timer?
    private var audioOutputAttachedAt: Date?
    private var resolvedLocale: ResolvedLocale?

    /// 识别专用独立音频引擎：与录像采集会话分离，只在 inputNode 上装 tap 取麦克风。
    private let recognitionEngine = AVAudioEngine()
    private var recognitionEngineStarted = false
    private let recognitionTapQueue = DispatchQueue(label: "prompt.recognition.tap", qos: .userInitiated)
    /// 音频会话只激活一次；预览采集与识别共用，不重复 setActive。
    private var audioSessionActive = false

    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var configured = false

    /// 引擎向通道回推事件的回调（在主线程触发）。
    var onEvent: (([String: Any]) -> Void)?

    var previewLayerForPreview: AVCaptureVideoPreviewLayer? { previewLayer }

    // MARK: - 权限

    /// 申请相机 / 麦克风 / 语音识别三项权限，汇总返回授权结果。
    func requestPermissions(completion: @escaping ([String: Bool]) -> Void) {
        let group = DispatchGroup()
        var cameraGranted = false
        var micGranted = false
        var speechGranted = false

        group.enter()
        AVCaptureDevice.requestAccess(for: .video) { granted in
            cameraGranted = granted
            group.leave()
        }
        group.enter()
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            micGranted = granted
            group.leave()
        }
        group.enter()
        SFSpeechRecognizer.requestAuthorization { status in
            speechGranted = (status == .authorized)
            group.leave()
        }
        group.notify(queue: .main) {
            completion([
                "camera": cameraGranted,
                "microphone": micGranted,
                "speech": speechGranted,
            ])
        }
    }

    // MARK: - 采集会话

    private func configureSession() throws {
        if configured { return }

        let session = AVCaptureSession()
        session.automaticallyConfiguresApplicationAudioSession = false
        session.sessionPreset = .hd1280x720

        guard let videoDevice = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) else {
            throw CaptureEngineError(code: "device_unavailable", message: "未检测到前置摄像头")
        }
        let videoInput: AVCaptureDeviceInput
        do {
            videoInput = try AVCaptureDeviceInput(device: videoDevice)
        } catch {
            throw CaptureEngineError(code: "device_unavailable", message: "摄像头输入创建失败：\(error.localizedDescription)")
        }

        guard let audioDevice = AVCaptureDevice.default(.builtInMicrophone, for: .audio, position: .unspecified) else {
            throw CaptureEngineError(code: "device_unavailable", message: "未检测到麦克风")
        }
        let audioInput: AVCaptureDeviceInput
        do {
            audioInput = try AVCaptureDeviceInput(device: audioDevice)
        } catch {
            throw CaptureEngineError(code: "device_unavailable", message: "麦克风输入创建失败：\(error.localizedDescription)")
        }

        guard session.canAddInput(videoInput), session.canAddInput(audioInput) else {
            throw CaptureEngineError(code: "capture_session_failed", message: "无法向采集会话添加音视频输入")
        }
        session.addInput(videoInput)
        session.addInput(audioInput)

        let videoOutput = AVCaptureVideoDataOutput()
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ]
        guard session.canAddOutput(videoOutput) else {
            throw CaptureEngineError(code: "capture_session_failed", message: "无法添加视频数据输出")
        }
        session.addOutput(videoOutput)
        videoOutput.setSampleBufferDelegate(self, queue: outputQueue)

        let audioOutput = AVCaptureAudioDataOutput()
        guard session.canAddOutput(audioOutput) else {
            throw CaptureEngineError(code: "capture_session_failed", message: "无法添加音频数据输出")
        }
        session.addOutput(audioOutput)
        audioOutput.setSampleBufferDelegate(self, queue: outputQueue)

        if audioOutputAttachedAt == nil {
            audioOutputAttachedAt = Date()
            // 采样率 / 通道从当前音频格式描述取；AVCaptureDevice 本身没有 sampleRate / inputChannels 属性。
            let audioDevice = audioInput.device
            var attachSampleRate: Double = 0
            var attachChannels: Int = 0
            if let fdesc = audioDevice.activeFormat.formatDescription as? CMAudioFormatDescription,
               let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fdesc) {
                attachSampleRate = asbd.pointee.mSampleRate
                attachChannels = Int(asbd.pointee.mChannelsPerFrame)
            }
            emitDiag("audio_output_attach", [
                "at": String(format: "%.3f", Date().timeIntervalSince1970),
                "sourceSampleRate": attachSampleRate,
                "sourceChannels": attachChannels,
            ])
        }

        self.session = session
        self.videoInput = videoInput
        self.audioInput = audioInput
        self.videoOutput = videoOutput
        self.audioOutput = audioOutput
        self.previewLayer = AVCaptureVideoPreviewLayer(session: session)
        self.previewLayer?.videoGravity = .resizeAspectFill
        self.configured = true
    }

    /// 全 App 唯一的音频会话占用者：采集与识别共用；setActive 只做一次，不重复激活。
    private func activateAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .videoRecording, options: [.allowBluetoothHFP, .defaultToSpeaker])
            if !audioSessionActive {
                try session.setActive(true, options: [])
                audioSessionActive = true
            }
        } catch {
            throw CaptureEngineError(code: "audio_session_failed", message: "音频会话启动失败：\(error.localizedDescription)")
        }
    }

    /// 启动采集会话（供预览 PlatformView 创建后调用）。
    // Preview runs before the recording clock starts. Never drop samples from a take.
    private var lastPreviewTime: CFTimeInterval = 0
    private var previewFrames = 0
    func prepareExposure(result: @escaping FlutterResult) {
        do { try startPreview() } catch {
            result(FlutterError(code:"camera_start", message:error.localizedDescription, details:nil))
            return
        }
        let camera = sessionQueue.sync { videoInput?.device }
        let deadline = CACurrentMediaTime() + 0.8
        func check(_ settled: Int) {
            let now = CACurrentMediaTime()
            let warm = outputQueue.sync { previewFrames >= 5 && now - lastPreviewTime < 0.2 }
            let steady = warm && camera?.isAdjustingExposure == false
            if now >= deadline || (steady && settled >= 1) {
                result(nil)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.045) {
                check(steady ? settled + 1 : 0)
            }
        }
        check(0)
    }

    func startPreview() throws {
        try sessionQueue.sync {
            try configureSession()
            try activateAudioSession()
            guard let session = session, !session.isRunning else { return }
            session.startRunning()
        }
    }

    /// 把预览层挂到 PlatformView 的 UIView 上；镜像在原生预览层连接上处理。
    func attachPreview(to view: UIView, mirror: Bool) {
        do {
            try sessionQueue.sync {
                try configureSession()
            }
        } catch {
            emitError(code: "preview_setup_failed", message: "预览启动失败：\(error.localizedDescription)")
            return
        }
        guard let layer = previewLayer else {
            emitError(code: "preview_setup_failed", message: "预览图层未创建")
            return
        }
        layer.frame = view.bounds
        // 前置自拍镜像在原生连接上处理，避免 Dart 侧 Transform 套 PlatformView 导致图层异常。
        // 预览连接与录制数据连接一起设：看到什么录什么。
        mirrorPreference = mirror
        applyMirrorToConnections()
        if layer.superlayer == nil {
            view.layer.addSublayer(layer)
        }
        sessionQueue.async {
            do {
                try self.activateAudioSession()
            } catch let error as CaptureEngineError {
                self.emitError(code: error.code, message: error.message)
                return
            } catch {
                self.emitError(code: "audio_session_failed", message: error.localizedDescription)
                return
            }
            guard let session = self.session, !session.isRunning else { return }
            session.startRunning()
        }
    }

    /// 把镜像偏好同时写到预览连接和录制数据连接：预览看到什么，文件里就是什么。
    /// 后置不镜像。录制中改开关只影响预览，文件在 startRecord 时锁定。
    func setMirror(_ mirror: Bool) {
        mirrorPreference = mirror
        applyMirrorToConnections()
    }

    private func applyMirrorToConnections() {
        let mirrored = videoInput?.device.position == .front ? mirrorPreference : false
        // 录制中只动预览连接，文件镜像在 startRecord 时已锁定，避免中途翻面。
        let dataConnection = recording ? nil : videoOutput?.connection(with: .video)
        for connection in [previewLayer?.connection, dataConnection] {
            guard let connection, connection.isVideoMirroringSupported else { continue }
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = mirrored
        }
    }

    /// 前后镜头切换：只允许未录制时切换；返回切换后的镜头（"front" / "back"）。
    /// 后置不做镜像；前置按传入的 mirror 恢复镜像。
    func switchCamera(mirror: Bool) throws -> String {
        return try sessionQueue.sync {
            try configureSession()
            guard let session = session, !recording, !audioRecording else {
                throw CaptureEngineError(code: "switch_busy", message: "录制中不能切换镜头，请先停止")
            }
            guard let currentInput = videoInput else {
                throw CaptureEngineError(code: "device_unavailable", message: "当前摄像头输入不存在")
            }
            let currentPosition = currentInput.device.position
            let targetPosition: AVCaptureDevice.Position = currentPosition == .front ? .back : .front
            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: targetPosition) else {
                throw CaptureEngineError(code: "device_unavailable", message: targetPosition == .back ? "未检测到后置摄像头" : "未检测到前置摄像头")
            }
            let newInput: AVCaptureDeviceInput
            do {
                newInput = try AVCaptureDeviceInput(device: device)
            } catch {
                throw CaptureEngineError(code: "device_unavailable", message: "摄像头输入创建失败：\(error.localizedDescription)")
            }
            session.beginConfiguration()
            session.removeInput(currentInput)
            if session.canAddInput(newInput) {
                session.addInput(newInput)
            } else {
                session.addInput(currentInput)
                session.commitConfiguration()
                throw CaptureEngineError(code: "capture_session_failed", message: "无法切换到\(targetPosition == .back ? "后置" : "前置")摄像头")
            }
            session.commitConfiguration()
            self.videoInput = newInput
            mirrorPreference = mirror
            applyMirrorToConnections()
            return targetPosition == .back ? "back" : "front"
        }
    }

    // MARK: - 录像

    private func currentDeviceOrientation() -> UIDeviceOrientation {
        var orientation = UIDevice.current.orientation
        if orientation == .unknown || orientation == .faceUp || orientation == .faceDown {
            if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
                switch scene.interfaceOrientation {
                case .portrait: orientation = .portrait
                case .portraitUpsideDown: orientation = .portraitUpsideDown
                case .landscapeLeft: orientation = .landscapeLeft
                case .landscapeRight: orientation = .landscapeRight
                default: break
                }
            }
        }
        return orientation
    }

    /// 方向映射到视频 connection 的旋转角（度）。
    /// videoRotationAngle 与 videoOrientation 是同一旋转的两种写法，
    /// 只由设备方向决定，与前后置无关——系统自己处理前后置。
    /// 34 曾按“前置比后置多转 180 度”写竖屏 270，实测前置自拍录出来
    /// 是倒立的；33 写 0 则是横的（偏 90 度）。两个版本的数据点
    /// 都指向同一结论：竖屏正确角度就是 90，与前后置无关。
    /// writer 尺寸也要跟着竖，否则竖帧会被压进横框。
    /// 旋转只在 connection 上设一次，writer input 不再叠加 transform；
    /// 镜像与预览一致（applyMirrorToConnections），看到什么录什么。
    private func orientationAngle(for orientation: UIDeviceOrientation) -> (Int, Bool) {
        switch orientation {
        case .portrait:
            return (90, true)
        case .portraitUpsideDown:
            return (270, true)
        case .landscapeLeft:
            return (0, false)
        case .landscapeRight:
            return (180, false)
        default:
            return (90, true)
        }
    }

    /// 把旋转角写到视频 connection（iOS 17 videoRotationAngle，老版本回退 videoOrientation）。
    private func applyConnectionRotation(angle: Int, orientation: UIDeviceOrientation) {
        guard let connection = videoOutput?.connection(with: .video) else { return }
        if #available(iOS 17.0, *) {
            connection.videoRotationAngle = CGFloat(angle)
        } else {
            // videoOrientation 是抽象方向，系统自己按前后置处理；
            // 但横屏时设备方向与视频方向是反的（AVCam 同款换算）。
            switch orientation {
            case .portrait: connection.videoOrientation = .portrait
            case .portraitUpsideDown: connection.videoOrientation = .portraitUpsideDown
            case .landscapeLeft: connection.videoOrientation = .landscapeRight
            case .landscapeRight: connection.videoOrientation = .landscapeLeft
            default: connection.videoOrientation = .portrait
            }
        }
    }

    private func makeWriter(audioOnly: Bool = false, portrait: Bool = false) throws -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyyMMdd_HHmmss"
        let fileName = audioOnly
            ? "prompt_audio_\(stamp.string(from: Date())).m4a"
            : "prompt_capture_\(stamp.string(from: Date())).mp4"
        let url = docs.appendingPathComponent(fileName)

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(url: url, fileType: audioOnly ? .m4a : .mp4)
        } catch {
            throw CaptureEngineError(code: "writer_setup_failed", message: "视频写入器创建失败：\(error.localizedDescription)")
        }

        var width = 1280
        var height = 720
        if let device = videoInput?.device {
            let dims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
            width = Int(dims.width)
            height = Int(dims.height)
        }
        // connection 旋转后竖屏的帧是竖的，writer 尺寸也要跟着竖，
        // 否则竖帧会被压进横框里（竖屏录出来是横的、看着是倒的）。
        if portrait { swap(&width, &height) }

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 2_500_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ]
        var videoWriterInput: AVAssetWriterInput?
        if !audioOnly {
            let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            videoInput.expectsMediaDataInRealTime = true
            guard writer.canAdd(videoInput) else {
                throw CaptureEngineError(code: "writer_setup_failed", message: "无法添加视频轨")
            }
            writer.add(videoInput)
            videoWriterInput = videoInput
        }

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 128_000,
        ]
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        audioInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(audioInput) else {
            throw CaptureEngineError(code: "writer_setup_failed", message: "无法添加音频轨")
        }
        writer.add(audioInput)

        self.writer = writer
        self.videoWriterInput = videoWriterInput
        self.audioWriterInput = audioInput
        self.writerStarted = false
        self.warmupFramesLeft = 3
        self.outputURL = url
        NSLog("[PromptCapture] writer output path=%@", url.path)
        return url
    }

    /// 开始录像。返回前逐项自查会话 / 输出挂载 / 目录可写 / 写入器；失败抛 `CaptureEngineError`。
    func startRecord() throws {
        try sessionQueue.sync {
            try configureSession()
            try activateAudioSession()
            guard let session = session else {
                throw CaptureEngineError(code: "capture_session_failed", message: "采集会话未就绪")
            }
            guard videoOutput != nil, audioOutput != nil else {
                throw CaptureEngineError(code: "output_not_added", message: "音视频数据输出未挂载到采集会话")
            }
            if !session.isRunning {
                session.startRunning()
            }
            // Documents 可写探针：写临时文件后立即删除，不可写直接报错。
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let probe = docs.appendingPathComponent(".write_probe_\(UUID().uuidString).tmp")
            do {
                try "probe".write(to: probe, atomically: true, encoding: .utf8)
                try FileManager.default.removeItem(at: probe)
            } catch {
                throw CaptureEngineError(
                    code: "documents_unavailable",
                    message: "Documents 目录不可写：\(error.localizedDescription)",
                )
            }
            // 录制开始那一刻锁定设备方向，录制中旋转不改变已写文件；先设 connection 旋转，再建 writer。
            let orientation = self.currentDeviceOrientation()
            let (angle, portrait) = self.orientationAngle(for: orientation)
            self.applyConnectionRotation(angle: angle, orientation: orientation)
            self.applyMirrorToConnections()
            _ = try makeWriter(portrait: portrait)
            self.recordPortrait = portrait
            self.segmentURLs = []
            self.segmentDurations = []
            self.paused = false
            self.segmentStartDate = Date()
            let settings = self.videoWriterInput?.outputSettings as? [String: Any]
            self.emitDiag("record_orientation", [
                "deviceOrientation": "\(orientation.rawValue)",
                "angle": angle,
                "portrait": portrait,
            ])
            self.emitDiag("writer_track_size", [
                "width": settings?[AVVideoWidthKey] ?? 0,
                "height": settings?[AVVideoHeightKey] ?? 0,
            ])
            recording = true
            recordStartDate = Date()
        }
        NSLog("[PromptCapture] startRecord ok, session running=%@", session?.isRunning ?? false ? "YES" : "NO")
        emit(["type": "recording", "status": "recording"])
    }

    /// 停止录像，回调里带保存路径、时长（秒）、文件大小与相册写入结果。
    /// 暂停过则多段拼成一个文件返回；没暂停过单段直接返回，不重新编码。
    func stopRecord(completion: @escaping (Result<[String: Any], CaptureEngineError>) -> Void) {
        sessionQueue.async {
            guard self.recording else {
                completion(.failure(CaptureEngineError(code: "not_recording", message: "当前没有正在录制的视频")))
                return
            }
            self.recording = false
            if self.paused {
                // 已暂停：没有当前 writer，直接收尾已有的段。
                self.finishStopRecord(audioOnly: false, completion: completion)
                return
            }
            self.finishCurrentSegment { outcome in
                switch outcome {
                case .success:
                    self.finishStopRecord(audioOnly: false, completion: completion)
                case .failure(let error):
                    for url in self.segmentURLs {
                        try? FileManager.default.removeItem(at: url)
                    }
                    self.segmentURLs = []
                    self.segmentDurations = []
                    self.paused = false
                    DispatchQueue.main.async { completion(.failure(error)) }
                }
            }
        }
    }

    /// 收尾当前分段：写完的段进 segmentURLs，未开始写的直接取消。
    /// 回调一律在 sessionQueue 上触发。
    private func finishCurrentSegment(completion: @escaping (Result<Void, CaptureEngineError>) -> Void) {
        guard let writer = writer, let url = outputURL else {
            completion(.success(()))
            return
        }
        if !writerStarted {
            // 还没写进任何帧：取消即可，不留空段。
            writer.cancelWriting()
            cleanupWriter()
            completion(.success(()))
            return
        }
        let segDuration = segmentStartDate.map { Date().timeIntervalSince($0) } ?? 0
        videoWriterInput?.markAsFinished()
        audioWriterInput?.markAsFinished()
        writer.finishWriting {
            self.sessionQueue.async {
                if writer.status == .completed {
                    if segDuration >= 0.05 {
                        self.segmentURLs.append(url)
                        self.segmentDurations.append(segDuration)
                    } else {
                        try? FileManager.default.removeItem(at: url)
                    }
                    self.cleanupWriter()
                    completion(.success(()))
                } else {
                    let underlying = writer.error ?? NSError(domain: "PromptCapture", code: -1, userInfo: nil)
                    self.cleanupWriter()
                    try? FileManager.default.removeItem(at: url)
                    completion(.failure(CaptureEngineError(
                        code: "writer_finish_failed",
                        message: "分段落盘失败：\(underlying.localizedDescription)",
                    )))
                }
            }
        }
    }

    /// 暂停录像：结束当前分段（采集会话不断），继续时新起一段。
    func pauseRecord(completion: @escaping (Result<Void, CaptureEngineError>) -> Void) {
        sessionQueue.async {
            guard self.recording, !self.paused else {
                completion(.failure(CaptureEngineError(code: "not_recording", message: "当前没有正在录制的视频")))
                return
            }
            self.finishCurrentSegment { outcome in
                switch outcome {
                case .success:
                    self.paused = true
                    self.emitDiag("record_paused", ["segments": self.segmentURLs.count])
                    DispatchQueue.main.async { completion(.success(())) }
                case .failure(let error):
                    DispatchQueue.main.async { completion(.failure(error)) }
                }
            }
        }
    }

    /// 继续录像：新起一段（方向沿用开始时锁定的竖屏标志）。
    func resumeRecord() throws {
        try sessionQueue.sync {
            guard self.recording, self.paused else {
                throw CaptureEngineError(code: "not_paused", message: "当前录像没有暂停")
            }
            _ = try makeWriter(portrait: self.recordPortrait)
            self.segmentStartDate = Date()
            self.paused = false
        }
        emit(["type": "recording", "status": "recording"])
    }

    /// 暂停纯音频录制（分段录，同录像）。
    func pauseAudioRecord(completion: @escaping (Result<Void, CaptureEngineError>) -> Void) {
        sessionQueue.async {
            guard self.audioRecording, !self.paused else {
                completion(.failure(CaptureEngineError(code: "not_recording", message: "当前没有正在录制的音频")))
                return
            }
            self.finishCurrentSegment { outcome in
                switch outcome {
                case .success:
                    self.paused = true
                    self.emitDiag("audio_record_paused", ["segments": self.segmentURLs.count])
                    DispatchQueue.main.async { completion(.success(())) }
                case .failure(let error):
                    DispatchQueue.main.async { completion(.failure(error)) }
                }
            }
        }
    }

    /// 继续纯音频录制：新起一段。
    func resumeAudioRecord() throws {
        try sessionQueue.sync {
            guard self.audioRecording, self.paused else {
                throw CaptureEngineError(code: "not_paused", message: "当前录音没有暂停")
            }
            _ = try makeWriter(audioOnly: true)
            self.segmentStartDate = Date()
            self.paused = false
        }
        emit(["type": "recording", "status": "audio_recording"])
    }

    /// 停止收尾：单段直接返回，多段拼成一个文件再返回；分段文件用完即删。
    /// 停止后不自动存相册：文件只留在沙盒，Dart 弹“保存 / 取消”，
    /// 用户点保存后才调 saveVideoToPhotos 写相册；点取消则删文件。
    private func finishStopRecord(audioOnly: Bool, completion: @escaping (Result<[String: Any], CaptureEngineError>) -> Void) {
        let total = segmentDurations.reduce(0, +)
        let segments = segmentURLs
        segmentURLs = []
        segmentDurations = []
        paused = false
        segmentStartDate = nil
        guard !segments.isEmpty else {
            DispatchQueue.main.async {
                completion(.failure(CaptureEngineError(code: "writer_finish_failed", message: "没有录到有效内容")))
            }
            return
        }
        if segments.count == 1 {
            let url = segments[0]
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
            let fileSize = size?.int64Value ?? 0
            NSLog("[PromptCapture] writer completed: %@, size=%lld", url.lastPathComponent, fileSize)
            let result: [String: Any] = audioOnly
                ? ["path": url.path, "duration": total, "fileSizeBytes": fileSize]
                : ["path": url.path, "duration": total, "fileSizeBytes": fileSize, "album": ["saved": false]]
            DispatchQueue.main.async {
                self.emit([
                    "type": "recording",
                    "status": audioOnly ? "audio_stopped" : "stopped",
                    "path": url.path,
                    "duration": total,
                ])
                completion(.success(result))
            }
            return
        }
        mergeSegments(segments, audioOnly: audioOnly) { outcome in
            switch outcome {
            case .success(let url):
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
                let fileSize = size?.int64Value ?? 0
                let result: [String: Any] = audioOnly
                    ? ["path": url.path, "duration": total, "fileSizeBytes": fileSize]
                    : ["path": url.path, "duration": total, "fileSizeBytes": fileSize, "album": ["saved": false]]
                DispatchQueue.main.async {
                    self.emit([
                        "type": "recording",
                        "status": audioOnly ? "audio_stopped" : "stopped",
                        "path": url.path,
                        "duration": total,
                    ])
                    completion(.success(result))
                }
            case .failure(let error):
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    /// 把多段按顺序拼成一个文件（视频 .mp4 / 音频 .m4a），分段用完即删。
    private func mergeSegments(_ segments: [URL], audioOnly: Bool, completion: @escaping (Result<URL, CaptureEngineError>) -> Void) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyyMMdd_HHmmss"
        let outURL = docs.appendingPathComponent(
            audioOnly
                ? "prompt_audio_\(stamp.string(from: Date()))_merged.m4a"
                : "prompt_capture_\(stamp.string(from: Date()))_merged.mp4"
        )
        let composition = AVMutableComposition()
        guard let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            completion(.failure(CaptureEngineError(code: "merge_failed", message: "分段合并失败：无法创建音频轨")))
            return
        }
        var videoTrack: AVMutableCompositionTrack?
        if !audioOnly {
            videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
            guard videoTrack != nil else {
                completion(.failure(CaptureEngineError(code: "merge_failed", message: "分段合并失败：无法创建视频轨")))
                return
            }
        }
        var cursor = CMTime.zero
        var firstVideoTransform: CGAffineTransform?
        do {
            for url in segments {
                let asset = AVURLAsset(url: url)
                let duration = asset.duration
                guard duration.seconds > 0 else { continue }
                if let vTrack = videoTrack,
                   let source = asset.tracks(withMediaType: .video).first {
                    if firstVideoTransform == nil {
                        firstVideoTransform = source.preferredTransform
                    }
                    try vTrack.insertTimeRange(
                        CMTimeRange(start: .zero, duration: duration),
                        of: source,
                        at: cursor,
                    )
                }
                if let source = asset.tracks(withMediaType: .audio).first {
                    try audioTrack.insertTimeRange(
                        CMTimeRange(start: .zero, duration: duration),
                        of: source,
                        at: cursor,
                    )
                }
                cursor = CMTimeAdd(cursor, duration)
            }
        } catch {
            completion(.failure(CaptureEngineError(
                code: "merge_failed",
                message: "分段合并失败：\(error.localizedDescription)",
            )))
            return
        }
        if let transform = firstVideoTransform {
            videoTrack?.preferredTransform = transform
        }
        let preset = audioOnly ? AVAssetExportPresetAppleM4A : AVAssetExportPresetHighestQuality
        guard let exporter = AVAssetExportSession(asset: composition, presetName: preset) else {
            completion(.failure(CaptureEngineError(code: "merge_failed", message: "分段合并失败：无法创建导出器")))
            return
        }
        exporter.outputURL = outURL
        exporter.outputFileType = audioOnly ? .m4a : .mp4
        exporter.exportAsynchronously {
            if exporter.status == .completed {
                for url in segments {
                    try? FileManager.default.removeItem(at: url)
                }
                NSLog("[PromptCapture] merged %d segments -> %@", segments.count, outURL.lastPathComponent)
                completion(.success(outURL))
            } else {
                completion(.failure(CaptureEngineError(
                    code: "merge_failed",
                    message: "分段合并失败：\(exporter.error?.localizedDescription ?? "未知错误")",
                )))
            }
        }
    }

    /// 开始纯音频录制（不写视频轨，落盘 .m4a）。与录像互斥，由 Dart 侧保证不并行。
    func startAudioRecord() throws {
        try sessionQueue.sync {
            try configureSession()
            try activateAudioSession()
            guard let session = session else {
                throw CaptureEngineError(code: "capture_session_failed", message: "采集会话未就绪")
            }
            guard audioOutput != nil else {
                throw CaptureEngineError(code: "output_not_added", message: "音频数据输出未挂载到采集会话")
            }
            if !session.isRunning {
                session.startRunning()
            }
            _ = try makeWriter(audioOnly: true)
            self.segmentURLs = []
            self.segmentDurations = []
            self.paused = false
            self.segmentStartDate = Date()
            audioRecording = true
            recordStartDate = Date()
        }
        NSLog("[PromptCapture] startAudioRecord ok, session running=%@", session?.isRunning ?? false ? "YES" : "NO")
        emit(["type": "recording", "status": "audio_recording"])
    }

    /// 停止纯音频录制，回调里带保存路径、时长（秒）与文件大小；音频不进相册。
    /// 暂停过则多段拼成一个文件返回；没暂停过单段直接返回。
    func stopAudioRecord(completion: @escaping (Result<[String: Any], CaptureEngineError>) -> Void) {
        sessionQueue.async {
            guard self.audioRecording else {
                completion(.failure(CaptureEngineError(code: "not_recording", message: "当前没有正在录制的音频")))
                return
            }
            self.audioRecording = false
            if self.paused {
                self.finishStopRecord(audioOnly: true, completion: completion)
                return
            }
            self.finishCurrentSegment { outcome in
                switch outcome {
                case .success:
                    self.finishStopRecord(audioOnly: true, completion: completion)
                case .failure(let error):
                    for url in self.segmentURLs {
                        try? FileManager.default.removeItem(at: url)
                    }
                    self.segmentURLs = []
                    self.segmentDurations = []
                    self.paused = false
                    DispatchQueue.main.async { completion(.failure(error)) }
                }
            }
        }
    }

    /// 以 addOnly 方式把视频写入系统相册；失败不删除沙盒文件，结果回传给 Dart。
    /// 由通道 saveVideoToPhotos 调用（用户在停止后点“保存”时才写相册）。
    func saveToAlbum(url: URL, completion: @escaping ([String: Any]) -> Void) {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        switch status {
        case .notDetermined:
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { newStatus in
                self.continueSaveToAlbum(url: url, status: newStatus, completion: completion)
            }
        default:
            continueSaveToAlbum(url: url, status: status, completion: completion)
        }
    }

    private func continueSaveToAlbum(url: URL, status: PHAuthorizationStatus,
                                      completion: @escaping ([String: Any]) -> Void) {
        guard status == .authorized || status == .limited else {
            NSLog("[PromptCapture] photo library denied: %d", status.rawValue)
            completion([
                "saved": false,
                "errorCode": "photo_library_denied",
                "errorMessage": "相册写入权限未授予",
            ])
            return
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            completion([
                "saved": false,
                "errorCode": "video_unreadable",
                "errorMessage": "录制文件不存在，无法存入相册",
            ])
            return
        }

        var placeholderId: String?
        PHPhotoLibrary.shared().performChanges({
            let request = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            placeholderId = request?.placeholderForCreatedAsset?.localIdentifier
        }, completionHandler: { success, error in
            if success {
                NSLog("[PromptCapture] saved to album, asset=%@", placeholderId ?? "")
                completion(["saved": true, "assetId": placeholderId ?? ""])
            } else {
                NSLog("[PromptCapture] save to album failed: %@", error?.localizedDescription ?? "unknown")
                completion([
                    "saved": false,
                    "errorCode": "photo_save_failed",
                    "errorMessage": error?.localizedDescription ?? "相册保存失败",
                ])
            }
        })
    }

    /// 从系统相册删除一条视频（按资产标识）：已保存里点 × 时调用，
    /// 相册副本和 App 内这一条一起删。删除需要完整相册权限（readWrite），
    /// 只给了“仅添加”时先申请升级；拒绝 / 找不到资产时返回 deleted=false，
    /// Dart 侧照常删 App 内这一条并提示用户相册副本还在。
    func deleteFromAlbum(assetId: String, result: @escaping FlutterResult) {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        switch status {
        case .notDetermined:
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { newStatus in
                DispatchQueue.main.async {
                    self.continueDeleteFromAlbum(assetId: assetId, status: newStatus, result: result)
                }
            }
        default:
            continueDeleteFromAlbum(assetId: assetId, status: status, result: result)
        }
    }

    private func continueDeleteFromAlbum(assetId: String, status: PHAuthorizationStatus,
                                         result: @escaping FlutterResult) {
        guard status == .authorized || status == .limited else {
            NSLog("[PromptCapture] photo library readWrite denied: %d", status.rawValue)
            result(["deleted": false, "error": "photo_access_denied"])
            return
        }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [assetId], options: nil)
        guard assets.count > 0 else {
            result(["deleted": false, "error": "not_found"])
            return
        }
        PHPhotoLibrary.shared().performChanges({
            PHAssetChangeRequest.deleteAssets(assets)
        }, completionHandler: { success, error in
            if success {
                NSLog("[PromptCapture] deleted from album: %@", assetId)
                result(["deleted": true])
            } else {
                NSLog("[PromptCapture] delete from album failed: %@", error?.localizedDescription ?? "unknown")
                result(["deleted": false, "error": error?.localizedDescription ?? "unknown"])
            }
        })
    }

    /// 保存时取当前地名（城市名）：定位一次 + 反查，8 秒超时。
    /// 权限拒绝 / 定位关了 / 反查不到时返回 null，不打断保存。
    private var placeNameFetcher: PlaceNameFetcher?
    func fetchPlaceName(result: @escaping FlutterResult) {
        let fetcher = PlaceNameFetcher()
        placeNameFetcher = fetcher
        fetcher.fetch { [weak self] name in
            self?.placeNameFetcher = nil
            result(name ?? NSNull())
        }
    }

    /// 用系统播放器全屏预览已保存的媒体（视频 mp4 / 音频 m4a 均可播）。
    func previewMedia(path: String, result: @escaping FlutterResult) {
        guard FileManager.default.fileExists(atPath: path) else {
            result(FlutterError(code: "file_missing", message: "文件不存在，可能已被删除", details: nil))
            return
        }
        DispatchQueue.main.async {
            var rootVC: UIViewController?
            for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
                if let vc = scene.keyWindow?.rootViewController { rootVC = vc; break }
            }
            if rootVC == nil {
                rootVC = UIApplication.shared.windows.first?.rootViewController
            }
            guard let presenter = rootVC else {
                result(FlutterError(code: "no_presenter", message: "找不到播放页面", details: nil))
                return
            }
            let player = AVPlayer(url: URL(fileURLWithPath: path))
            let vc = AVPlayerViewController()
            vc.player = player
            presenter.present(vc, animated: true) {
                player.play()
                result(nil)
            }
        }
    }

    /// 已保存视频的缩略图：取视频约第 1 秒那一帧（JPEG），第一次生成后
    /// 存到 Caches/thumbnails，下次直接读缓存。视频删了，孤儿缩略图在
    /// 下次取图时顺手清掉。失败时报 thumbnail_failed，界面显示占位图。
    func videoThumbnail(path: String, result: @escaping FlutterResult) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else {
            result(FlutterError(code: "file_missing", message: "文件不存在，可能已被删除", details: nil))
            return
        }
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let thumbDir = caches.appendingPathComponent("thumbnails")
        try? fm.createDirectory(at: thumbDir, withIntermediateDirectories: true)
        let thumbURL = thumbDir.appendingPathComponent(URL(fileURLWithPath: path).lastPathComponent + ".jpg")
        if let data = try? Data(contentsOf: thumbURL) {
            result(FlutterStandardTypedData(bytes: data))
            pruneOrphanThumbnails(thumbDir: thumbDir)
            return
        }
        Task {
            let asset = AVURLAsset(url: URL(fileURLWithPath: path))
            let durationSeconds = (try? await asset.load(.duration).seconds) ?? 0
            let atSeconds = (durationSeconds.isFinite && durationSeconds > 0)
                ? min(1.0, durationSeconds * 0.5)
                : 0.1
            let generator = AVAssetImageGenerator(asset: asset)
            // 按视频自带的方向旋转，竖屏录的缩略图也是竖的，不会横过来。
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 480, height: 480)
            do {
                let cgImage = try generator.copyCGImage(
                    at: CMTime(seconds: atSeconds, preferredTimescale: 600),
                    actualTime: nil)
                guard let data = UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.8) else {
                    throw NSError(domain: "PromptCapture", code: -1, userInfo: [NSLocalizedDescriptionKey: "转 JPEG 失败"])
                }
                try? data.write(to: thumbURL, options: [.atomic])
                await MainActor.run { result(FlutterStandardTypedData(bytes: data)) }
            } catch {
                await MainActor.run {
                    result(FlutterError(code: "thumbnail_failed", message: "缩略图生成失败：\(error.localizedDescription)", details: nil))
                }
            }
            self.pruneOrphanThumbnails(thumbDir: thumbDir)
        }
    }

    private func pruneOrphanThumbnails(thumbDir: URL) {
        let fm = FileManager.default
        guard let thumbs = try? fm.contentsOfDirectory(at: thumbDir, includingPropertiesForKeys: nil) else { return }
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        for thumb in thumbs where thumb.pathExtension == "jpg" {
            let videoName = thumb.deletingPathExtension().lastPathComponent
            if !fm.fileExists(atPath: docs.appendingPathComponent(videoName).path) {
                try? fm.removeItem(at: thumb)
            }
        }
    }

    /// 取消录像并删除未落盘完成的文件（含已暂停的分段）。
    func cancelRecord(completion: @escaping () -> Void) {
        sessionQueue.async {
            self.recording = false
            self.audioRecording = false
            self.paused = false
            self.writer?.cancelWriting()
            if let url = self.outputURL {
                try? FileManager.default.removeItem(at: url)
            }
            for url in self.segmentURLs {
                try? FileManager.default.removeItem(at: url)
            }
            self.segmentURLs = []
            self.segmentDurations = []
            self.segmentStartDate = nil
            self.cleanupWriter()
            DispatchQueue.main.async {
                self.emit(["type": "recording", "status": "cancelled"])
                completion()
            }
        }
    }

    private func cleanupWriter() {
        writer = nil
        videoWriterInput = nil
        audioWriterInput = nil
        writerStarted = false
        outputURL = nil
    }

    // MARK: - 语音识别（Apple SFSpeech，语种跟随系统首选语言，partial results）

    /// 仅解析当前可用语种信息，不启动识别任务。返回 locale / onDevice / displayName。
    func localeInfo() throws -> [String: Any] {
        let resolved = try resolveRecognizerLocale()
        return [
            "locale": resolved.identifier,
            "onDevice": resolved.onDevice,
            "displayName": resolved.displayName,
        ]
    }

    /// 后台队列解析语种，结果回主线程；FlutterResult 只回调一次。
    func resolveLocaleAsync(completion: @escaping (Result<[String: Any], CaptureEngineError>) -> Void) {
        localeQueue.async {
            do {
                let resolved = try self.resolveRecognizerLocale()
                let info: [String: Any] = [
                    "locale": resolved.identifier,
                    "onDevice": resolved.onDevice,
                    "displayName": resolved.displayName,
                ]
                DispatchQueue.main.async { completion(.success(info)) }
            } catch let error as CaptureEngineError {
                DispatchQueue.main.async { completion(.failure(error)) }
            } catch {
                DispatchQueue.main.async {
                    completion(.failure(CaptureEngineError(code: "unknown", message: error.localizedDescription)))
                }
            }
        }
    }

    /// 后台队列启动识别（含会话配置、语种匹配、识别器创建），结果回主线程；只回调一次。
    func startRecognitionAsync(completion: @escaping (Result<[String: Any], CaptureEngineError>) -> Void) {
        if #available(iOS 26.0, *) {
            startFastRecognition(completion: completion)
            return
        }
        localeQueue.async {
            do {
                let info = try self.startRecognition()
                DispatchQueue.main.async { completion(.success(info)) }
            } catch let error as CaptureEngineError {
                DispatchQueue.main.async { completion(.failure(error)) }
            } catch {
                DispatchQueue.main.async {
                    completion(.failure(CaptureEngineError(code: "unknown", message: error.localizedDescription)))
                }
            }
        }
    }

    @available(iOS 26.0, *)
    private func startFastRecognition(
        completion: @escaping (Result<[String: Any], CaptureEngineError>) -> Void
    ) {
        stopRecognition()
        let generation = fastSpeechGeneration
        fastSpeechTask = Task { @MainActor in
            var ready = false
            var analyzer: SpeechAnalyzer?
            do {
                guard SpeechTranscriber.isAvailable else {
                    throw CaptureEngineError(code: "fast_asr_unavailable", message: "这台设备不支持苹果快速语音识别")
                }
                let preferred = self.localeOverride ?? Locale.preferredLanguages.first ?? Locale.current.identifier
                guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: preferred)) else {
                    throw CaptureEngineError(code: "fast_asr_locale_unsupported", message: "苹果快速语音识别不支持当前语种：\(preferred)")
                }
                let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
                if let installation = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                    self.emitDiag("fast_asr_model_downloading", ["locale": locale.identifier])
                    try await installation.downloadAndInstall()
                }
                try Task.checkCancellation()
                guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                    throw CaptureEngineError(code: "fast_asr_format_unavailable", message: "苹果快速语音识别音频格式不可用")
                }

                let activeAnalyzer = SpeechAnalyzer(modules: [transcriber])
                analyzer = activeAnalyzer
                try await activeAnalyzer.prepareToAnalyze(in: format)
                try Task.checkCancellation()
                let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
                try await activeAnalyzer.start(inputSequence: stream)
                try Task.checkCancellation()
                try await withCheckedThrowingContinuation { (started: CheckedContinuation<Void, Error>) in
                    self.sessionQueue.async {
                        do {
                            try self.configureSession()
                            try self.activateAudioSession()
                            if let session = self.session, !session.isRunning { session.startRunning() }
                            started.resume()
                        } catch {
                            started.resume(throwing: error)
                        }
                    }
                }
                try Task.checkCancellation()

                var converter: AVAudioConverter?
                self.outputQueue.sync {
                    self.fastSpeechInput = { pcm in
                        if pcm.format == format {
                            input.yield(AnalyzerInput(buffer: pcm))
                            return
                        }
                        if converter?.inputFormat != pcm.format {
                            converter = AVAudioConverter(from: pcm.format, to: format)
                        }
                        let capacity = AVAudioFrameCount(ceil(Double(pcm.frameLength) * format.sampleRate / pcm.format.sampleRate)) + 16
                        guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity),
                              let converter else { return }
                        var supplied = false
                        var failure: NSError?
                        let status = converter.convert(to: converted, error: &failure) { _, state in
                            state.pointee = supplied ? .noDataNow : .haveData
                            if supplied { return nil }
                            supplied = true
                            return pcm
                        }
                        if status != .error && converted.frameLength > 0 {
                            input.yield(AnalyzerInput(buffer: converted))
                        }
                    }
                }
                self.finishFastSpeech = {
                    input.finish()
                    Task {
                        do {
                            try await activeAnalyzer.finalizeAndFinishThroughEndOfInput()
                        } catch {
                            await activeAnalyzer.cancelAndFinishNow()
                        }
                    }
                }
                ready = true
                let info: [String: Any] = [
                    "locale": locale.identifier, "onDevice": true,
                    "displayName": locale.localizedString(forIdentifier: locale.identifier) ?? locale.identifier,
                ]
                self.emitDiag("recognition_ready", ["locale": locale.identifier, "engine": "SpeechTranscriber", "preset": "progressiveTranscription"])
                completion(.success(info))

                var committed = ""
                var reportedFirst = false
                for try await result in transcriber.results {
                    guard generation == self.fastSpeechGeneration else { continue }
                    let text = String(result.text.characters)
                    if !reportedFirst && !text.isEmpty {
                        reportedFirst = true
                        self.emitDiag("recognition_first_partial", ["engine": "SpeechTranscriber"])
                    }
                    self.emit(["type": "recognition", "text": committed + text, "isFinal": false])
                    if result.isFinal { committed += text + " " }
                }
                if generation == self.fastSpeechGeneration {
                    self.stopRecognition()
                    self.emit(["type": "recognition", "text": "", "isFinal": true])
                }
            } catch {
                if let analyzer { await analyzer.cancelAndFinishNow() }
                let ns = error as NSError
                let failure = error as? CaptureEngineError ?? CaptureEngineError(
                    code: "fast_asr_failed", message: ns.localizedDescription,
                    details: ["domain": ns.domain, "code": ns.code]
                )
                if !ready {
                    completion(.failure(failure))
                } else if generation == self.fastSpeechGeneration {
                    self.stopRecognition()
                    self.emitError(code: failure.code, message: failure.message)
                }
            }
        }
    }

    @discardableResult
    func startRecognition() throws -> [String: Any] {
        emitDiag("recognition_start_requested")
        recognitionStartAt = Date()
        recognitionBufferCount = 0
        recognitionTapCount = 0
        recognitionResultCount = 0
        recognitionLastErrorDomain = nil
        recognitionLastErrorCode = nil
        recognitionLastErrorDesc = nil
        recognitionFormatLogged = false
        firstPartialEmitted = false
        recognitionCleanedUp = false
        recognitionStopAt = nil
        recognitionStopWatchdog?.invalidate()
        recognitionStopWatchdog = nil

        // 顺序：先授权 → 再激活音频会话 → 最后建识别任务。
        let auth = SFSpeechRecognizer.authorizationStatus()
        emitDiag("recognition_authorization", ["status": "\(auth.rawValue)"])
        guard auth == .authorized else {
            throw CaptureEngineError(
                code: "permission_speech_denied",
                message: "语音识别权限未授权（status=\(auth.rawValue)）",
            )
        }

        do {
            try sessionQueue.sync {
                try configureSession()
                do {
                    try activateAudioSession()
                    emitDiag("recognition_audio_session", ["ok": true])
                } catch {
                    emitDiag("recognition_audio_session", [
                        "ok": false,
                        "code": "audio_session_failed",
                        "message": error.localizedDescription,
                    ])
                    throw error
                }
                guard let session = self.session, !session.isRunning else { return }
                session.startRunning()
            }
        } catch let engineError as CaptureEngineError {
            throw engineError
        } catch {
            throw CaptureEngineError(code: "capture_session_failed", message: "识别前采集会话未就绪：\(error.localizedDescription)")
        }

        // 每次启动都重新解析系统语言，不缓存进程内第一次的结果。
        let resolved = try resolveRecognizerLocale()

        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: resolved.identifier)),
              recognizer.isAvailable else {
            throw CaptureEngineError(
                code: "recognizer_unavailable",
                message: "识别器不可用：\(resolved.identifier)",
                details: ["locale": resolved.identifier],
            )
        }

        // 本轮要求只用端侧，不联网；端侧模型不可用就明确报错，不回退在线。
        guard recognizer.supportsOnDeviceRecognition else {
            throw CaptureEngineError(
                code: "locale_ondevice_unsupported",
                message: "当前设备不支持该语种端侧听写，请到 设置 → 通用 → 键盘 → 听写 确认中文听写已开启",
                details: ["locale": resolved.identifier],
            )
        }

        recognitionTask?.cancel()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        recognizer.delegate = self

        let task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self = self else { return }
            if let result = result {
                let text = result.bestTranscription.formattedString
                self.recognitionResultCount += 1
                if !self.firstPartialEmitted && !result.isFinal && !text.isEmpty {
                    self.firstPartialEmitted = true
                    let elapsed = self.recognitionStartAt.map { Date().timeIntervalSince($0) } ?? 0
                    self.emitDiag("recognition_first_partial", [
                        "elapsed": String(format: "%.2f", elapsed),
                        "buffers": self.recognitionBufferCount,
                    ])
                }
                self.emit([
                    "type": "recognition",
                    "text": text,
                    "isFinal": result.isFinal,
                    "taps": self.recognitionTapCount,
                    "buffers": self.recognitionBufferCount,
                ])
                if result.isFinal {
                    self.recognizing = false
                    self.recognitionRenewalTimer?.invalidate()
                    if let stopAt = self.recognitionStopAt {
                        let waited = Date().timeIntervalSince(stopAt)
                        self.emitDiag("recognition_final_received", [
                            "waited": String(format: "%.3f", waited),
                            "results": self.recognitionResultCount,
                            "buffers": self.recognitionBufferCount,
                            "taps": self.recognitionTapCount,
                        ])
                    } else {
                        self.emitDiag("recognition_end", ["reason": "final", "buffers": self.recognitionBufferCount, "taps": self.recognitionTapCount])
                    }
                    self.finishRecognitionIfStopping()
                }
            }
            if let error = error as NSError? {
                self.recognizing = false
                self.recognitionRenewalTimer?.invalidate()
                self.recognitionLastErrorDomain = error.domain
                self.recognitionLastErrorCode = error.code
                self.recognitionLastErrorDesc = error.localizedDescription
                if error.domain == "kAFAssistantErrorDomain" && error.code == 1110 ||
                    error.localizedDescription == "No speech detected" {
                    self.emitDiag("recognition_end", ["reason": "silence"])
                    self.emit(["type": "recognition", "text": "", "isFinal": true])
                    self.finishRecognitionIfStopping()
                    return
                }
                self.emitDiag("recognition_failed", [
                    "code": "recognition_failed",
                    "message": error.localizedDescription,
                    "failureReason": error.localizedFailureReason ?? "",
                    "domain": error.domain,
                    "errorCode": error.code,
                    "buffers": self.recognitionBufferCount,
                    "taps": self.recognitionTapCount,
                    "results": self.recognitionResultCount,
                ])
                var payload: [String: Any] = [
                    "type": "error",
                    "code": "recognition_failed",
                    "message": "语音识别出错：\(error.localizedDescription)",
                ]
                if let locale = self.resolvedLocale?.identifier {
                    payload["locale"] = locale
                }
                self.emit(payload)
                self.finishRecognitionIfStopping()
            }
        }

        self.recognitionRequest = request
        self.recognizing = true
        do {
            try startRecognitionEngine()
        } catch {
            self.recognizing = false
            self.recognitionRequest = nil
            task.cancel()
            throw error
        }

        self.recognizer = recognizer
        self.recognitionTask = task
        self.resolvedLocale = resolved

        // 单个 task 约 1 分钟被系统掐断：50 秒左右 endAudio 取 final，由 Dart 侧自动续听重建。
        self.recognitionRenewalTimer?.invalidate()
        self.recognitionRenewalTimer = Timer.scheduledTimer(withTimeInterval: 50, repeats: false) { [weak self] _ in
            guard let self = self, self.recognizing else { return }
            self.emitDiag("recognition_renewal", ["reason": "50s", "buffers": self.recognitionBufferCount])
            self.recognitionRequest?.endAudio()
        }

        emitDiag("recognition_ready", [
            "locale": resolved.identifier,
            "onDevice": true,
        ])
        emit([
            "type": "recognition_info",
            "locale": resolved.identifier,
            "onDevice": resolved.onDevice,
            "displayName": resolved.displayName,
        ])

        return [
            "locale": resolved.identifier,
            "onDevice": resolved.onDevice,
            "displayName": resolved.displayName,
        ]
    }

    func stopRecognition() {
        if #available(iOS 26.0, *) {
            fastSpeechGeneration += 1
            outputQueue.sync { fastSpeechInput = nil }
            if let finish = finishFastSpeech {
                finish()
            } else {
                fastSpeechTask?.cancel()
            }
            finishFastSpeech = nil
            fastSpeechTask = nil
            return
        }
        recognitionRenewalTimer?.invalidate()
        recognitionRenewalTimer = nil
        if recognizing {
            emitDiag("recognition_end", ["reason": "stop", "buffers": recognitionBufferCount, "taps": recognitionTapCount])
        }
        // 收尾顺序：先 endAudio 让任务吐 final → 等 final / 错误回调 → 再 cancel 拆任务；
        // 2 秒兜底超时，避免 cancel 抢在 final 之前把最终结果丢弃。
        recognitionStopAt = Date()
        recognitionRequest?.endAudio()
        recognitionStopWatchdog?.invalidate()
        recognitionStopWatchdog = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: false) { [weak self] _ in
            self?.cleanupRecognition()
        }
    }

    /// 仅在已请求停止时，由 final / 错误回调触发清理；非停止态的 final 保留任务到下次重建。
    private func finishRecognitionIfStopping() {
        guard recognitionStopAt != nil else { return }
        cleanupRecognition()
    }

    /// 等 final / 错误回调后（或 2 秒兜底）拆除识别链路：cancel 任务 → 拆 tap → 停引擎；
    /// 音频会话由预览采集共用，此处不 setActive(false)，避免打断录像。
    private func cleanupRecognition() {
        guard !recognitionCleanedUp else { return }
        recognitionCleanedUp = true
        recognitionStopWatchdog?.invalidate()
        recognitionStopWatchdog = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest = nil
        recognizing = false

        recognitionEngine.inputNode.removeTap(onBus: 0)
        if recognitionEngineStarted {
            recognitionEngine.stop()
            recognitionEngineStarted = false
        }

        emitDiag("tap_detach", [
            "at": String(format: "%.3f", Date().timeIntervalSince1970),
            "taps": recognitionTapCount,
            "buffers": recognitionBufferCount,
            "results": recognitionResultCount,
            "errorDomain": recognitionLastErrorDomain ?? "",
            "errorCode": recognitionLastErrorCode ?? -1,
            "errorMessage": recognitionLastErrorDesc ?? "",
        ])
    }

    // MARK: - 语种解析

    /// 按 `Locale.preferredLanguages` 逐级与 `SFSpeechRecognizer.supportedLocales()` 匹配。
    /// 匹配顺序：全等（忽略大小写与下划线/连字符）→ 去掉 region → script↔region 映射；
    /// 首选落空再取 preferredLanguages 的下一个。全部落空抛 `locale_unsupported`，
    /// details 携带尝试过的候选列表。
    private func supportedLocaleList() -> Set<Locale> {
        if let cached = cachedSupportedLocales { return cached }
        let list = SFSpeechRecognizer.supportedLocales()
        cachedSupportedLocales = list
        return list
    }

    private func resolveRecognizerLocale() throws -> ResolvedLocale {
        // 指定语种优先：把它排在系统首选语言前面，走同一套匹配逻辑；
        // 缓存键带上指定语种，改了设置就重新解析。
        let candidates = (localeOverride.map { [$0] } ?? []) + Locale.preferredLanguages
        if cachedLocaleKey == candidates, let cached = cachedResolved { return cached }
        let supported = supportedLocaleList()
        let supportedIds = supported.map { $0.identifier }
        let normalizedSupported = Set(supportedIds.map { Self.normalizeId($0) })
        // supported 侧同样去掉 region：preferred `en` 可命中 supported `en-US`。
        let supportedBase = Set(
            supportedIds.compactMap { Self.stripRegion($0) }.map { Self.normalizeId($0) }
        )
        var tried: [String] = []

        for preferred in candidates {
            let forms = Self.candidateForms(preferred)

            // 1) 全等（忽略大小写与下划线/连字符）→ 2) 去掉 region 后互比。
            for form in forms {
                tried.append(form)
                if let hit = Self.match(form, in: supportedIds, normalized: normalizedSupported) {
                    return try makeResolved(identifier: hit, cacheKey: candidates)
                }
                let baseKey = Self.normalizeId(form)
                if supportedBase.contains(baseKey),
                   let hit = supportedIds.first(where: { Self.stripRegion($0).map(Self.normalizeId) == baseKey }) {
                    return try makeResolved(identifier: hit, cacheKey: candidates)
                }
            }

            // 3) script ↔ region 常规映射。
            for form in forms {
                let key = Self.normalizeId(form)
                if let mapped = Self.scriptRegionMap[key] {
                    tried.append(mapped)
                    if let hit = Self.match(mapped, in: supportedIds, normalized: normalizedSupported) {
                        return try makeResolved(identifier: hit, cacheKey: candidates)
                    }
                }
            }
        }

        throw CaptureEngineError(
            code: "locale_unsupported",
            message: "当前系统语言暂不支持语音识别，已尝试：\(tried.joined(separator: "、"))",
            details: ["candidates": tried],
        )
    }

    /// Dart 侧指定识别语种覆盖（BCP-47，如 'zh-CN'）；传 nil 恢复跟随系统。
    /// 只影响下次语种解析（localeInfo / startRecognition），不重启已在跑的识别；
    /// Dart 侧在需要时自行重启监听。
    func setRecognitionLocaleOverride(_ locale: String?) {
        localeQueue.async {
            let cleaned = locale?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.localeOverride = (cleaned?.isEmpty == true) ? nil : cleaned
            self.cachedResolved = nil
            self.cachedLocaleKey = nil
            self.emitDiag("recognition_locale_override", ["locale": locale ?? "system"])
        }
    }

    private func makeResolved(identifier: String, cacheKey: [String]) throws -> ResolvedLocale {
        let locale = Locale(identifier: identifier)
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            throw CaptureEngineError(
                code: "recognizer_unavailable",
                message: "识别器不可用：\(identifier)",
                details: ["locale": identifier],
            )
        }
        let onDevice = recognizer.supportsOnDeviceRecognition
        let rawName = Locale.current.localizedString(forIdentifier: identifier) ?? identifier
        let displayName = "\(rawName)（\(onDevice ? "设备端" : "在线")）"
        let resolved = ResolvedLocale(identifier: identifier, onDevice: onDevice, displayName: displayName)
        cachedLocaleKey = cacheKey
        cachedResolved = resolved
        return resolved
    }

    private static func normalizeId(_ id: String) -> String {
        id.lowercased().replacingOccurrences(of: "_", with: "-")
    }

    /// 去掉末尾 region 子标签：`zh-Hans-CN` → `zh-Hans`；`en-US` → `en`。
    private static func stripRegion(_ id: String) -> String? {
        let parts = id.split(separator: "-").map(String.init)
        guard parts.count > 1 else { return nil }
        return parts.dropLast().joined(separator: "-")
    }

    /// script ↔ region 常规映射表（键为规范化小写）。
    private static let scriptRegionMap: [String: String] = [
        "zh-hans": "zh-CN",
        "zh-hant": "zh-TW",
    ]

    private static func candidateForms(_ preferred: String) -> [String] {
        var forms: [String] = [preferred]
        if let base = stripRegion(preferred) {
            forms.append(base)
        }
        return forms
    }

    private static func match(_ target: String,
                             in supported: [String],
                             normalized: Set<String>) -> String? {
        let key = normalizeId(target)
        guard normalized.contains(key) else { return nil }
        return supported.first { normalizeId($0) == key }
    }

    // MARK: - 事件回推

    private func emit(_ event: [String: Any]) {
        DispatchQueue.main.async {
            self.onEvent?(event)
        }
    }

    private func emitError(code: String, message: String) {
        NSLog("[PromptCapture] error %@: %@", code, message)
        emit(["type": "error", "code": code, "message": message])
    }

    /// 透传识别链路诊断事件给 Dart，由 Dart 落 diag.log。
    private func emitDiag(_ event: String, _ fields: [String: Any] = [:]) {
        var payload: [String: Any] = ["type": "recognition_diag", "event": event]
        fields.forEach { payload[$0] = $1 }
        NSLog("[PromptCapture] diag %@", event)
        emit(payload)
    }
}

// MARK: - 采集输出代理

extension PromptCaptureEngine: AVCaptureVideoDataOutputSampleBufferDelegate,
    AVCaptureAudioDataOutputSampleBufferDelegate,
    SFSpeechRecognizerDelegate {

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        if output as? AVCaptureVideoDataOutput != nil {
            let now = CACurrentMediaTime()
            previewFrames = now - lastPreviewTime > 0.2 ? 1 : min(6, previewFrames + 1)
            lastPreviewTime = now
            handleVideoSample(sampleBuffer)
        } else {
            if let input = fastSpeechInput, let pcm = makePCMBuffer(from: sampleBuffer) {
                input(pcm)
            }
            pushLevel(from: sampleBuffer)
            handleAudioSample(sampleBuffer)
        }
    }

    private func handleVideoSample(_ sampleBuffer: CMSampleBuffer) {
        // 视频轨写入。
        guard recording,
              let writer = writer,
              let videoInput = videoWriterInput else { return }

        if writer.status == .failed {
            emitError(code: "writer_setup_failed", message: "视频写入器状态异常：\(writer.error?.localizedDescription ?? "未知错误")")
            return
        }
        if !writerStarted {
            // 头几帧黑帧不写，从第4帧起写；音频在写入器启动前也不写，音画同步不受影响。
            if warmupFramesLeft > 0 { warmupFramesLeft -= 1; return }
            let started = writer.startWriting()
            NSLog("[PromptCapture] writer startWriting=%@ status=%d", started ? "YES" : "NO", writer.status.rawValue)
            guard started else {
                emitError(
                    code: "writer_setup_failed",
                    message: "startWriting 失败：\(writer.error?.localizedDescription ?? "未知错误")",
                )
                return
            }
            writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
            writerStarted = true
        }
        if videoInput.isReadyForMoreMediaData {
            videoInput.append(sampleBuffer)
        }
    }

    private func handleAudioSample(_ sampleBuffer: CMSampleBuffer) {
        // 采集会话音频只写录像 / 录音轨；识别走独立 AVAudioEngine 的 tap，不再从这里喂识别。
        guard recording || audioRecording,
              let writer = writer,
              let audioInput = audioWriterInput else { return }
        if !writerStarted {
            // 纯音频录制时没有视频帧来启动写入器，首个音频帧负责启动。
            guard audioRecording else { return }
            let started = writer.startWriting()
            guard started else {
                emitError(code: "writer_setup_failed", message: "startWriting 失败：\(writer.error?.localizedDescription ?? "未知错误")")
                return
            }
            writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
            writerStarted = true
        }
        guard writer.status == .writing else { return }
        if audioInput.isReadyForMoreMediaData {
            audioInput.append(sampleBuffer)
        }
    }

    /// 启动识别专用引擎：inputNode 装 tap，专属串行队列回调；失败抛可见错误，不静默。
    private func startRecognitionEngine() throws {
        let input = recognitionEngine.inputNode
        input.removeTap(onBus: 0)
        if recognitionEngineStarted {
            recognitionEngine.stop()
            recognitionEngineStarted = false
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw CaptureEngineError(code: "invalid_mic_format", message: "麦克风输入格式不可用")
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.feedRecognitionBuffer(buffer)
        }
        recognitionEngine.prepare()
        do {
            try recognitionEngine.start()
            recognitionEngineStarted = true
        } catch {
            input.removeTap(onBus: 0)
            throw CaptureEngineError(
                code: "engine_start_failed",
                message: "识别音频引擎启动失败：\(error.localizedDescription)",
            )
        }
        emitDiag("tap_attach", [
            "at": String(format: "%.3f", Date().timeIntervalSince1970),
            "sampleRate": format.sampleRate,
            "channels": format.channelCount,
            "interleaved": format.isInterleaved,
            "commonFormat": "\(format.commonFormat.rawValue)",
        ])
    }

    /// 识别引擎 tap 回调：直接提交麦克风原始 PCM。
    private func feedRecognitionBuffer(_ pcmBuffer: AVAudioPCMBuffer) {
        guard recognizing, let request = recognitionRequest else { return }
        recognitionTapCount += 1

        if !recognitionFormatLogged {
            recognitionFormatLogged = true
            let f = pcmBuffer.format
            emitDiag("recognition_audio_format", [
                "srcSampleRate": f.sampleRate,
                "srcChannels": f.channelCount,
                "srcInterleaved": f.isInterleaved,
                "srcCommonFormat": "\(f.commonFormat.rawValue)",
            ])
        }

        guard pcmBuffer.frameLength > 0 else { return }
        request.append(pcmBuffer)
        recognitionBufferCount += 1
    }

    private func pushLevel(from sampleBuffer: CMSampleBuffer) {
        let now = Date()
        guard now.timeIntervalSince(lastLevelEmitAt) >= 0.05 else { return }
        lastLevelEmitAt = now

        guard let pcm = makePCMBuffer(from: sampleBuffer) else { return }
        let frames = Int(pcm.frameLength)
        let channels = Int(pcm.format.channelCount)
        let stride = pcm.stride
        var peak = 0.0
        for channel in 0..<channels {
            for frame in 0..<frames {
                let index = frame * stride
                let sample: Double
                if let data = pcm.int16ChannelData {
                    sample = Double(data[channel][index]) / 32768
                } else if let data = pcm.int32ChannelData {
                    sample = Double(data[channel][index]) / 2147483648
                } else if let data = pcm.floatChannelData {
                    sample = Double(data[channel][index])
                } else {
                    return
                }
                peak = max(peak, abs(sample))
            }
        }
        let db = 20 * log10(max(peak, 1e-7))
        let level = min(1.0, max(0.0, (db + 42.0) / 30.0))
        emit(["type": "audio_level", "level": level])
    }

    private func makePCMBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frames > 0,
              let description = CMSampleBufferGetFormatDescription(sampleBuffer) else { return nil }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        guard let pcm = AVAudioPCMBuffer(
            pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)
        ) else { return nil }
        pcm.frameLength = AVAudioFrameCount(frames)
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer, at: 0, frameCount: Int32(frames), into: pcm.mutableAudioBufferList
        )
        return status == noErr ? pcm : nil
    }

    func speechRecognizer(_ speechRecognizer: SFSpeechRecognizer, availabilityDidChange available: Bool) {
        if !available && recognizing {
            recognizing = false
            emitError(code: "recognizer_unavailable", message: "语音识别引擎当前不可用")
        }
    }
}

// MARK: - 通道与 PlatformView 注册

/// MethodChannel `selfie_prompt/capture` + EventChannel `selfie_prompt/capture_events` 绑定。
final class PromptCaptureBridge: NSObject {
    // A recording in progress or awaiting Save in this session must stay private.
    private let recoveryCutoff = Date()

    private func recoverRecordings(known: Set<String>, result: @escaping FlutterResult) {
        let cutoff = recoveryCutoff
        DispatchQueue.global(qos: .utility).async {
            let manager = FileManager.default
            let docs = manager.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
            let files = (try? manager.contentsOfDirectory(at: docs,
                includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
            var rows = [[String: Any]]()
            let pattern = #"^prompt_(capture_[0-9]{8}_[0-9]{6}(_merged)?[.]mp4|audio_[0-9]{8}_[0-9]{6}(_merged)?[.]m4a|edit_[A-Fa-f0-9-]{36}[.](mp4|m4a))$"#
            for file in files {
                let name = file.lastPathComponent
                guard !known.contains(name),
                      name.range(of: pattern, options: .regularExpression) != nil,
                      let values = try? file.resourceValues(forKeys: keys),
                      values.isRegularFile == true, values.isSymbolicLink != true,
                      let size = values.fileSize, size > 0,
                      let date = values.contentModificationDate, date < cutoff else { continue }
                let asset = AVURLAsset(url: file)
                let duration = asset.duration.seconds
                let isVideo = file.pathExtension == "mp4"
                guard duration.isFinite, duration > 0, asset.isPlayable,
                      !asset.tracks(withMediaType: isVideo ? .video : .audio).isEmpty else { continue }
                rows.append(["id": name, "path": file.path, "kind": isVideo ? "video" : "audio",
                             "duration": duration, "sizeBytes": size,
                             "createdAtMs": Int64(date.timeIntervalSince1970 * 1000)])
            }
            let output = rows
            DispatchQueue.main.async { result(output) }
        }
    }

    static let shared = PromptCaptureBridge()

    private let engine = PromptCaptureEngine.shared
    private var methodChannel: FlutterMethodChannel?
    private var eventChannel: FlutterEventChannel?
    private var eventSink: FlutterEventSink?

    func configure(registrar: FlutterApplicationRegistrar) {
        // 隐式引擎初始化只注册一次，重复调用直接返回，避免通道 / 工厂被二次绑定。
        guard methodChannel == nil else { return }
        let messenger = registrar.messenger()

        methodChannel = FlutterMethodChannel(name: "selfie_prompt/capture", binaryMessenger: messenger)
        methodChannel?.setMethodCallHandler { [weak self] call, result in
            self?.handle(call: call, result: result)
        }

        eventChannel = FlutterEventChannel(name: "selfie_prompt/capture_events", binaryMessenger: messenger)
        eventChannel?.setStreamHandler(self)

        registrar.register(PromptPreviewFactory(engine: engine), withId: "selfie_prompt/preview")
        registrar.register(PromptPlaybackFactory(messenger: messenger), withId: "selfie_prompt/playback")

        engine.onEvent = { [weak self] event in
            self?.eventSink?(event)
        }
    }

    private var permissionLocale: String?
    private weak var permissionAlert: UIAlertController?

    // Only user actions enter here. Recognition retries must stay silent.
    private func missingAccess(_ action: String) -> [Int] {
        var missing = [Int]()
        if ["entry", "video", "camera"].contains(action),
           AVCaptureDevice.authorizationStatus(for: .video) == .denied { missing.append(0) }
        if ["entry", "video", "audio", "tracking"].contains(action),
           AVCaptureDevice.authorizationStatus(for: .audio) == .denied { missing.append(1) }
        if ["entry", "tracking"].contains(action),
           SFSpeechRecognizer.authorizationStatus() == .denied { missing.append(2) }
        if action == "saveVideoToPhotos", PHPhotoLibrary.authorizationStatus(for: .addOnly) == .denied { missing.append(3) }
        if action == "deleteFromAlbum", PHPhotoLibrary.authorizationStatus(for: .readWrite) == .denied { missing.append(3) }
        if action == "getCurrentPlaceName", CLLocationManager().authorizationStatus == .denied { missing.append(4) }
        return missing
    }

    private func explainAccess(_ missing: [Int]) {
        guard !missing.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.permissionAlert == nil,
                  let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }),
                  var host = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else { return }
            while let next = host.presentedViewController { host = next }
            guard !(host is UIAlertController) else { return }
            let locale = self.permissionLocale ?? Locale.preferredLanguages.first ?? "en"
            let key = locale.hasPrefix("zh") && ["Hant","TW","HK","MO"].contains(where: { locale.contains($0) }) ? "zh-Hant" : String(locale.prefix(2))
            let strings: [String: [String]] = [
                "zh": ["相机","麦克风","语音识别","照片","定位","要在设置中开启以下权限吗？","取消","去设置"],
                "zh-Hant": ["相機","麥克風","語音辨識","照片","定位","要前往設定開啟以下權限嗎？","取消","前往設定"],
                "ja": ["カメラ","マイク","音声認識","写真","位置情報","設定でアクセスを許可しますか？","キャンセル","設定を開く"],
                "ko": ["카메라","마이크","음성 인식","사진","위치","설정에서 다음 권한을 허용할까요?","취소","설정 열기"],
                "es": ["Cámara","Micrófono","Reconocimiento de voz","Fotos","Ubicación","¿Permitir el acceso en Ajustes?","Cancelar","Abrir Ajustes"],
                "fr": ["Appareil photo","Micro","Reconnaissance vocale","Photos","Localisation","Autoriser l’accès dans Réglages ?","Annuler","Ouvrir Réglages"],
                "pt": ["Câmera","Microfone","Reconhecimento de fala","Fotos","Localização","Permitir acesso nos Ajustes?","Cancelar","Abrir Ajustes"],
                "de": ["Kamera","Mikrofon","Spracherkennung","Fotos","Standort","Zugriff in den Einstellungen erlauben?","Abbrechen","Einstellungen"],
                "ru": ["Камера","Микрофон","Распознавание речи","Фото","Геопозиция","Разрешить доступ в настройках?","Отмена","Настройки"],
                "ar": ["الكاميرا","الميكروفون","التعرف على الكلام","الصور","الموقع","هل تريد السماح بالوصول في الإعدادات؟","إلغاء","فتح الإعدادات"]
            ]
            let copy = strings[key] ?? ["Camera","Microphone","Speech Recognition","Photos","Location","Allow access in Settings?","Cancel","Open Settings"]
            let alert = UIAlertController(title: copy[5], message: missing.map { copy[$0] }.joined(separator: "\n"), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: copy[6], style: .cancel))
            alert.addAction(UIAlertAction(title: copy[7], style: .default) { _ in
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            })
            self.permissionAlert = alert
            host.present(alert, animated: true)
        }
    }

    private func handle(call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "editClip":
            let arguments = call.arguments as? [String: Any] ?? [:]
            Task { @MainActor in
                ClipPresenter.open(arguments, result: result)
            }

        case "checkFeatureAccess":
            let missing = missingAccess(call.arguments as? String ?? "")
            explainAccess(missing)
            result(missing.isEmpty)

        case "requestAuth":
            let prior = missingAccess("entry")
            engine.requestPermissions { grants in
                self.explainAccess(prior)
                result(grants)
            }

        case "prepareExposure":
            engine.prepareExposure(result: result)

        case "startRecord":
            do {
                try engine.startRecord()
                result(["started": true, "path": NSNull(), "duration": 0.0])
            } catch let error as CaptureEngineError {
                NSLog("[PromptCapture] startRecord failed %@: %@", error.code, error.message)
                result(FlutterError(code: error.code, message: error.message, details: error.details))
            } catch {
                NSLog("[PromptCapture] startRecord failed unknown: %@", error.localizedDescription)
                result(FlutterError(code: "unknown", message: error.localizedDescription, details: nil))
            }

        case "pauseRecord":
            engine.pauseRecord { outcome in
                switch outcome {
                case .success:
                    result(["paused": true])
                case .failure(let error):
                    result(FlutterError(code: error.code, message: error.message, details: error.details))
                }
            }

        case "resumeRecord":
            do {
                try engine.resumeRecord()
                result(["resumed": true])
            } catch let error as CaptureEngineError {
                result(FlutterError(code: error.code, message: error.message, details: error.details))
            } catch {
                result(FlutterError(code: "unknown", message: error.localizedDescription, details: nil))
            }

        case "pauseAudioRecord":
            engine.pauseAudioRecord { outcome in
                switch outcome {
                case .success:
                    result(["paused": true])
                case .failure(let error):
                    result(FlutterError(code: error.code, message: error.message, details: error.details))
                }
            }

        case "resumeAudioRecord":
            do {
                try engine.resumeAudioRecord()
                result(["resumed": true])
            } catch let error as CaptureEngineError {
                result(FlutterError(code: error.code, message: error.message, details: error.details))
            } catch {
                result(FlutterError(code: "unknown", message: error.localizedDescription, details: nil))
            }

        case "setRecognitionLocale":
            let locale = (call.arguments as? [String: Any])?["locale"] as? String
            permissionLocale = locale
            engine.setRecognitionLocaleOverride(locale)
            if let locale = locale {
                result(["locale": locale])
            } else {
                result(["locale": NSNull()])
            }

        case "stopRecord":
            engine.stopRecord { outcome in
                switch outcome {
                case .success(let payload):
                    result(payload)
                case .failure(let error):
                    NSLog("[PromptCapture] stopRecord failed %@: %@", error.code, error.message)
                    result(FlutterError(code: error.code, message: error.message, details: error.details))
                }
            }

        case "startAudioRecord":
            do {
                try engine.startAudioRecord()
                result(["started": true])
            } catch let error as CaptureEngineError {
                NSLog("[PromptCapture] startAudioRecord failed %@: %@", error.code, error.message)
                result(FlutterError(code: error.code, message: error.message, details: error.details))
            } catch {
                result(FlutterError(code: "unknown", message: error.localizedDescription, details: nil))
            }

        case "saveVideoToPhotos":
            explainAccess(missingAccess(call.method))
            guard let args = call.arguments as? [String: Any],
                  let path = args["path"] as? String, !path.isEmpty else {
                result(FlutterError(code: "invalid_args", message: "缺少视频文件路径", details: nil))
                return
            }
            engine.saveToAlbum(url: URL(fileURLWithPath: path)) { album in
                result(album)
            }

        case "previewMedia":
            guard let args = call.arguments as? [String: Any],
                  let path = args["path"] as? String, !path.isEmpty else {
                result(FlutterError(code: "invalid_args", message: "缺少媒体文件路径", details: nil))
                return
            }
            engine.previewMedia(path: path, result: result)

        case "getVideoThumbnail":
            guard let args = call.arguments as? [String: Any],
                  let path = args["path"] as? String, !path.isEmpty else {
                result(FlutterError(code: "invalid_args", message: "缺少视频文件路径", details: nil))
                return
            }
            engine.videoThumbnail(path: path, result: result)

        case "deleteFromAlbum":
            explainAccess(missingAccess(call.method))
            guard let args = call.arguments as? [String: Any],
                  let assetId = args["assetId"] as? String, !assetId.isEmpty else {
                result(FlutterError(code: "invalid_args", message: "缺少相册资产标识", details: nil))
                return
            }
            engine.deleteFromAlbum(assetId: assetId, result: result)

        case "getCurrentPlaceName":
            explainAccess(missingAccess(call.method))
            engine.fetchPlaceName(result: result)

        case "stopAudioRecord":
            engine.stopAudioRecord { outcome in
                switch outcome {
                case .success(let payload):
                    result(payload)
                case .failure(let error):
                    NSLog("[PromptCapture] stopAudioRecord failed %@: %@", error.code, error.message)
                    result(FlutterError(code: error.code, message: error.message, details: error.details))
                }
            }

        case "switchCamera":
            do {
                let mirror = (call.arguments as? [String: Any])?["mirror"] as? Bool ?? false
                let position = try engine.switchCamera(mirror: mirror)
                result(["position": position])
            } catch let error as CaptureEngineError {
                result(FlutterError(code: error.code, message: error.message, details: error.details))
            } catch {
                result(FlutterError(code: "unknown", message: error.localizedDescription, details: nil))
            }

        case "setPreviewMirror":
            if let mirror = (call.arguments as? [String: Any])?["mirror"] as? Bool {
                engine.setMirror(mirror)
            }
            result(nil)

        case "cancelRecord":
            engine.cancelRecord {
                result(["cancelled": true])
            }

        case "recoverRecordings":
            let args = call.arguments as? [String: Any]
            recoverRecordings(known: Set(args?["known"] as? [String] ?? []), result: result)

        case "getDocumentsDir":
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            result(docs.path)

        case "getRecognitionLocale":
            engine.resolveLocaleAsync { outcome in
                switch outcome {
                case .success(let payload):
                    result(payload)
                case .failure(let error):
                    NSLog("[PromptCapture] getRecognitionLocale failed %@: %@", error.code, error.message)
                    result(FlutterError(code: error.code, message: error.message, details: error.details))
                }
            }

        case "startRecognition":
            engine.startRecognitionAsync { outcome in
                switch outcome {
                case .success(let payload):
                    result(payload)
                case .failure(let error):
                    NSLog("[PromptCapture] startRecognition failed %@: %@", error.code, error.message)
                    result(FlutterError(code: error.code, message: error.message, details: error.details))
                }
            }

        case "stopRecognition":
            engine.stopRecognition()
            result(["stopped": true])

        default:
            result(FlutterError(code: "not_implemented", message: "未知通道方法：\(call.method)", details: nil))
        }
    }
}

extension PromptCaptureBridge: FlutterStreamHandler {
    func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        eventSink = events
        return nil
    }

    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        eventSink = nil
        return nil
    }
}

/// 预览 PlatformView 工厂：viewType = `selfie_prompt/preview`。
final class PromptPreviewFactory: NSObject, FlutterPlatformViewFactory {
    private let engine: PromptCaptureEngine

    init(engine: PromptCaptureEngine) {
        self.engine = engine
    }

    func create(withFrame frame: CGRect,
                viewIdentifier viewId: Int64,
                arguments args: Any?) -> any FlutterPlatformView {
        let mirror = (args as? [String: Any])?["mirror"] as? Bool ?? true
        return PromptPreviewPlatformView(frame: frame, engine: engine, mirror: mirror)
    }

    func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
        return FlutterStandardMessageCodec.sharedInstance()
    }
}

private final class PromptPreviewPlatformView: NSObject, FlutterPlatformView {
    private let previewView: PromptPreviewUIView

    init(frame: CGRect, engine: PromptCaptureEngine, mirror: Bool) {
        previewView = PromptPreviewUIView(frame: frame, engine: engine, mirror: mirror)
    }

    func view() -> UIView {
        return previewView
    }
}

private final class PromptPreviewUIView: UIView {
    private let engine: PromptCaptureEngine

    init(frame: CGRect, engine: PromptCaptureEngine, mirror: Bool) {
        self.engine = engine
        super.init(frame: frame)
        backgroundColor = .black
        engine.attachPreview(to: self, mirror: mirror)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let layer = engine.previewLayerForPreview else { return }
        layer.frame = bounds
        // Rotate the viewfinder independently of the recording's fixed orientation.
        guard let scene = window?.windowScene, let connection = layer.connection,
              connection.isVideoOrientationSupported else { return }
        let direction: AVCaptureVideoOrientation
        switch scene.interfaceOrientation {
        case .landscapeLeft: direction = .landscapeLeft
        case .landscapeRight: direction = .landscapeRight
        case .portraitUpsideDown: direction = .portraitUpsideDown
        case .portrait: direction = .portrait
        default: return
        }
        if connection.videoOrientation != direction { connection.videoOrientation = direction }
    }
}

/// 回放 PlatformView 工厂：viewType = `selfie_prompt/playback`，
/// 创建参数 {path}；每视图一条通道 `selfie_prompt/playback/<viewId>`，
/// Dart -> 原生：play / pause / restart；原生 -> Dart：onProgress
/// {position, duration, ended}（秒）。录完进回放页自动从头播放。
final class PromptPlaybackFactory: NSObject, FlutterPlatformViewFactory {
    private let messenger: FlutterBinaryMessenger

    init(messenger: FlutterBinaryMessenger) {
        self.messenger = messenger
    }

    func create(withFrame frame: CGRect,
                viewIdentifier viewId: Int64,
                arguments args: Any?) -> any FlutterPlatformView {
        let path = (args as? [String: Any])?["path"] as? String ?? ""
        return PromptPlaybackPlatformView(
            frame: frame, viewId: viewId, path: path, messenger: messenger)
    }

    func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
        return FlutterStandardMessageCodec.sharedInstance()
    }
}

private final class PromptPlaybackPlatformView: NSObject, FlutterPlatformView {
    private let playbackView: PromptPlaybackUIView

    init(frame: CGRect, viewId: Int64, path: String,
         messenger: FlutterBinaryMessenger) {
        playbackView = PromptPlaybackUIView(
            frame: frame, viewId: viewId, path: path, messenger: messenger)
    }

    func view() -> UIView {
        return playbackView
    }
}

private final class PromptPlaybackUIView: UIView {
    private let player: AVPlayer
    private let playerLayer: AVPlayerLayer
    private let channel: FlutterMethodChannel
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?

    init(frame: CGRect, viewId: Int64, path: String,
         messenger: FlutterBinaryMessenger) {
        let item = AVPlayerItem(url: URL(fileURLWithPath: path))
        player = AVPlayer(playerItem: item)
        playerLayer = AVPlayerLayer(player: player)
        channel = FlutterMethodChannel(
            name: "selfie_prompt/playback/\(viewId)", binaryMessenger: messenger)
        super.init(frame: frame)
        backgroundColor = .black
        playerLayer.videoGravity = .resizeAspectFill
        layer.addSublayer(playerLayer)

        channel.setMethodCallHandler { [weak self] call, result in
            guard let self = self else { result(nil); return }
            switch call.method {
            case "play":
                self.player.play()
            case "pause":
                self.player.pause()
            case "restart":
                self.player.seek(to: .zero) { _ in self.player.play() }
            default:
                result(FlutterMethodNotImplemented)
                return
            }
            result(nil)
        }

        // 每 0.25 秒回报进度；播完回报 ended，Dart 侧显示重播态。
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            self?.reportProgress(ended: false, at: time)
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.reportProgress(ended: true, at: self.player.currentTime())
        }

        player.play()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func reportProgress(ended: Bool, at time: CMTime) {
        let duration = player.currentItem?.duration.seconds ?? 0
        channel.invokeMethod("onProgress", arguments: [
            "position": time.seconds.isFinite ? time.seconds : 0,
            "duration": duration.isFinite ? duration : 0,
            "ended": ended,
        ])
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer.frame = bounds
    }

    deinit {
        player.pause()
        if let timeObserver = timeObserver {
            player.removeTimeObserver(timeObserver)
        }
        if let endObserver = endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        channel.setMethodCallHandler(nil)
    }
}
