import AVFoundation
import AudioToolbox
import Foundation
import Speech
import UIKit

/// 文件喂入自测（不碰麦克风、不需要用户点击）：
/// 1) AVSpeechSynthesizer 现场合成中文语音，写 Documents/selftest.caf；
/// 2) 用 SFSpeechURLRecognitionRequest 识别该文件（端侧 only），验证识别器本身能不能出字。
/// 结果全程写入 Documents/selftest.log；跑完不启动任何常规识别。
final class SelftestRunner: NSObject {
    static let shared = SelftestRunner()

    private let utteranceText = "大家好，这是在测试语音识别，请把这句话显示出来"
    private let queue = DispatchQueue(label: "selftest.runner", qos: .userInitiated)

    private var logURL: URL?
    private var cafURL: URL?
    private var startAt: Date?
    private var immediateFlag = false

    // URL 识别计数与结果
    private var urlRequestCreated = false
    private var partialCount = 0
    private var partialTexts: [String] = []
    private var finalText = ""
    private var errorDomain = ""
    private var errorCode = 0
    private var errorDesc = ""
    private var voiceMissing = false
    private var synthesizedBuffers = 0
    private var finished = false
    private var cafDone = false

    private var overlayLabel: UILabel?

    // MARK: - 入口

    /// - parameter immediate: 传 true 表示由 `--selftest` 启动参数立即触发；否则延迟 3 秒自动开始。
    func start(immediate: Bool, overlayIn window: UIWindow?) {
        immediateFlag = immediate
        preparePaths()
        attachOverlay(window: window)
        let delay = immediate ? 0.0 : 3.0
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.runAll()
        }
    }

    private func preparePaths() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        logURL = docs.appendingPathComponent("selftest.log")
        cafURL = docs.appendingPathComponent("selftest.caf")
        appendLine("selftest_start immediate=\(immediateFlag)")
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
        appendLine("=== URL 文件识别自测 ===")

        let auth = SFSpeechRecognizer.authorizationStatus()
        appendLine("auth_status_raw=\(auth.rawValue)")
        guard auth == .authorized else {
            finish(outcome: false, reason: "语音识别权限未授权 status=\(auth.rawValue)")
            return
        }

        synthesizeToCaf { [weak self] cafURL in
            guard let self = self else { return }
            guard let cafURL = cafURL else {
                self.finish(outcome: false, reason: "合成音频写文件失败（voice_missing 或无 PCM）")
                return
            }
            self.runURLRecognition(url: cafURL)
        }
    }

    // MARK: - 合成写 caf

    private func pickChineseVoice() -> AVSpeechSynthesisVoice? {
        let zh = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("zh-CN") }
        return zh.first(where: { $0.name.contains("Tingting") }) ?? zh.first
    }

    private func synthesizeToCaf(done: @escaping (URL?) -> Void) {
        guard let cafURL = cafURL else {
            done(nil)
            return
        }

        let utterance = AVSpeechUtterance(string: utteranceText)
        let voice = pickChineseVoice()
        if let voice = voice {
            utterance.voice = voice
            appendLine("voice=\(voice.name) language=\(voice.language)")
        } else {
            voiceMissing = true
            appendLine("voice_missing: 取不到 zh-CN 声音，合成可能不可用")
        }
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate

        let synthesizer = AVSpeechSynthesizer()
        var buffers: [AVAudioPCMBuffer] = []

        synthesizer.write(utterance) { [weak self] buffer in
            guard let self = self else { return }
            guard let pcm = buffer as? AVAudioPCMBuffer else {
                // buffer 为 nil：合成结束，落盘后回调。
                self.writeCaf(url: cafURL, buffers: buffers, done: done)
                return
            }
            self.synthesizedBuffers += 1
            buffers.append(pcm)
        }

        // write 无独立完成回调：兜底 6 秒后按已收集 buffer 落盘。
        queue.asyncAfter(deadline: .now() + 6.0) { [weak self] in
            guard let self = self, !self.finished else { return }
            self.writeCaf(url: cafURL, buffers: buffers, done: done)
        }
    }

    private func writeCaf(url: URL, buffers: [AVAudioPCMBuffer], done: @escaping (URL?) -> Void) {
        guard !finished, !cafDone else { return }
        cafDone = true
        guard let first = buffers.first else {
            appendLine("caf_write: 无合成 PCM 帧，buffers=0")
            done(nil)
            return
        }
        do {
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVNumberOfChannelsKey: first.format.channelCount,
                AVSampleRateKey: first.format.sampleRate,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ]
            let file = try AVAudioFile(forWriting: url, settings: settings)
            for buffer in buffers {
                try file.write(from: buffer)
            }
            appendLine("caf_written buffers=\(buffers.count) sampleRate=\(first.format.sampleRate) channels=\(first.format.channelCount) path=\(url.path)")
            done(url)
        } catch {
            appendLine("caf_write_error domain=\((error as NSError).domain) code=\((error as NSError).code) desc=\(error.localizedDescription)")
            done(nil)
        }
    }

    // MARK: - URL 识别

    private func runURLRecognition(url: URL) {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")),
              recognizer.isAvailable else {
            finish(outcome: false, reason: "识别器不可用 locale=zh-CN")
            return
        }
        guard recognizer.supportsOnDeviceRecognition else {
            finish(outcome: false, reason: "该语种不支持端侧听写")
            return
        }

        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        urlRequestCreated = true
        appendLine("url_request_created=true url=\(url.lastPathComponent)")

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

        // 兜底 15 秒未出 final 就收尾（串行队列无 RunLoop，用 asyncAfter 兜底）。
        queue.asyncAfter(deadline: .now() + 15.0) { [weak self] in
            guard let self = self, !self.finished else { return }
            self.appendLine("watchdog_timeout partial=\(self.partialCount)")
            task.cancel()
            self.finishIfNeeded()
        }
    }

    // MARK: - 收尾

    private func finishIfNeeded() {
        guard !finished else { return }

        let elapsed = startAt.map { Date().timeIntervalSince($0) } ?? 0
        appendLine("elapsed=\(String(format: "%.2f", elapsed))s partial=\(partialCount) final=\(finalText)")

        let hasText = !finalText.isEmpty && (finalText.contains("测试") || finalText.contains("识别") || finalText.contains("显示"))
        let reason: String
        let outcome: Bool
        if urlRequestCreated == false {
            outcome = false
            reason = "URL 请求创建失败"
        } else if voiceMissing {
            outcome = false
            reason = "zh-CN 声音缺失"
        } else if !errorDesc.isEmpty {
            outcome = false
            reason = "识别错误 \(errorDomain)/\(errorCode): \(errorDesc)"
        } else if hasText {
            outcome = true
            reason = "识别到文本"
        } else {
            outcome = false
            reason = "无 final 文本（partial=\(partialCount)）"
        }
        finish(outcome: outcome, reason: reason)
    }

    private func finish(outcome: Bool, reason: String) {
        guard !finished else { return }
        finished = true
        let verdict = outcome ? "出字" : "不出字"
        appendLine("URL 识别：\(verdict)（\(reason)）")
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
