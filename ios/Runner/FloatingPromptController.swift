import AVKit
import AVFoundation
import CoreMedia
import CoreText
import CoreVideo
import Flutter
import UIKit

/// AVKit owns the floating window and its gestures. Keep pagination and rendering
/// native so its playback controls can turn pages when Flutter is in the background.
final class FloatingPromptController: NSObject {
    static let shared = FloatingPromptController()

    private static let videoWidth = 640
    private static let videoHeight = 360
    private let textBounds = CGRect(x: 34, y: 44, width: 572, height: 272)
    private var channel: FlutterMethodChannel?
    private var controller: AVPictureInPictureController?
    private var displayLayer: AVSampleBufferDisplayLayer?
    private var timebase: CMTimebase?
    private var framesetter: CTFramesetter?
    private var pages: [CFRange] = []
    private var pageIndex = 0
    private var following = false
    private var speechOffset = 0
    private var speechAvailable = false
    private var startResult: FlutterResult?
    private var startupTimeout: DispatchWorkItem?

    func configure(messenger: FlutterBinaryMessenger) {
        let channel = FlutterMethodChannel(name: "selfie_prompt/floating_prompt", binaryMessenger: messenger)
        self.channel = channel
        channel.setMethodCallHandler { [weak self] call, result in
            self?.handle(call, result: result)
        }
    }

