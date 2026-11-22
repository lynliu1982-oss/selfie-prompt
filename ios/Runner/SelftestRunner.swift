import AVFoundation
import AudioToolbox
import Foundation
import Speech
import UIKit

/// 文件喂入自测（不碰麦克风、不需要用户点击）：
/// A 测主路径：从 App 已录的最新 prompt_capture_*.mp4 抽音频轨，转 16k/单声道/Float32 喂端侧识别器，
/// 用真人真实音频验证识别器本身能不能出字。
/// TTS 合成路径保留为备用，默认不跑；跑完不启动任何常规识别。
final class SelftestRunner: NSObject {
    static let shared = SelftestRunner()

    /// TTS 备用开关：默认关闭，主路径用 mp4 音轨；留作设备无录像时排查备用。
    private let fallbackToTTS = false
    private let utteranceText = "大家好，这是在测试语音识别，请把这句话显示出来"

    private let queue = DispatchQueue(label: "selftest.runner", qos: .userInitiated)

    private var logURL: URL?
    private var startAt: Date?
    private var immediateFlag = false

    // 识别计数与结果
    private var requestCreated = false
    private var partialCount = 0
    private var partialTexts: [String] = []
    private var finalText = ""
    private var errorDomain = ""
    private var errorCode = 0
    private var errorDesc = ""
    private var finished = false

    // mp4 音轨抽帧统计
    private var usedFile = ""
    private var videoDuration: Double = 0
    private var readFrames = 0
    private var appendedFrames = 0

    private var overlayLabel: UILabel?

    // MARK: - 入口

