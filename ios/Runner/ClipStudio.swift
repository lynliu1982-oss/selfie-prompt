import SwiftUI
import AVKit
import Speech
import PhotosUI
import UniformTypeIdentifiers

@available(iOS 26.0, *)
struct MovieFile: Transferable {
    let url: URL
    static func copy(_ source: URL) throws -> MovieFile {
        let destination = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(source.pathExtension)
        try FileManager.default.copyItem(at: source, to: destination)
        return MovieFile(url: destination)
    }
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try copy($0.file) }
    }
}

enum Failure: Error { case video, speech, permission, empty, export }
@available(iOS 26.0, *)
@MainActor final class Studio: ObservableObject {
    @Published var phrases = [Phrase]()
    @Published var busy = false
    @Published var error = ""
    @Published var audioOnly = false
    let player = AVPlayer()
    @Published var openingPoster: UIImage?
    var source: URL?
    @Published var downloading = false
    var composition: AVMutableComposition?
    var captions = [Phrase]()
    var ids = [UUID]()
    @Published var position = 0.0
    @Published var active: UUID?
    @Published var playing = false
    private var observer: Any?
    init() {
        observer = player.addPeriodicTimeObserver(forInterval:CMTime(value:1,timescale:20),queue:.main) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                self.position = time.seconds.isFinite ? time.seconds : 0
                self.playing = self.player.rate != 0
                self.active = self.captions.firstIndex { self.position >= $0.start && self.position < $0.end }.map { self.ids[$0] }
            }
        }
    }
    var duration: Double { captions.last?.end ?? 0 }
    func seek(_ second: Double) {
        openingPoster = nil
        player.seek(to:CMTime(seconds:second,preferredTimescale:60000),toleranceBefore:.zero,toleranceAfter:.zero)
    }
    func toggle() {
        openingPoster = nil
        if player.rate != 0 { player.pause(); playing = false }
        else if composition != nil {
            if position >= duration - 0.05 { seek(0) }
            player.play()
        }
    }
    var speed = 1.0
    func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
    }

    func recognize(_ url: URL, language: String) async throws {
        let asset = AVURLAsset(url:url)
        let length = try await asset.load(.duration).seconds
        guard length.isFinite, length > 0, !(try await asset.loadTracks(withMediaType:.audio)).isEmpty else { throw Failure.video }
        guard SpeechTranscriber.isAvailable else { throw Failure.speech }
        guard let selected = await SpeechTranscriber.supportedLocale(
            equivalentTo: Locale(identifier: language)
        ) else { throw Failure.speech }
        let transcriber = SpeechTranscriber(locale: selected, transcriptionOptions: [],
                                           reportingOptions: [], attributeOptions: [.audioTimeRange])
        if let download = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            downloading = true
            defer { downloading = false }
            try await download.downloadAndInstall()
        }
        let temp = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        defer { try? FileManager.default.removeItem(at: temp) }
        let input: AVAudioFile
        if let direct = try? AVAudioFile(forReading:url), direct.length > 0,
           abs(Double(direct.length)/direct.processingFormat.sampleRate-length) < 0.04 {
            input = direct
        } else {
            guard let audio = AVAssetExportSession(asset:asset,presetName:AVAssetExportPresetAppleM4A) else { throw Failure.video }
            audio.outputURL = temp
            audio.outputFileType = .m4a
            await audio.export()
            guard audio.status == .completed else { throw audio.error ?? Failure.video }
            input = try AVAudioFile(forReading:temp)
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        var words = [Token]()
        try await analyzer.start(inputAudioFile: input, finishAfterFile: true)
        for try await result in transcriber.results where result.isFinal {
            let rich = result.text
            var batch = [Token]()
            var prefix = ""
            for run in rich.runs {
                let fragment = String(rich[run.range].characters)
                guard let range = run.audioTimeRange, range.isValid,
                      range.start.seconds.isFinite, range.end.seconds.isFinite,
                      range.duration.seconds > 0 else {
                    if batch.isEmpty { prefix += fragment }
                    else { batch[batch.count-1].substring += fragment }
                    continue
                }
                let begin = max(0, range.start.seconds)
                let end = min(length, range.end.seconds)
                guard begin < end else { continue }
                if let last = batch.last, begin <= last.timestamp {
                    batch[batch.count-1].substring += fragment
                    batch[batch.count-1].duration = max(last.duration,end-last.timestamp)
                } else {
                    batch.append(Token(timestamp:begin,duration:end-begin,substring:prefix+fragment))
                }
                prefix = ""
            }
            if batch.isEmpty, !words.isEmpty, !prefix.isEmpty,
               prefix.allSatisfy({ $0.isPunctuation || $0.isWhitespace }) {
                words[words.count-1].substring += prefix
                continue
            }
            if batch.isEmpty, result.range.duration.seconds > 0 {
                batch.append(Token(timestamp:max(0,result.range.start.seconds),
                                   duration:result.range.duration.seconds,substring:String(rich.characters)))
            }
            for token in batch {
                Transcript.collect(token, into:&words, length:length)
            }
        }
        withExtendedLifetime(analyzer) {}
        let rows = Transcript.rows(words, length:length, language:selected.language.languageCode?.identifier ?? "")
        guard !rows.isEmpty else { throw Failure.empty }
        audioOnly = try await asset.loadTracks(withMediaType: .video).isEmpty
        source = url
        phrases = rows
        try rebuild(play:false)
        if !audioOnly, let movie = composition {
            openingPoster = await Self.openingImage(movie, length: duration)
        }
    }

    // Use an early, better exposed still only for the idle preview.
    // The player, subtitle times and export all keep the original start.
    private static func openingImage(_ asset: AVAsset, length: Double) async -> UIImage? {
        guard length.isFinite, length > 0 else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 960)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 24)
        var best: CGImage?
        var brightest = -1.0
        for time in [0.0, 0.16, 0.38, 0.72, 1.1] where time < length {
            guard let frame = try? await generator.image(at: CMTime(seconds:time,preferredTimescale:600)),
                  let sample = CGContext(data:nil,width:32,height:32,bitsPerComponent:8,
                      bytesPerRow:32,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue)
            else { continue }
            sample.draw(frame.image,in:CGRect(x:0,y:0,width:32,height:32))
            guard let data = sample.data else { continue }
            let bytes = data.assumingMemoryBound(to:UInt8.self)
            var sum = 0
            for y in 4..<28 {
                for x in 6..<26 { sum += Int(bytes[y * 32 + x]) }
            }
            let light = Double(sum) / 480
            if best == nil || light > brightest + 10 {
                best = frame.image
                brightest = light
            }
            if brightest >= 76 { break }
        }
        return best.map { UIImage(cgImage:$0) }
    }

    func rebuild(play: Bool = true) throws {
        openingPoster = nil
        player.pause()
        player.replaceCurrentItem(with:nil)
        composition = nil
        captions = []
        ids = []
        position = 0; active = nil; playing = false
        guard let source, phrases.contains(where: { !$0.playbackRanges.isEmpty }) else { return }
        let original = AVURLAsset(url:source)
        let movie = AVMutableComposition()
        func time(_ value: Double) -> CMTime { CMTime(seconds:value,preferredTimescale:60000) }
        for row in phrases where row.keep {
            let ranges = row.playbackRanges
            guard !ranges.isEmpty else { continue }
            let at = movie.duration
            for span in ranges {
                let range = CMTimeRange(start:time(span.lowerBound),end:time(span.upperBound))
                try movie.insertTimeRange(range,of:original,at:movie.duration)
            }
            ids.append(row.id)
            captions.append(Phrase(start:at.seconds/speed,end:movie.duration.seconds/speed,text:row.visibleText))
        }
        if !audioOnly {
            guard let src = original.tracks(withMediaType: .video).first,
                  let dst = movie.tracks(withMediaType: .video).first else { throw Failure.video }
            dst.preferredTransform = src.preferredTransform
        }
        movie.scaleTimeRange(CMTimeRange(start:.zero,duration:movie.duration),toDuration:time(movie.duration.seconds/speed))
        composition = movie
        let item = AVPlayerItem(asset:movie)
        item.audioTimePitchAlgorithm = .timeDomain
        player.replaceCurrentItem(with:item)
        if play { player.play() }
    }

    func save(subtitles: Bool) async throws -> URL {
        let preset = audioOnly ? AVAssetExportPresetAppleM4A : AVAssetExportPresetHighestQuality
        guard let movie = composition,
              let writer = AVAssetExportSession(asset: movie, presetName: preset) else { throw Failure.export }
        player.pause()
        if subtitles && !audioOnly {
            let edit = AVMutableVideoComposition(propertiesOf:movie)
            let frame = CGRect(origin:.zero,size:edit.renderSize)
            let root = CALayer(), video = CALayer()
            root.frame = frame
            video.frame = frame
            root.addSublayer(video)
            for row in captions where !row.text.isEmpty {
                let label = CATextLayer()
                label.string = row.text
                label.fontSize = frame.width * 0.043
                label.alignmentMode = .center
                label.isWrapped = true
                label.foregroundColor = UIColor.white.cgColor
                label.shadowOpacity = 1
                label.shadowRadius = 3
                label.shadowOffset = CGSize(width:1,height:-1)
                label.frame = CGRect(x:frame.width*0.04,y:frame.height*0.06,width:frame.width*0.92,height:label.fontSize*3.6)
                label.opacity = 0
                let show = CABasicAnimation(keyPath:"opacity")
                show.fromValue = 1
                show.toValue = 1
                show.beginTime = AVCoreAnimationBeginTimeAtZero + row.start
                show.duration = row.end-row.start
                show.isRemovedOnCompletion = false
                label.add(show,forKey:"caption")
                root.addSublayer(label)
            }
            edit.animationTool = AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer:video,in:root)
            writer.videoComposition = edit
        }
        let url = URL.documentsDirectory.appendingPathComponent("prompt_edit_" + UUID().uuidString)
            .appendingPathExtension(audioOnly ? "m4a" : "mp4")
        writer.outputURL = url
        writer.outputFileType = audioOnly ? .m4a : .mp4
        writer.audioTimePitchAlgorithm = .timeDomain
        await writer.export()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at:url)
            throw writer.error ?? Failure.export
        }
        return url
    }
}
