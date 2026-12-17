import Foundation
import NaturalLanguage

struct CaptionWord: Identifiable {
    let range: Range<Int>
    let text: String
    var id: Int { range.lowerBound }

    static func choices(in text: String) -> [CaptionWord] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        let chars = Array(text)
        var spans = [Range<Int>]()
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { token, _ in
            let start = text.distance(from:text.startIndex,to:token.lowerBound)
            let end = text.distance(from:text.startIndex,to:token.upperBound)
            guard start < end, chars[start..<end].contains(where: { $0.isLetter || $0.isNumber }) else { return true }
            if let last = spans.last {
                let gap = String(chars[last.upperBound..<start])
                let joined = ["'", "’", "-", "‑"].contains(gap)
                let latin = gap.isEmpty && chars[last.upperBound-1].isASCII && chars[start].isASCII
                if joined || latin {
                    spans[spans.count-1] = last.lowerBound..<end
                    return true
                }
            }
            spans.append(start..<end)
            return true
        }
        return spans.map { CaptionWord(range:$0,text:String(chars[$0])) }
    }
}


struct Word { let start: Double; let text: String; var speechEnd: Double? = nil }
struct Phrase: Identifiable {
    let id = UUID()
    var start, end: Double
    var text: String
    var keep = true
    var pause = false
    var words: [Word] = []
    var original: String? = nil

    var marked = Set<Int>()
    var selectionSymbol: String {
        if !keep { return "xmark.circle.fill" }
        return marked.isEmpty ? "circle" : "xmark.circle"
    }
    var retained: [Range<Double>]?
    var savedTiming: [[Range<Double>]]?
    var protectsWordEdges = false
    private var hasSpeechTiming: Bool { protectsWordEdges || words.contains { $0.speechEnd != nil } }

    var markedWordCount: Int {
        guard !marked.isEmpty else { return 0 }
        return max(1,CaptionWord.choices(in:text).filter { !marked.isDisjoint(with:$0.range) }.count)
    }

    private var keptIndices: [Int] {
        let chars = Array(text)
        var output = [Int]()
        var space: Int?
        for (i,c) in chars.enumerated() where !marked.contains(i) {
            if c.isWhitespace { space = i; continue }
            let closing = ".,!?;:，。！？；：、…".contains(c)
            if closing && output.isEmpty { space = nil; continue }
            if let s = space, !output.isEmpty && !closing { output.append(s) }
            space = nil
            output.append(i)
        }
        return output
    }

    var visibleText: String {
        guard !marked.isEmpty else { return text }
        let chars = Array(text)
        return String(keptIndices.map { chars[$0] })
    }

    private var glyphTiming: [[Range<Double>]] {
        if let savedTiming { return savedTiming }
        let chars = Array(text)
        var result = Array(repeating:[Range<Double>](),count:chars.count)
        func voiced(_ c:Character) -> Bool { !c.isWhitespace && !c.isPunctuation }
        if retained == nil && original == nil && !words.isEmpty {
            var offset = 0
            for (i,word) in words.enumerated() {
                while offset < chars.count && chars[offset].isWhitespace { offset += 1 }
                let limit = min(chars.count,offset+word.text.count)
                let indices = (offset..<limit).filter { voiced(chars[$0]) }
                let a = max(start,word.start)
                let limitTime = i+1 < words.count ? min(end,words[i+1].start) : end
                let b = min(limitTime, word.speechEnd ?? limitTime)
                if b > a {
                    for (j,k) in indices.enumerated() {
                        let step = (b-a)/Double(indices.count)
                        result[k] = [(a+Double(j)*step)..<(j+1 == indices.count ? b : a+Double(j+1)*step)]
                    }
                }
                offset = limit
            }
            if offset == chars.count { return result }
        }
        // Edited text has no word alignment. Map onto the retained audio only.
        let source = retained ?? [start..<end]
        let indices = chars.indices.filter { voiced(chars[$0]) }
        guard !indices.isEmpty else { return result }
        let unit = source.reduce(0.0) { $0 + ($1.upperBound-$1.lowerBound) } / Double(indices.count)
        var elapsed = 0.0
        for span in source {
            for (i,k) in indices.enumerated() {
                let lower = max(span.lowerBound,span.lowerBound + Double(i)*unit - elapsed)
                let upper = min(span.upperBound,span.lowerBound + Double(i+1)*unit - elapsed)
                if lower < upper { result[k].append(lower..<upper) }
            }
            elapsed += span.upperBound-span.lowerBound
        }
        return result
    }

