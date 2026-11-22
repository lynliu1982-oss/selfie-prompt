import Flutter
import UIKit
import AVFoundation
import Speech
import Photos
import CoreMedia
import CoreVideo
import AudioToolbox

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
final class PromptCaptureEngine: NSObject {
    static let shared = PromptCaptureEngine()

    private let sessionQueue = DispatchQueue(label: "prompt.capture.session", qos: .userInitiated)
    private let outputQueue = DispatchQueue(label: "prompt.capture.output", qos: .userInitiated)
    /// 语种匹配 / 识别器创建放到该串行后台队列，避免阻塞主线程。
    private let localeQueue = DispatchQueue(label: "prompt.capture.locale", qos: .userInitiated)
    private var cachedSupportedLocales: Set<Locale>?
    private var cachedLocaleKey: [String]?
    private var cachedResolved: ResolvedLocale?

    private var session: AVCaptureSession?
    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var videoOutput: AVCaptureVideoDataOutput?
    private var audioOutput: AVCaptureAudioDataOutput?

    private var writer: AVAssetWriter?
    private var videoWriterInput: AVAssetWriterInput?
    private var audioWriterInput: AVAssetWriterInput?
    private var writerStarted = false
    private var recording = false
    private var recordStartDate: Date?
    private var outputURL: URL?

    private var recognizer: SFSpeechRecognizer?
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
    /// 收尾流程：endAudio 后先等 final / 错误，超时兜底，再 cancel 清理。
    private var recognitionStopAt: Date?
    private var recognitionCleanedUp = false
    private var recognitionStopWatchdog: Timer?
    private var audioOutputAttachedAt: Date?
    private var resolvedLocale: ResolvedLocale?

    private var converter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?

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

