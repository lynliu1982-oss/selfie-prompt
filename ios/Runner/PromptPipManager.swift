import AVFoundation
import AVKit
import CoreMedia
import Flutter
import UIKit

/// 悬浮提词画中画：把提示词文本渲染成视频帧，经 AVSampleBufferDisplayLayer
/// 喂给 AVPictureInPictureController，小窗可浮在抖音 / 视频号等其他 App 之上。
/// 画中画视频帧是不透明的，背景用深色实色（视觉上近似半透明卡片），文字高亮当前行。
/// 需要 iOS 15+，并依赖 Info.plist 的 audio 后台模式保活。
final class PromptPipManager: NSObject {
    static let shared = PromptPipManager()

    private var methodChannel: FlutterMethodChannel?
    private var displayLayer: AVSampleBufferDisplayLayer?
    private var pipController: AVPictureInPictureController?
    private var displayLink: CADisplayLink?
    /// 音频会话是不是本轮 PiP 激活的：只有我们激活的才可以在 teardown 时反激活，
    /// 采集（录像 / 录音 / 识别）共用的会话绝不能在这里停掉。
    private var didActivateAudioSession = false
    /// 启动失败时的诊断快照（写进报错提示，用户截图发来就能定位）：
    /// 切会话前后的类别、是否走了先停再切的兜底、起小窗那一刻
    /// isPictureInPicturePossible 是不是 true。
    private var diagCategoryBefore = ""
    private var diagCategoryAfter = ""
    private var diagFallbackUsed = false
    private var diagPossibleAtStart = false
    private var formatDescription: CMVideoFormatDescription?
    private var frameIndex: Int64 = 0
    private var scrollOffset: CGFloat = 0
    private var paused = false

    private var lines: [String] = []
    private var fontSize: CGFloat = 36
    private var speed: CGFloat = 14
    private var contentHeight: CGFloat = 0

    private let frameWidth = 640
    private let frameHeight = 360
    private let horizontalPadding: CGFloat = 28
    private let lineSpacing: CGFloat = 12

    private override init() {}

    var isActive: Bool { pipController?.isPictureInPictureActive == true }

    func configure(registrar: FlutterApplicationRegistrar) {
        let messenger = registrar.messenger()
        methodChannel = FlutterMethodChannel(name: "selfie_prompt/pip", binaryMessenger: messenger)
        methodChannel?.setMethodCallHandler { [weak self] call, result in
            self?.handle(call: call, result: result)
        }
    }