    var playbackRanges: [Range<Double>] {
        guard keep else { return [] }
        let source = retained ?? [start..<end]
        guard !marked.isEmpty else { return source }
        guard visibleText.contains(where:{ !$0.isWhitespace && !$0.isPunctuation }) else { return [] }
        let timing = glyphTiming
        var excluded = [Range<Double>]()
        for cut in marked.sorted().filter({ timing.indices.contains($0) }).flatMap({ timing[$0] }).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = excluded.last, cut.lowerBound <= last.upperBound + 0.00002 {
                excluded[excluded.count-1] = last.lowerBound..<max(last.upperBound, cut.upperBound)
            } else { excluded.append(cut) }
        }
        if hasSpeechTiming {
            // ASR boundaries are approximate. Keep a small edge of uncertain speech
            // where a cut abuts a retained word, rather than clipping its sound.
            let neighbors = timing.indices.filter { !marked.contains($0) }.flatMap { timing[$0] }
            excluded = excluded.compactMap { cut in
                let guardTime = min(0.06, (cut.upperBound-cut.lowerBound)*0.18)
                let left = neighbors.filter { $0.lowerBound < cut.lowerBound && $0.upperBound >= cut.lowerBound-0.06 }.map(\.upperBound).max()
                let right = neighbors.filter { $0.upperBound > cut.upperBound && $0.lowerBound <= cut.upperBound+0.06 }.map(\.lowerBound).min()
                let a = left.map { max(cut.lowerBound, $0 + guardTime) } ?? cut.lowerBound
                let b = right.map { min(cut.upperBound, $0 - guardTime) } ?? cut.upperBound
                return a < b ? a..<b : nil
            }
        }
        var output = [Range<Double>]()
        for span in source {
            var cursor = span.lowerBound
            for cut in excluded where cut.upperBound > cursor && cut.lowerBound < span.upperBound {
                if cut.lowerBound - cursor > 0.00002 { output.append(cursor..<cut.lowerBound) }
                cursor = max(cursor,cut.upperBound)
            }
            if span.upperBound - cursor > 0.00002 { output.append(cursor..<span.upperBound) }
        }
        return output
    }

    func confirmed() -> Phrase? {
        guard keep else { return nil }
        guard !marked.isEmpty else { return self }
        let clips = playbackRanges
        guard !clips.isEmpty else { return nil }
        var copy = self
        copy.retained = clips
        copy.protectsWordEdges = hasSpeechTiming
        let timing = glyphTiming
        copy.savedTiming = keptIndices.map { timing[$0] }
        copy.text = visibleText
        copy.original = nil
        copy.words = []
        copy.marked = []
        return copy
    }

    mutating func correct(_ value: String) {
        let clean = value.split(whereSeparator: { $0.isNewline }).joined(separator:" ")
            .trimmingCharacters(in:.whitespacesAndNewlines)
        guard !pause, !clean.isEmpty, clean != text else { return }
        let source = original ?? text
        // Retain existing audio alignment for unchanged text. Only the corrected
        // span needs a new mapping; do not stretch timing across the whole sentence.
        let old = Array(text), next = Array(clean), oldTiming = glyphTiming
        var prefix = 0, suffix = 0
        while prefix < min(old.count,next.count) && old[prefix] == next[prefix] { prefix += 1 }
        while suffix < min(old.count,next.count)-prefix && old[old.count-1-suffix] == next[next.count-1-suffix] { suffix += 1 }
        var aligned = Array(repeating:[Range<Double>](),count:next.count)
        for i in 0..<prefix { aligned[i] = oldTiming[i] }
        for i in 0..<suffix { aligned[next.count-1-i] = oldTiming[old.count-1-i] }
        let spans = oldTiming[prefix..<(old.count-suffix)].flatMap { $0 }
        let voiced = (prefix..<(next.count-suffix)).filter { !next[$0].isWhitespace && !next[$0].isPunctuation }
        if !voiced.isEmpty {
            let unit = spans.reduce(0.0) { $0 + $1.upperBound-$1.lowerBound } / Double(voiced.count)
            var elapsed = 0.0
            for span in spans {
                for (j,i) in voiced.enumerated() {
                    let a = max(span.lowerBound,span.lowerBound+Double(j)*unit-elapsed)
                    let b = min(span.upperBound,span.lowerBound+Double(j+1)*unit-elapsed)
                    if a < b { aligned[i].append(a..<b) }
                }
                elapsed += span.upperBound-span.lowerBound
            }
        }
        protectsWordEdges = hasSpeechTiming
        savedTiming = aligned
        marked = []
        text = clean
        original = clean == source ? nil : source
    }
}