    /// 全 App 唯一的音频会话占用者：采集与识别共用，不允许第二处再激活。
    private func activateAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .videoRecording, options: [.allowBluetoothHFP, .defaultToSpeaker])
            try session.setActive(true, options: [])
        } catch {
            throw CaptureEngineError(code: "audio_session_failed", message: "音频会话启动失败：\(error.localizedDescription)")
        }
    }

    /// 启动采集会话（供预览 PlatformView 创建后调用）。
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
        // 前置自拍镜像在原生预览层连接上处理，避免 Dart 侧 Transform 套 PlatformView 导致图层异常。
        if let connection = layer.connection {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = mirror
        }
        if layer.superlayer == nil {
            view.layer.addSublayer(layer)
        }
        sessionQueue.async {
            guard let session = self.session, !session.isRunning else { return }
            session.startRunning()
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

    /// 方向映射到视频 connection 的旋转角（度）：
    /// portrait 0 / landscapeLeft 90 / portraitUpsideDown 180 / landscapeRight 270。
    /// 旋转只在 connection 上设一次，writer input 不再叠加 transform；文件不做前置镜像。
    private func orientationAngle(for orientation: UIDeviceOrientation) -> (Int, Bool) {
        switch orientation {
        case .portrait:
            return (0, true)
        case .portraitUpsideDown:
            return (180, true)
        case .landscapeLeft:
            return (90, false)
        case .landscapeRight:
            return (270, false)
        default:
            return (0, true)
        }
    }

    /// 把旋转角写到视频 connection（iOS 17 videoRotationAngle，老版本回退 videoOrientation）。
    private func applyConnectionRotation(angle: Int) {
        guard let connection = videoOutput?.connection(with: .video) else { return }
        if #available(iOS 17.0, *) {
            connection.videoRotationAngle = CGFloat(angle)
        } else {
            switch angle {
            case 90: connection.videoOrientation = .landscapeRight
            case 180: connection.videoOrientation = .portraitUpsideDown
            case 270: connection.videoOrientation = .landscapeLeft
            default: connection.videoOrientation = .portrait
            }
        }
    }

    private func makeWriter() throws -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyyMMdd_HHmmss"
        let url = docs.appendingPathComponent("prompt_capture_\(stamp.string(from: Date())).mp4")

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(url: url, fileType: .mp4)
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

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 2_500_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(videoInput) else {
            throw CaptureEngineError(code: "writer_setup_failed", message: "无法添加视频轨")
        }
        writer.add(videoInput)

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
        self.videoWriterInput = videoInput
        self.audioWriterInput = audioInput
        self.writerStarted = false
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
            self.applyConnectionRotation(angle: angle)
            _ = try makeWriter()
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
    func stopRecord(completion: @escaping (Result<[String: Any], CaptureEngineError>) -> Void) {
        sessionQueue.async {
            guard self.recording, let writer = self.writer, let url = self.outputURL else {
                completion(.failure(CaptureEngineError(code: "not_recording", message: "当前没有正在录制的视频")))
                return
            }
            self.recording = false
            let duration = self.recordStartDate.map { Date().timeIntervalSince($0) } ?? 0

            self.videoWriterInput?.markAsFinished()
            self.audioWriterInput?.markAsFinished()
            writer.finishWriting {
                if writer.status == .completed {
                    let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
                    let fileSize = size?.int64Value ?? 0
                    NSLog("[PromptCapture] writer completed: %@, size=%lld", url.lastPathComponent, fileSize)
                    self.cleanupWriter()
                    self.saveToAlbum(url: url) { album in
                        let result: [String: Any] = [
                            "path": url.path,
                            "duration": duration,
                            "fileSizeBytes": fileSize,
                            "album": album,
                        ]
                        DispatchQueue.main.async {
                            self.emit([
                                "type": "recording",
                                "status": "stopped",
                                "path": url.path,
                                "duration": duration,
                            ])
                            completion(.success(result))
                        }
                    }
                } else {
                    let underlying = writer.error ?? NSError(domain: "PromptCapture", code: -1, userInfo: nil)
                    self.cleanupWriter()
                    try? FileManager.default.removeItem(at: url)
                    DispatchQueue.main.async {
                        completion(.failure(CaptureEngineError(
                            code: "writer_finish_failed",
                            message: "视频落盘失败：\(underlying.localizedDescription)",
                        )))
                    }
                }
            }
        }
    }

    /// 以 addOnly 方式把视频写入系统相册；失败不删除沙盒文件，结果回传给 Dart。
    private func saveToAlbum(url: URL, completion: @escaping ([String: Any]) -> Void) {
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

    /// 取消录像并删除未落盘完成的文件。
    func cancelRecord() {
        sessionQueue.async {
            self.recording = false
            if let url = self.outputURL {
                try? FileManager.default.removeItem(at: url)
            }
            self.cleanupWriter()
            DispatchQueue.main.async {
                self.emit(["type": "recording", "status": "cancelled"])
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

        self.recognizer = recognizer
        self.recognitionRequest = request
        self.recognitionTask = task
        self.resolvedLocale = resolved
        self.recognizing = true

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

    /// 取消并置空识别任务 / 请求，拆除识别链路；打拆除时间点与本轮计数、最后错误码。
    private func cleanupRecognition() {
        guard !recognitionCleanedUp else { return }
        recognitionCleanedUp = true
        recognitionStopWatchdog?.invalidate()
        recognitionStopWatchdog = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest = nil
        recognizing = false
        emitDiag("audio_output_detach", [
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
        let preferred = Locale.preferredLanguages
        if cachedLocaleKey == preferred, let cached = cachedResolved { return cached }
        let supported = supportedLocaleList()
        let supportedIds = supported.map { $0.identifier }
        let normalizedSupported = Set(supportedIds.map { Self.normalizeId($0) })
        // supported 侧同样去掉 region：preferred `en` 可命中 supported `en-US`。
        let supportedBase = Set(
            supportedIds.compactMap { Self.stripRegion($0) }.map { Self.normalizeId($0) }
        )
        var tried: [String] = []

        for preferred in Locale.preferredLanguages {
            let forms = Self.candidateForms(preferred)

            // 1) 全等（忽略大小写与下划线/连字符）→ 2) 去掉 region 后互比。
            for form in forms {
                tried.append(form)
                if let hit = Self.match(form, in: supportedIds, normalized: normalizedSupported) {
                    return try makeResolved(identifier: hit)
                }
                let baseKey = Self.normalizeId(form)
                if supportedBase.contains(baseKey),
                   let hit = supportedIds.first(where: { Self.stripRegion($0).map(Self.normalizeId) == baseKey }) {
                    return try makeResolved(identifier: hit)
                }
            }

            // 3) script ↔ region 常规映射。
            for form in forms {
                let key = Self.normalizeId(form)
                if let mapped = Self.scriptRegionMap[key] {
                    tried.append(mapped)
                    if let hit = Self.match(mapped, in: supportedIds, normalized: normalizedSupported) {
                        return try makeResolved(identifier: hit)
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

    private func makeResolved(identifier: String) throws -> ResolvedLocale {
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
        cachedLocaleKey = Locale.preferredLanguages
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
            handleVideoSample(sampleBuffer)
        } else {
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
        // 1) 音频轨写入 mp4。
        if recording,
           let writer = writer,
           let audioInput = audioWriterInput,
           writerStarted,
           writer.status == .writing {
            if audioInput.isReadyForMoreMediaData {
                audioInput.append(sampleBuffer)
            }
        }

        // 2) 转 PCM 喂给识别请求。
        guard recognizing, let request = recognitionRequest else { return }
        recognitionTapCount += 1
        guard let pcmBuffer = makePCMBuffer(from: sampleBuffer) else {
            emitError(code: "pcm_conversion_failed", message: "无法从音频帧构建 PCM 缓冲区")
            return
        }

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

        if converter == nil {
            // 识别目标：Float32 / 单声道 / 非交错 / 16k，SFSpeech 对该格式最稳。
            guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                              sampleRate: 16000,
                                              channels: 1,
                                              interleaved: false) else {
                emitError(code: "pcm_conversion_failed", message: "无法构造识别目标 PCM 格式")
                return
            }
            guard let conv = AVAudioConverter(from: pcmBuffer.format, to: target) else {
                emitError(code: "pcm_conversion_failed", message: "音频格式转换器初始化失败")
                return
            }
            converter = conv
            targetFormat = target
        }
        guard let targetFormat = targetFormat, let converter = converter else { return }

        let ratio = targetFormat.sampleRate / pcmBuffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(pcmBuffer.frameLength) * ratio + 16)
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
            emitError(code: "pcm_conversion_failed", message: "识别 PCM 缓冲区分配失败")
            return
        }

        var inputUsed = false
        let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
            if inputUsed {
                outStatus.pointee = .noDataNow
                return nil
            }
            inputUsed = true
            outStatus.pointee = .haveData
            return pcmBuffer
        }

        var conversionError: NSError?
        let status = converter.convert(to: outBuffer, error: &conversionError, withInputFrom: inputBlock)
        if status == .error, let err = conversionError {
            emitDiag("recognition_converter_error", [
                "domain": err.domain,
                "errorCode": err.code,
                "message": err.localizedDescription,
                "tapCount": recognitionTapCount,
            ])
            emitError(code: "pcm_conversion_failed", message: "PCM 格式转换失败：\(err.localizedDescription)")
            return
        }
        guard status == .haveData, outBuffer.frameLength > 0 else { return }
        request.append(outBuffer)
        recognitionBufferCount += 1
    }

    /// 从音频 CMSampleBuffer 拷贝出 PCM 缓冲区（当前 SDK 无 sampleBuffer 构造器，按 ASBD 手动拷贝）。
    private func makePCMBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) else { return nil }
        guard var asbd = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc)?.pointee else { return nil }
        guard let format = AVAudioFormat(streamDescription: &asbd) else { return nil }
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frames > 0 else { return nil }
        guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        pcm.frameLength = AVAudioFrameCount(frames)

        var audioBufferList = AudioBufferList()
        var blockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: &audioBufferList,
            bufferListSize: MemoryLayout<AudioBufferList>.size(ofValue: audioBufferList),
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return nil }

        let buffers = UnsafeMutableAudioBufferListPointer(&audioBufferList)
        let channelCount = Int(format.channelCount)
        let bytesPerFrame = Int(format.streamDescription.pointee.mBytesPerFrame)
        let byteCount = Int(frames) * bytesPerFrame

        if format.commonFormat == .pcmFormatInt16 {
            guard let dst = pcm.int16ChannelData else { return nil }
            for ch in 0..<channelCount {
                guard let srcData = buffers[ch].mData else { continue }
                dst[ch].withMemoryRebound(to: UInt8.self, capacity: byteCount) { dstBytes in
                    memcpy(dstBytes, srcData, byteCount)
                }
            }
        } else {
            guard let dst = pcm.floatChannelData else { return nil }
            for ch in 0..<channelCount {
                guard let srcData = buffers[ch].mData else { continue }
                dst[ch].withMemoryRebound(to: UInt8.self, capacity: byteCount) { dstBytes in
                    memcpy(dstBytes, srcData, byteCount)
                }
            }
        }
        return pcm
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

        engine.onEvent = { [weak self] event in
            self?.eventSink?(event)
        }
    }

    private func handle(call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "requestAuth":
            engine.requestPermissions { grants in
                result(grants)
            }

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

        case "cancelRecord":
            engine.cancelRecord()
            result(["cancelled": true])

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
        engine.previewLayerForPreview?.frame = bounds
    }
}