    private func handle(call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "startPip":
            guard let args = call.arguments as? [String: Any],
                  let text = args["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                result(FlutterError(code: "invalid_args", message: "提示词文本为空", details: nil))
                return
            }
            let fontSize = (args["fontSize"] as? NSNumber)?.doubleValue ?? 36
            let speed = (args["speed"] as? NSNumber)?.doubleValue ?? 14
            do {
                try startPip(text: text, fontSize: CGFloat(fontSize), speed: CGFloat(speed))
                result(["started": true])
            } catch let error as PipError {
                result(FlutterError(code: error.code, message: error.message, details: nil))
            } catch {
                result(FlutterError(code: "pip_start_failed", message: error.localizedDescription, details: nil))
            }
        case "stopPip":
            stopPip()
            result(["stopped": true])
        case "pausePip":
            paused = true
            result(nil)
        case "resumePip":
            paused = false
            result(nil)
        case "isPipActive":
            result(isActive)
        default:
            result(FlutterError(code: "not_implemented", message: "未知通道方法：\(call.method)", details: nil))
        }
    }

    private func startPip(text: String, fontSize: CGFloat, speed: CGFloat) throws {
        guard #available(iOS 15.0, *) else {
            throw PipError(code: "pip_unsupported", message: "悬浮画中画需要 iOS 15 及以上")
        }
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            throw PipError(code: "pip_unsupported", message: "当前设备不支持画中画")
        }
        if isActive { stopPip() }

        // 音频会话保活：切到后台后仍能继续出帧。
        // 33 的教训：预览已把会话设成 playAndRecord，这时直接启动画中画，
        // isPictureInPicturePossible 一直是 false，startPictureInPicture()
        // 就是静默无操作（不回调成功也不回调失败），点悬浮看起来“没有反应”。
        // 悬浮只是把提示板浮起来，不启动录音 / 录像，所以直接按 32 的做法
        // 切到 playback，画中画才能起得来。
        // 38 的教训（36 的诊断）：会话已切到 playback、可启动是、
        // 已出帧 151，小窗却 5 秒都没出来——切会话本身没问题，
        // 问题出在启动迟迟不完成。最可疑的是 35 加的“先停再切”兜底：
        // 32 没有它，那时是能弹的；先停掉采集中正在用的会话再切，
        // 可能把采集 / 识别搅乱了，系统一直等不到落稳。所以 38 去掉兜底，
        // 回到 32 的直接切；启动前再等 1 秒让会话落稳。
        let audioSession = AVAudioSession.sharedInstance()
        didActivateAudioSession = false
        diagCategoryBefore = audioSession.category.rawValue
        diagCategoryAfter = diagCategoryBefore
        diagFallbackUsed = false
        diagPossibleAtStart = false
        try? audioSession.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? audioSession.setActive(true)
        diagCategoryAfter = audioSession.category.rawValue
        didActivateAudioSession = true

        self.fontSize = fontSize
        self.speed = speed
        self.lines = wrapLines(text: text)
        let lineHeight = fontSize + lineSpacing
        self.contentHeight = CGFloat(lines.count) * lineHeight
        self.scrollOffset = 0
        self.frameIndex = 0
        self.paused = false

        let layer = AVSampleBufferDisplayLayer()
        layer.videoGravity = .resizeAspect
        self.displayLayer = layer
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        self.pipController = controller

        // 出帧循环：36 换回 32 的 CADisplayLink。33 改成 Timer 之后画中画
        // 再也没起来过——和 32 相比，出帧循环是唯一没改回去的改动，
        // 先回到能用的那版再说；切到后台字会冻住的问题等小窗能起来了再修。
        let link = CADisplayLink(target: self, selector: #selector(renderFrame))
        link.preferredFramesPerSecond = 30
        link.add(to: .main, forMode: .common)
        self.displayLink = link

        // 切走 App 时自动进画中画（兜底：即使点按瞬间没能立即启动，
        // 滑到抖音 / 视频号时小窗也会自动弹出来，不用再按 Home 键）。
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        // 画中画要求图层里已有内容：先同步渲染一帧再启动。
        renderFrame()
        // 启动前等 1 秒让会话切换落稳：36 的诊断证明会话、帧数、可启动
        // 都正常，小窗却 5 秒都没出来，可能是切完会话立刻调 start 时
        // 系统还没缓过来。这 1 秒只是排除时序问题，不改变启动路径。
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self, weak controller] in
            guard let self = self, let controller = controller, self.pipController === controller else { return }
            self.attemptStartPictureInPicture(controller: controller, remainingRetries: 6)
        }
    }

    /// 立即启动画中画；图层尚未就绪（isPictureInPicturePossible 为 false）
    /// 时延迟重试几次，而不是立刻报错。
    private func attemptStartPictureInPicture(controller: AVPictureInPictureController, remainingRetries: Int) {
        diagPossibleAtStart = controller.isPictureInPicturePossible
        if controller.isPictureInPicturePossible || remainingRetries <= 0 {
            controller.startPictureInPicture()
            armStartWatchdog(controller: controller)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self, weak controller] in
            guard let self = self, let controller = controller, self.pipController === controller else { return }
            self.renderFrame()
            self.attemptStartPictureInPicture(controller: controller, remainingRetries: remainingRetries - 1)
        }
    }

    private func shortCategory(_ raw: String) -> String {
        switch raw {
        case AVAudioSession.Category.playAndRecord.rawValue: return "录制"
        case AVAudioSession.Category.playback.rawValue: return "播放"
        default: return raw
        }
    }

    /// 启动失败时的诊断行：会话切前 / 切后的类别、起小窗那一刻
    /// 可启动否、现在可启动否、已出帧数、是否走了兜底。
    /// 用户把报错截图发来就能直接定位，不用再靠猜。
    private func diagLine(controller: AVPictureInPictureController? = nil) -> String {
        let nowPossible = controller.map { $0.isPictureInPicturePossible ? "是" : "否" } ?? "—"
        return "（会话 \(shortCategory(diagCategoryBefore))→\(shortCategory(diagCategoryAfter))，起时可启动 \(diagPossibleAtStart ? "是" : "否")，现在可启动 \(nowPossible)，已出帧 \(frameIndex)，兜底 \(diagFallbackUsed ? "是" : "否")）"
    }

    /// 启动看门狗：startPictureInPicture() 在不可启动时是静默无操作，
    /// 系统既不回调成功也不回调失败；15 秒后还没起来就主动报一次错，
    /// 别让用户对着一个没反应的按钮干等。36 的诊断证明小窗可能起得慢
    /// （5 秒看门狗可能把还没起来的小窗误杀），所以放宽到 15 秒。
    private var startWatchdog: DispatchWorkItem?
    private func armStartWatchdog(controller: AVPictureInPictureController) {
        startWatchdog?.cancel()
        let watchdog = DispatchWorkItem { [weak self, weak controller] in
            guard let self = self, let controller = controller, self.pipController === controller else { return }
            if !controller.isPictureInPictureActive {
                let message = "画中画未能启动，请重试\(self.diagLine(controller: controller))"
                self.teardown()
                self.methodChannel?.invokeMethod("onPipError", arguments: ["message": message])
            }
        }
        startWatchdog = watchdog
        DispatchQueue.main.asyncAfter(deadline: .now() + 15.0, execute: watchdog)
    }

    private func stopPip() {
        if let controller = pipController, controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        }
        teardown()
    }

    private func teardown() {
        startWatchdog?.cancel()
        startWatchdog = nil
        displayLink?.invalidate()
        displayLink = nil
        displayLayer?.flush()
        displayLayer = nil
        pipController = nil
        frameIndex = 0
        // 把会话还给采集：类别切回 playAndRecord 并保持激活，预览 / 识别的
        // 麦克风继续工作。只 setActive(false) 会把采集共用的会话整个停掉，
        // 录像 / 录音 / 识别就没声了（32 关悬浮没声就是这个原因）。
        if didActivateAudioSession {
            try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .videoRecording, options: [.allowBluetoothHFP, .defaultToSpeaker])
            try? AVAudioSession.sharedInstance().setActive(true)
        }
        didActivateAudioSession = false
    }

    private func maxOffset() -> CGFloat {
        max(0, contentHeight - CGFloat(frameHeight) + 40)
    }

    @objc private func renderFrame() {
        guard let layer = displayLayer, !paused else { return }
        guard layer.isReadyForMoreMediaData else { return }
        scrollOffset += speed / 30.0
        if scrollOffset > maxOffset() { scrollOffset = maxOffset() }
        guard let sampleBuffer = makeSampleBuffer() else { return }
        layer.enqueue(sampleBuffer)
        frameIndex += 1
    }

    private func makeSampleBuffer() -> CMSampleBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, frameWidth, frameHeight, kCVPixelFormatType_32BGRA, nil, &pixelBuffer)
        guard status == kCVReturnSuccess, let buffer = pixelBuffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        guard let context = CGContext(
            data: baseAddress,
            width: frameWidth,
            height: frameHeight,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        drawFrame(in: context)
        if formatDescription == nil {
            var desc: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &desc)
            formatDescription = desc
        }
        guard let formatDescription = formatDescription else { return nil }
        let pts = CMTime(value: frameIndex, timescale: 30)
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        let sbStatus = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil,
            imageBuffer: buffer,
            formatDescription: formatDescription,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        )
        guard sbStatus == noErr else { return nil }
        return sampleBuffer
    }

    private func drawFrame(in context: CGContext) {
        // 深色背景（画中画视频帧不透明，用深色实色模拟半透明卡片）。
        context.setFillColor(UIColor(red: 0.08, green: 0.08, blue: 0.08, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: frameWidth, height: frameHeight))
        // 翻转坐标系，之后按左上原点排版。
        context.translateBy(x: 0, y: CGFloat(frameHeight))
        context.scaleBy(x: 1, y: -1)

        let font = UIFont.boldSystemFont(ofSize: fontSize)
        let lineHeight = fontSize + lineSpacing
        let centerY = CGFloat(frameHeight) / 2
        var currentIndex = 0
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for index in lines.indices {
            let lineCenterY = CGFloat(index) * lineHeight + lineHeight / 2 - scrollOffset
            let distance = abs(lineCenterY - centerY)
            if distance < bestDistance { bestDistance = distance; currentIndex = index }
        }
        for (index, line) in lines.enumerated() {
            let y = CGFloat(index) * lineHeight - scrollOffset
            guard y + lineHeight > 0, y < CGFloat(frameHeight) else { continue }
            let color: UIColor = index == currentIndex
                ? UIColor(red: 1, green: 0.84, blue: 0, alpha: 1)
                : UIColor.white
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let rect = CGRect(
                x: horizontalPadding,
                y: y,
                width: CGFloat(frameWidth) - horizontalPadding * 2,
                height: fontSize + 8
            )
            (line as NSString).draw(with: rect, options: [.usesLineFragmentOrigin], attributes: attributes, context: nil)
        }
    }

    private func wrapLines(text: String) -> [String] {
        let font = UIFont.boldSystemFont(ofSize: fontSize)
        let maxWidth = CGFloat(frameWidth) - horizontalPadding * 2
        var result: [String] = []
        for paragraph in text.components(separatedBy: .newlines) {
            let trimmed = paragraph.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            var current = ""
            for ch in trimmed {
                let candidate = current + String(ch)
                let width = (candidate as NSString).size(withAttributes: [.font: font]).width
                if width > maxWidth, !current.isEmpty {
                    result.append(current)
                    current = String(ch)
                } else {
                    current = candidate
                }
            }
            if !current.isEmpty { result.append(current) }
        }
        return result.isEmpty ? ["（无提示词）"] : result
    }
}