struct Token {
        let timestamp: Double
        var duration: Double
        var substring: String
        var endsClause = false
    }

enum Transcript {
    static func collect(_ token: Token, into words: inout [Token], length: Double) {
        var item = token
        item.substring = token.substring.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !item.substring.isEmpty, item.timestamp.isFinite, item.timestamp < length else { return }
        item.duration = min(item.duration,length-item.timestamp)
        if let last = words.last, item.timestamp <= last.timestamp {
            guard !last.substring.hasSuffix(item.substring) else { return }
            let i = words.count-1
            words[i].substring += item.substring
            words[i].duration = max(last.duration,item.timestamp + item.duration - last.timestamp)
        } else {
            words.append(item)
        }
    }

    private static let punctuation = Set("，,。.!！?？；;…｡．、")
    private static let closing = Set("”’」』】》）)]〉»\"'")

    // Only interpolate where Speech supplies a single range for multiple clauses.
    static func rows(_ input: [Token], length: Double, language: String) -> [Phrase] {
        let compact = ["zh","yue","cmn","ja","th","lo","km","my"].contains(language)
        let marks = punctuation.union(compact ? Set<Character>() : Set(":؛،؟।॥"))
        let links: Set<String>
        let weakWords: Set<String>
        switch language {
        case "en":
            links = ["and","but","or","because","when","while","so"]
            weakWords = ["i","we","you","they","he","she","the","a","an","to","of","and","in","on","my","along"]
        case "de":
            links = ["und","aber","oder","weil","wenn","dass"]
            weakWords = ["der","die","das","ein","eine","ich","zu","mit","in","und"]
        case "fr":
            links = ["et","mais","ou","car","quand","donc"]
            weakWords = ["le","la","les","un","une","des","de","du","à","je","et"]
        case "es":
            links = ["y","pero","o","porque","cuando","aunque"]
            weakWords = ["el","la","los","las","un","una","de","a","en","y"]
        case "pt":
            links = ["e","mas","ou","porque","quando","então"]
            weakWords = ["o","a","os","as","um","uma","de","do","da","em","e"]
        case "ko":
            links = ["그리고","하지만","그래서","또는","그런데"]
            weakWords = ["이","그","저","한"]
        default: links = []; weakWords = []
        }
        var tokens = [Token]()
        for var token in input {
            token.substring = token.substring.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !token.substring.isEmpty else { continue }
            if !tokens.isEmpty && token.substring.allSatisfy({ marks.contains($0) || closing.contains($0) }) {
                let i = tokens.count - 1
                tokens[i].substring += token.substring
                tokens[i].duration = max(tokens[i].duration, token.timestamp + token.duration - tokens[i].timestamp)
            } else { tokens.append(token) }
        }
        var words = [Token]()
        for (index,token) in tokens.enumerated() {
            let chars = Array(token.substring)
            let next = index+1 < tokens.count ? tokens[index+1].substring.first : nil
            let limit = index+1 < tokens.count ? tokens[index+1].timestamp : length
            let duration = min(token.duration,limit-token.timestamp)
            guard duration > 0 else { continue }
            var chunks = [(String,Bool,Int)]()
            var text = "", pending = false
            func appendChunk() {
                let trimmed = text.trimmingCharacters(in:.whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    let weight = trimmed.filter { !$0.isWhitespace && !$0.isPunctuation }.count
                    chunks.append((trimmed,pending,max(1,weight)))
                }
                text = ""
                pending = false
            }
            for (i,c) in chars.enumerated() {
                if pending && !c.isWhitespace && !closing.contains(c) && !marks.contains(c) { appendChunk() }
                text.append(c)
                guard marks.contains(c) else { continue }
                let before = i > 0 ? chars[i-1] : words.last?.substring.last
                let after = i+1 < chars.count ? chars[i+1] : next
                if ".,．:".contains(c) && before?.isNumber == true && after?.isNumber == true { continue }
                pending = true
            }
            appendChunk()
            let total = chunks.reduce(0) { $0 + $1.2 }
            var offset = 0
            for (value,ends,weight) in chunks {
                let time = token.timestamp + duration * Double(offset) / Double(total)
                words.append(Token(timestamp:time,duration:duration * Double(weight) / Double(total),substring:value,endsClause:ends))
                offset += weight
            }
        }
        var rows = [Phrase]()
        var start = 0.0
        let padding = 0.5
        if let first = words.first, first.timestamp > padding + 0.00002 {
            start = first.timestamp - padding
            rows.append(Phrase(start:0,end:start,text:"",pause:true))
        }
        func append(_ text: String, to line: inout String) {
            if let left = line.last, let right = text.first,
               (!compact || left.isASCII), left.isLetter || left.isNumber || closing.contains(left),
               right.isLetter || right.isNumber || "¿¡".contains(right) {
                line += " "
            }
            line += text
        }
        func gap(after i: Int) -> Double {
            let next = i+1 < words.count ? words[i+1].timestamp : length
            return max(0, next - (words[i].timestamp + words[i].duration))
        }
        var first = 0
        while first < words.count {
            var line = ""
            var last = first
            for i in first..<words.count {
                append(words[i].substring, to:&line)
                last = i
                if words[i].endsClause || gap(after:i) > 0.48 { break }
                if compact {
                    if line.count > 30 { break }
                    continue
                }
                // Look ahead before wrapping so short endings stay with their clause.
                if line.count > 64 && i-first >= 5 {
                    var best = -Double.infinity
                    var size = 0
                    for j in first...(i-3) {
                        size += words[j].substring.count + 1
                        guard j >= first+2 else { continue }
                        let next = words[j+1].substring.lowercased()
                        let link = links.contains(next)
                        let weak = weakWords.contains(words[j].substring.lowercased())
                        let score = gap(after:j)*50 - abs(Double(size)-38)
                            + (link ? 14.0 : 0) - (weak ? 30.0 : 0)
                        if score > best { best = score; last = j }
                    }
                    break
                }
            }
            let next = last+1 < words.count ? words[last+1].timestamp : length
            let silence = gap(after:last)
            // Split short gaps once. Keep only surplus silence as a separate removable row.
            let final = last+1 == words.count
            let reserved = final ? padding : 2 * padding
            let pause = silence > reserved + 0.00002
            let end = pause ? next - silence + padding : (final ? length : next - silence/2)
            let followingStart = pause ? (final ? next : next - padding) : end
            let parts = words[first...last].map { Word(start:$0.timestamp,text:$0.substring,speechEnd:$0.timestamp+$0.duration) }
            var text = ""
            for part in parts { append(part.text, to:&text) }
            rows.append(Phrase(start:start,end:end,text:text,words:parts))
            if pause { rows.append(Phrase(start:end,end:followingStart,text:"",pause:true)) }
            start = followingStart
            first = last+1
        }
        return rows
    }
}