    /// - parameter immediate: 传 true 表示由 `--selftest` 启动参数立即触发；否则延迟 3 秒自动开始。
    func start(immediate: Bool, overlayIn window: UIWindow?) {
        immediateFlag = immediate
        prepareLog()
        attachOverlay(window: window)
        let delay = immediate ? 0.0 : 3.0
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.runAll()
        }
    }

    private func prepareLog() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        logURL = docs.appendingPathComponent("selftest.log")
        appendLine("selftest_start immediate=\(immediateFlag) source=mp4_audio")
    }

    private func attachOverlay(window: UIWindow?) {
        guard let window = window else { return }
        DispatchQueue.main.async {
            let label = UILabel()
            label.text = "自测中…"
            label.textColor = .white
            label.backgroundColor = UIColor.black.withAlphaComponent(0.6)
            label.textAlignment = .center
            label.layer.cornerRadius = 10
            label.layer.masksToBounds = true
            label.frame = CGRect(x: 20, y: 120, width: window.bounds.width - 40, height: 44)
            window.addSubview(label)
            self.overlayLabel = label
        }
    }

    private func setOverlay(_ text: String) {
        DispatchQueue.main.async {
            self.overlayLabel?.text = text
        }
    }

    // MARK: - 主流程

    private func runAll() {
        startAt = Date()
        appendLine("=== 文件音轨识别自测 ===")

        let auth = SFSpeechRecognizer.authorizationStatus()
        appendLine("auth_status_raw=\(auth.rawValue)")
        guard auth == .authorized else {
            finish(outcome: false, reason: "语音识别权限未授权 status=\(auth.rawValue)")
            return
        }

        guard let videoURL = latestRecordedVideo() else {
            appendLine("no_audio_source: Documents 下未找到 prompt_capture_*.mp4")
            if fallbackToTTS {
                appendLine("fallback: 启用 TTS 备用路径")
                runTTSFallback()
            } else {
                finish(outcome: false, reason: "no_audio_source 未找到已录 mp4，未退回 TTS")
            }
            return
        }

        usedFile = videoURL.lastPathComponent
        appendLine("source_file=\(usedFile)")
        recognizeVideoAudio(url: videoURL)
    }

    /// 取 Documents 下文件名最新的一段 prompt_capture_*.mp4。
    private func latestRecordedVideo() -> URL? {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        guard let entries = try? FileManager.default.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil) else {
            return nil
        }
        let videos = entries
            .filter { $0.pathExtension == "mp4" && $0.lastPathComponent.hasPrefix("prompt_capture_") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        return videos.first
    }

    // MARK: - mp4 抽音轨喂识别

    private func recognizeVideoAudio(url: URL) {
        let asset = AVAsset(url: url)
        videoDuration = CMTimeGetSeconds(asset.duration)
        appendLine("video_duration=\(String(format: "%.2f", videoDuration))s")

        guard let audioTrack = asset.tracks(withMediaType: .audio).first else {
            finish(outcome: false, reason: "mp4 无音频轨 file=\(usedFile)")
            return
        }

        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")),
              recognizer.isAvailable else {
            finish(outcome: false, reason: "识别器不可用 locale=zh-CN")
            return
        }
        guard recognizer.supportsOnDeviceRecognition else {
            finish(outcome: false, reason: "该语种不支持端侧听写")
            return
        }

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            let nserr = error as NSError
            finish(outcome: false, reason: "asset_reader_init_failed \(nserr.domain)/\(nserr.code): \(nserr.localizedDescription)")
            return
        }

        // 输出设置：LPCM / 16000 / 单声道 / Float32 / 非交错，即 SFSpeech 需要的格式。
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: true,
        ]
        let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: outputSettings)
        reader.add(output)
        guard reader.startReading() else {
            let nserr = reader.error as NSError?
            finish(outcome: false, reason: "asset_reader_start_failed \(nserr?.domain ?? "")/\(nserr?.code ?? -1): \(nserr?.localizedDescription ?? "未知错误")")
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        requestCreated = true

        let task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self = self else { return }
            if let result = result {
                let text = result.bestTranscription.formattedString
                if result.isFinal {
                    self.finalText = text
                    self.appendLine("final_text=\(text)")
                } else if !text.isEmpty {
                    self.partialCount += 1
                    self.partialTexts.append(text)
                    self.appendLine("partial#\(self.partialCount)=\(text)")
                }
            }
            if let error = error as NSError? {
                self.errorDomain = error.domain
                self.errorCode = error.code
                self.errorDesc = error.localizedDescription
                self.appendLine("error domain=\(error.domain) code=\(error.code) desc=\(error.localizedDescription)")
            }
            if result?.isFinal == true || error != nil {
                self.finishIfNeeded()
            }
        }

        // 顺序读音轨帧，转 PCM 后逐条 append；读完 endAudio 等 final。
        while let sampleBuffer = output.copyNextSampleBuffer() {
            guard let pcm = Self.makePCMBuffer(from: sampleBuffer) else { continue }
            readFrames += Int(pcm.frameLength)
            request.append(pcm)
            appendedFrames += Int(pcm.frameLength)
        }
        appendLine("audio_read read_frames=\(readFrames) appended_frames=\(appendedFrames) reader_status=\(reader.status.rawValue)")
        if reader.status == .failed {
            let nserr = reader.error as NSError?
            appendLine("reader_failed domain=\(nserr?.domain ?? "") code=\(nserr?.code ?? -1) desc=\(nserr?.localizedDescription ?? "")")
        }

        request.endAudio()

        // 读完素材后等 final，3 秒兜底。
        queue.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            guard let self = self, !self.finished else { return }
            self.appendLine("watchdog_timeout partial=\(self.partialCount)")
            task.cancel()
            self.finishIfNeeded()
        }
    }

    /// CMSampleBuffer → AVAudioPCMBuffer（输出已是 Float32/16k/单声道，按 ASBD 手动拷贝）。
    private static func makePCMBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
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

    // MARK: - TTS 备用路径（默认不跑）

    private func runTTSFallback() {
        appendLine("tts_fallback: 备用合成路径，默认关闭")
        finish(outcome: false, reason: "TTS 备用路径未启用，主路径无音频源")
    }

    // MARK: - 收尾

    private func finishIfNeeded() {
        guard !finished else { return }

        let elapsed = startAt.map { Date().timeIntervalSince($0) } ?? 0
        appendLine("elapsed=\(String(format: "%.2f", elapsed))s partial=\(partialCount) final=\(finalText)")

        let hasText = !finalText.isEmpty &&
            (finalText.contains("测试") || finalText.contains("识别") || finalText.contains("显示") || finalText.contains("你好"))
        let outcome: Bool
        let reason: String
        if requestCreated == false {
            outcome = false
            reason = "识别请求创建失败"
        } else if !errorDesc.isEmpty {
            outcome = false
            reason = "识别错误 \(errorDomain)/\(errorCode): \(errorDesc)"
        } else if readFrames == 0 {
            outcome = false
            reason = "未读出任何音频帧 file=\(usedFile)"
        } else if hasText {
            outcome = true
            reason = "识别到文本"
        } else {
            outcome = false
            reason = "无 final 文本（partial=\(partialCount)，read_frames=\(readFrames)）"
        }
        finish(outcome: outcome, reason: reason)
    }

    private func finish(outcome: Bool, reason: String) {
        guard !finished else { return }
        finished = true
        let verdict = outcome ? "出字" : "不出字"
        let payload = outcome ? "文本=\(finalText)" : "原因=\(reason)"
        appendLine("URL/文件识别：\(verdict)（\(payload)）")
        setOverlay("自测完成：\(verdict)")
    }

    private func appendLine(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "\(stamp) \(message)\n"
        NSLog("[selftest] %@", message)
        guard let url = logURL else { return }
        queue.async {
            do {
                if !FileManager.default.fileExists(atPath: url.path) {
                    FileManager.default.createFile(atPath: url.path, contents: nil)
                }
                let handle = try FileHandle(forWritingTo: url)
                handle.seekToEndOfFile()
                handle.write(line.data(using: .utf8)!)
                handle.closeFile()
            } catch {
                NSLog("[selftest] log_write_failed %@", error.localizedDescription)
            }
        }
    }
}