    private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "start":
            guard let arguments = call.arguments as? [String: Any],
                  let text = arguments["text"] as? String,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                result(FlutterError(code: "empty_prompt", message: "请先填写提词内容", details: nil))
                return
            }
            start(text: text, arguments: arguments, result: result)
        case "update":
            if let arguments = call.arguments as? [String: Any], let controller {
                speechOffset = (arguments["offset"] as? NSNumber)?.intValue ?? 0
                speechAvailable = arguments["listening"] as? Bool ?? false
                if arguments["autoScroll"] as? Bool == false, following {
                    following = false
                    controller.invalidatePlaybackState()
                }
                applySpeechPosition()
            }
            result(nil)
        case "stop":
            if controller?.isPictureInPictureActive == true {
                controller?.stopPictureInPicture()
            } else if controller != nil {
                finish(error: FlutterError(code: "cancelled", message: "已取消悬浮提词", details: nil))
            }
            result(nil)
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private func start(text: String, arguments: [String: Any], result: @escaping FlutterResult) {
        guard controller == nil else {
            result(FlutterError(code: "pip_busy", message: "悬浮提词窗口正在切换，请稍后重试", details: nil))
            return
        }
        guard AVPictureInPictureController.isPictureInPictureSupported(),
              let window = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive })?
                .windows.first(where: { $0.isKeyWindow }) else {
            result(FlutterError(code: "pip_unsupported", message: "当前设备或系统状态无法开启画中画", details: nil))
            return
        }

        do {
            try PromptCaptureEngine.shared.prepareFloatingPromptAudio()
        } catch {
            let captureError = error as? CaptureEngineError
            result(FlutterError(code: "pip_audio", message: captureError?.message ?? error.localizedDescription, details: nil))
            return
        }

        preparePages(text: text, fontSize: (arguments["fontSize"] as? NSNumber)?.doubleValue ?? 24)
        guard !pages.isEmpty else {
            finish()
            result(FlutterError(code: "pip_layout", message: "无法排版悬浮提词", details: nil))
            return
        }

        let layer = AVSampleBufferDisplayLayer()
        layer.videoGravity = .resizeAspect
        layer.frame = CGRect(x: max(0, window.bounds.width - 36), y: window.safeAreaInsets.top + 32, width: 2, height: 2)
        var newTimebase: CMTimebase?
        guard CMTimebaseCreateWithSourceClock(
            allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &newTimebase
        ) == noErr, let newTimebase else {
            finish()
            result(FlutterError(code: "pip_timing", message: "无法准备画中画时间轴", details: nil))
            return
        }
        timebase = newTimebase
        layer.controlTimebase = newTimebase
        displayLayer = layer
        window.layer.addSublayer(layer)

        following = arguments["autoScroll"] as? Bool ?? false
        speechAvailable = arguments["listening"] as? Bool ?? false
        speechOffset = (arguments["offset"] as? NSNumber)?.intValue ?? 0
        pageIndex = page(at: speechOffset)
        guard renderPage() else {
            finish()
            result(FlutterError(code: "pip_render", message: "无法绘制悬浮提词", details: nil))
            return
        }

        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: layer, playbackDelegate: self
        )
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        self.controller = controller
        startResult = result
        let timeout = DispatchWorkItem { [weak self] in
            self?.finish(error: FlutterError(code: "pip_unavailable", message: "画中画暂时无法启动，请检查系统画中画设置后重试", details: nil))
        }
        startupTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: timeout)
        startWhenReady(controller)
    }

    private func startWhenReady(_ candidate: AVPictureInPictureController) {
        guard controller === candidate, startResult != nil else { return }
        if candidate.isPictureInPicturePossible {
            candidate.startPictureInPicture()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak candidate] in
                guard let candidate else { return }
                self?.startWhenReady(candidate)
            }
        }
    }

    private func finish(error: FlutterError? = nil) {
        startupTimeout?.cancel()
        startupTimeout = nil
        let pending = startResult
        startResult = nil
        controller?.delegate = nil
        controller = nil
        displayLayer?.removeFromSuperlayer()
        displayLayer = nil
        timebase = nil
        framesetter = nil
        pages.removeAll()
        if let pending {
            pending(error ?? FlutterError(code: "pip_closed", message: "画中画已关闭", details: nil))
        } else {
            channel?.invokeMethod("closed", arguments: nil)
        }
    }

    private func preparePages(text: String, fontSize: Double) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 8
        let attributed = NSAttributedString(string: text, attributes: [
            .font: UIFont.systemFont(ofSize: CGFloat(min(max(fontSize * 2, 32), 54)), weight: .semibold),
            .foregroundColor: UIColor.white,
            .paragraphStyle: paragraph,
        ])
        let framesetter = CTFramesetterCreateWithAttributedString(attributed as CFAttributedString)
        self.framesetter = framesetter
        let path = CGPath(rect: textBounds, transform: nil)
        var offset = 0
        while offset < attributed.length {
            let frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(offset, 0), path, nil)
            let visible = CTFrameGetVisibleStringRange(frame)
            guard visible.length > 0 else {
                pages.removeAll()
                return
            }
            pages.append(visible)
            offset = visible.location + visible.length
        }
    }

    private func page(at offset: Int) -> Int {
        pages.lastIndex(where: { $0.location <= offset }) ?? 0
    }

    private func applySpeechPosition() {
        guard following, speechAvailable else { return }
        showPage(page(at: speechOffset))
    }

    private func showPage(_ index: Int) {
        guard index != pageIndex, pages.indices.contains(index) else { return }
        let previous = pageIndex
        pageIndex = index
        if !renderPage() { pageIndex = previous }
    }

    private func renderPage() -> Bool {
        guard let displayLayer, let framesetter, let timebase, pages.indices.contains(pageIndex) else {
            return false
        }
        let width = Self.videoWidth
        let height = Self.videoHeight
        let attributes = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ] as CFDictionary
        var pixelBuffer: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attributes, &pixelBuffer) == kCVReturnSuccess,
              let pixelBuffer else { return false }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        let context = CGContext(
            data: CVPixelBufferGetBaseAddress(pixelBuffer), width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        )
        if let context {
            context.setFillColor(UIColor.black.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            context.textMatrix = .identity
            let frame = CTFramesetterCreateFrame(framesetter, pages[pageIndex], CGPath(rect: textBounds, transform: nil), nil)
            CTFrameDraw(frame, context)
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
        guard context != nil else { return false }

        // Each discrete page occupies a seek position in the system playback UI.
        let position = CMTime(seconds: Double(pageIndex + 1) * 10, preferredTimescale: 600)
        CMTimebaseSetRate(timebase, rate: 0)
        CMTimebaseSetTime(timebase, time: position)
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescriptionOut: &format
        ) == noErr, let format else { return false }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: position, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescription: format,
            sampleTiming: &timing, sampleBufferOut: &sample
        ) == noErr, let sample else { return false }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) {
            let entry = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(entry, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        displayLayer.flush()
        displayLayer.enqueue(sample)
        return true
    }
}

extension FloatingPromptController: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        guard controller === pictureInPictureController else { return }
        startupTimeout?.cancel()
        startupTimeout = nil
        startResult?(nil)
        startResult = nil
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        guard controller === pictureInPictureController else { return }
        finish(error: FlutterError(code: "pip_start_failed", message: "无法开启悬浮提词：\(error.localizedDescription)", details: nil))
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        guard controller === pictureInPictureController else { return }
        finish()
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        // The shooting route remains mounted behind the floating window.
        completionHandler(true)
    }
}

extension FloatingPromptController: AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {
        following = playing
        applySpeechPosition()
        pictureInPictureController.invalidatePlaybackState()
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: CMTime(seconds: Double(pages.count + 2) * 10, preferredTimescale: 600))
    }

    func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        !following
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    skipByInterval skipInterval: CMTime, completion completionHandler: @escaping () -> Void) {
        defer { completionHandler() }
        guard !pages.isEmpty, skipInterval.seconds.isFinite, skipInterval.seconds != 0 else { return }
        following = false
        showPage(min(max(pageIndex + (skipInterval.seconds < 0 ? -1 : 1), 0), pages.count - 1))
        pictureInPictureController.invalidatePlaybackState()
    }
}