struct CutSelection {
    let pending: Int
    let total: Int
    let hasContent: Bool
    init(_ rows: [Phrase]) {
        pending = rows.reduce(0) { $0 + ($1.keep ? $1.markedWordCount : 1) }
        hasContent = rows.contains { !$0.playbackRanges.isEmpty }
        total = rows.count
    }
    static func cleared(_ rows: [Phrase]) -> [Phrase] {
        rows.map { row in
            var copy = row
            copy.keep = true
            copy.marked.removeAll()
            return copy
        }
    }
    var canDelete: Bool { pending > 0 && hasContent }
    var canSave: Bool { pending == 0 && total > 0 }
    var deleteFraction: Double { pending == 0 ? 0.39 : 0.59 }
}

struct CaptionSearch {
    var draft = ""
    private(set) var keyword = ""
    mutating func submit() {
        keyword = draft.trimmingCharacters(in:.whitespacesAndNewlines)
    }
    func matches(_ row: Phrase) -> Bool {
        keyword.isEmpty || row.text.localizedCaseInsensitiveContains(keyword)
    }
}

enum PlaybackRates {
    static let ticks = 5...20
    static func value(_ tick: Double) -> Double {
        min(20, max(5, tick.rounded())) / 10
    }
    static func position(_ time:Double, from old:Double, to new:Double) -> Double {
        time * old / new
    }
}

struct PauseSelection {
    let count: Int
    let allMarked: Bool
    init(_ rows: [Phrase]) {
        let pauses = rows.filter { $0.pause }
        count = pauses.count
        allMarked = !pauses.isEmpty && pauses.allSatisfy { !$0.keep }
    }
    func toggled(_ rows: [Phrase]) -> [Phrase] {
        var updated = rows
        for i in updated.indices where updated[i].pause {
            updated[i].keep = allMarked
        }
        return updated
    }
}