private struct PipError: Error {
    let code: String
    let message: String
}

extension PromptPipManager: AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {
        paused = !playing
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        paused
    }

    func pictureInPictureControllerShouldProhibitBackgroundAudioPlayback(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        // 本 App 的画中画只放无声提词，不播音频，不禁止后台音频。
        false
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, skipByInterval skipInterval: CMTime) async {
        scrollOffset = max(0, min(maxOffset(), scrollOffset + CGFloat(skipInterval.seconds) * speed))
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {
        // 渲染分辨率固定 640x360，不随画中画窗口大小调整。
    }
}

extension PromptPipManager: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        // 小窗真正弹出来了才报 started；点按后立即报会误导（当时可能还没起起来）。
        startWatchdog?.cancel()
        startWatchdog = nil
        methodChannel?.invokeMethod("onPipStarted", arguments: nil)
    }

    func pictureInPictureControllerDidStopPlayback(_ pictureInPictureController: AVPictureInPictureController) {
        teardown()
        methodChannel?.invokeMethod("onPipStopped", arguments: nil)
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        let message = "\(error.localizedDescription)\(self.diagLine(controller: pictureInPictureController))"
        teardown()
        methodChannel?.invokeMethod("onPipError", arguments: ["message": message])
    }
}

/// MethodChannel `selfie_prompt/pip` 绑定。
final class PromptPipBridge: NSObject {
    static let shared = PromptPipBridge()
    private override init() {}

    func configure(registrar: FlutterApplicationRegistrar) {
        PromptPipManager.shared.configure(registrar: registrar)
    }
}
