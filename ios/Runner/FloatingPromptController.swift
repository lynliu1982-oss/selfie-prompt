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
    private let textBounds = CGRect(x: 26, y: 26, width: 588, height: 308)
    private var channel: FlutterMethodChannel?
    private var controller: AVPictureInPictureController?
    private var sourceView: FloatingPromptVideoView?
    private var displayLayer: AVSampleBufferDisplayLayer? { sourceView?.videoLayer }
    private var pageBuffer: CVPixelBuffer?
    private var pageFormat: CMVideoFormatDescription?
    private var frameTimer: Timer?
    private var didRequestStart = false
    private var timebase: CMTimebase?
    private var framesetter: CTFramesetter?
    private var pages: [CFRange] = []
    private var pageIndex = 0
    private var playing = false
    private var speechFollowEnabled = false
    private var nextTimedPageAt: TimeInterval?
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
            if let arguments = call.arguments as? [String: Any] {
                let previousOffset = speechOffset
                speechOffset = (arguments["offset"] as? NSNumber)?.intValue ?? 0
                speechAvailable = arguments["listening"] as? Bool ?? false
                speechFollowEnabled = arguments["autoScroll"] as? Bool ?? false
                if speechOffset != previousOffset, UIApplication.shared.applicationState != .background {
                    applySpeechPosition()
                }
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

        let previewSize = CGSize(width: 176, height: 99)
        let sourceView = FloatingPromptVideoView(frame: CGRect(
            x: max(16, window.bounds.width - previewSize.width - 72),
            y: window.safeAreaInsets.top + 12,
            width: previewSize.width,
            height: previewSize.height
        ))
        sourceView.autoresizingMask = [.flexibleLeftMargin, .flexibleBottomMargin]
        sourceView.isUserInteractionEnabled = false
        sourceView.accessibilityElementsHidden = true
        let layer = sourceView.videoLayer
        layer.videoGravity = .resizeAspect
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
        self.sourceView = sourceView
        window.addSubview(sourceView)

        playing = true
        speechFollowEnabled = arguments["autoScroll"] as? Bool ?? false
        nextTimedPageAt = nil
        speechAvailable = arguments["listening"] as? Bool ?? false
        speechOffset = (arguments["offset"] as? NSNumber)?.intValue ?? 0
        pageIndex = page(at: speechOffset)
        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: layer, playbackDelegate: self
        )
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.requiresLinearPlayback = false
        self.controller = controller
        startResult = result
        guard renderPage() else {
            finish(error: FlutterError(code: "pip_render", message: "无法绘制悬浮提词", details: nil))
            return
        }

        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.advancePlayback()
        }
        frameTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        let timeout = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let layerState = self.displayLayer?.status.rawValue ?? -1
            let audioCategory = AVAudioSession.sharedInstance().category.rawValue
            NSLog("[FloatingPrompt] startup timeout layer=%ld requested=%d audio=%@",
                  layerState, self.didRequestStart ? 1 : 0, audioCategory)
            let message = self.didRequestStart
                ? "iOS 没有打开悬浮窗，请关闭其他画中画窗口后重试"
                : "iOS 暂未接受提词画面，请返回拍摄页重试悬浮"
            self.finish(error: FlutterError(code: "pip_start_timeout", message: message, details: nil))
        }
        startupTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: timeout)
    }

    private func advancePlayback() {
        guard let controller else { return }
        enqueueFrame()
        if controller.isPictureInPictureActive {
            advanceTimedPageIfNeeded(controller)
        }
        guard startResult != nil, !didRequestStart, controller.isPictureInPicturePossible else { return }
        didRequestStart = true
        controller.startPictureInPicture()
    }

    private func finish(error: FlutterError? = nil) {
        startupTimeout?.cancel()
        startupTimeout = nil
        let pending = startResult
        startResult = nil
        controller?.delegate = nil
        controller = nil
        frameTimer?.invalidate()
        frameTimer = nil
        nextTimedPageAt = nil
        didRequestStart = false
        sourceView?.removeFromSuperview()
        sourceView = nil
        pageBuffer = nil
        pageFormat = nil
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
        paragraph.lineSpacing = 5
        let attributed = NSAttributedString(string: text, attributes: [
            .font: UIFont.systemFont(ofSize: CGFloat(min(max(fontSize * 4, 80), 112)), weight: .semibold),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
            .paragraphStyle: paragraph,
        ])
        let framesetter = CTFramesetterCreateWithAttributedString(attributed as CFAttributedString)
        self.framesetter = framesetter
        let path = CGPath(rect: textBounds, transform: nil)
        let plainText = text as NSString
        var offset = 0
        while offset < attributed.length {
            let frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(offset, 0), path, nil)
            let visible = CTFrameGetVisibleStringRange(frame)
            let end = visible.location + visible.length
            guard visible.location >= 0, visible.length > 0, end > offset, end <= attributed.length else {
                pages.removeAll()
                return
            }
            let pageText = plainText.substring(with: NSRange(location: visible.location, length: visible.length))
            if !pageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                pages.append(visible)
            }
            offset = end
        }
    }

    private func page(at offset: Int) -> Int {
        pages.lastIndex(where: { $0.location <= offset }) ?? 0
    }

    private func applySpeechPosition() {
        guard playing, speechFollowEnabled else { return }
        showPage(page(at: speechOffset))
    }

    private func advanceTimedPageIfNeeded(_ controller: AVPictureInPictureController) {
        let useSpeech = speechFollowEnabled && speechAvailable && UIApplication.shared.applicationState != .background
        guard playing, !useSpeech, pages.indices.contains(pageIndex) else {
            nextTimedPageAt = nil
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        let delay = min(max(Double(pages[pageIndex].length) / 7, 6), 15)
        guard let nextTimedPageAt else {
            self.nextTimedPageAt = now + delay
            return
        }
        guard now >= nextTimedPageAt else { return }

        self.nextTimedPageAt = nil
        if pageIndex + 1 < pages.count {
            showPage(pageIndex + 1)
        } else {
            playing = false
            controller.invalidatePlaybackState()
        }
    }

    private func showPage(_ index: Int) {
        guard index != pageIndex, pages.indices.contains(index) else { return }
        let previous = pageIndex
        pageIndex = index
        if renderPage() {
            nextTimedPageAt = nil
        } else {
            pageIndex = previous
        }
    }

    private func renderPage() -> Bool {
        guard let framesetter, let timebase, pages.indices.contains(pageIndex) else {
            return false
        }
        let width = Self.videoWidth
        let height = Self.videoHeight
        // The Picture in Picture video renderer can run outside the app process.
        let attributes: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]
        var pixelBuffer: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &pixelBuffer) == kCVReturnSuccess,
              let pixelBuffer else { return false }
        guard drawPage(pages[pageIndex], framesetter: framesetter, into: pixelBuffer) else {
            NSLog("[FloatingPrompt] page render produced no visible glyphs")
            return false
        }

        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescriptionOut: &format
        ) == noErr, let format else { return false }
        pageBuffer = pixelBuffer
        pageFormat = format
        movePlaybackToPage(timebase)
        enqueueFrame()
        return true
    }

    private func drawPage(_ page: CFRange, framesetter: CTFramesetter, into pixelBuffer: CVPixelBuffer) -> Bool {
        guard CVPixelBufferLockBaseAddress(pixelBuffer, []) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        let width = Self.videoWidth
        let height = Self.videoHeight
        let stride = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard let bytes = CVPixelBufferGetBaseAddress(pixelBuffer),
              let context = CGContext(
                data: bytes, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: stride,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
              ) else { return false }

        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.textMatrix = .identity
        let frame = CTFramesetterCreateFrame(framesetter, page, CGPath(rect: textBounds, transform: nil), nil)
        CTFrameDraw(frame, context)
        context.flush()

        // Verify the rendered pixels once per page, before queuing its video frames.
        let pixels = bytes.assumingMemoryBound(to: UInt8.self)
        for row in 0..<height {
            for column in 0..<width {
                let index = row * stride + column * 4
                if pixels[index] > 40 || pixels[index + 1] > 40 || pixels[index + 2] > 40 {
                    return true
                }
            }
        }
        return false
    }

    private var pageTime: Double { Double(pageIndex + 1) * 60 }

    private func movePlaybackToPage(_ timebase: CMTimebase) {
        CMTimebaseSetTime(timebase, time: CMTime(seconds: pageTime, preferredTimescale: 600))
        CMTimebaseSetRate(timebase, rate: 1)
    }

    private func enqueueFrame() {
        guard let displayLayer, let timebase, let pageBuffer, let pageFormat else { return }
        if #available(iOS 17.0, *) {
            let renderer = displayLayer.sampleBufferRenderer
            if renderer.status == .failed { renderer.flush() }
            guard renderer.isReadyForMoreMediaData else { return }
        } else {
            if displayLayer.status == .failed { displayLayer.flush() }
            guard displayLayer.isReadyForMoreMediaData else { return }
        }
        // Keep a still page playing without automatically advancing it.
        if CMTimebaseGetTime(timebase).seconds >= pageTime + 45 {
            movePlaybackToPage(timebase)
        }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 10),
            presentationTimeStamp: CMTimebaseGetTime(timebase),
            decodeTimeStamp: .invalid
        )
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pageBuffer, formatDescription: pageFormat,
            sampleTiming: &timing, sampleBufferOut: &sample
        ) == noErr, let sample else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) {
            let entry = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(entry, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        if #available(iOS 17.0, *) {
            displayLayer.sampleBufferRenderer.enqueue(sample)
        } else {
            displayLayer.enqueue(sample)
        }
    }
}

private final class FloatingPromptVideoView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }

    var videoLayer: AVSampleBufferDisplayLayer {
        layer as! AVSampleBufferDisplayLayer
    }
}

extension FloatingPromptController: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        guard controller === pictureInPictureController else { return }
        startupTimeout?.cancel()
        startupTimeout = nil
        startResult?(nil)
        startResult = nil
        pictureInPictureController.invalidatePlaybackState()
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
        self.playing = playing
        nextTimedPageAt = nil
        pictureInPictureController.invalidatePlaybackState()
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: CMTime(seconds: Double(pages.count + 2) * 60, preferredTimescale: 600))
    }

    func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        startResult == nil && !playing
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    skipByInterval skipInterval: CMTime, completion completionHandler: @escaping () -> Void) {
        defer { completionHandler() }
        guard !pages.isEmpty, skipInterval.seconds.isFinite, skipInterval.seconds != 0 else { return }
        playing = false
        nextTimedPageAt = nil
        showPage(min(max(pageIndex + (skipInterval.seconds < 0 ? -1 : 1), 0), pages.count - 1))
        pictureInPictureController.invalidatePlaybackState()
    }
}
