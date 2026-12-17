import Foundation

func segment(_ script: String) -> [Phrase] {
    let tokens = script.split(separator:" ").enumerated().map {
        Token(timestamp:Double($0.offset)*0.5,duration:0.4,substring:String($0.element))
    }
    let length = Double(tokens.count)*0.5
    let rows = Transcript.rows(tokens,length:length,language:"en")
    precondition(rows.first?.start == 0 && rows.last?.end == length)
    for (a,b) in zip(rows,rows.dropFirst()) { precondition(a.end == b.start) }
    precondition(rows.flatMap { $0.words.map { $0.start } } == tokens.map { $0.timestamp })
    precondition(rows.map { $0.text }.joined(separator:" ") == script)
    return rows
}
for phrase in ["the story I hear,", "the stories I hear,"] {
    let clauses = ["The place I visit,",phrase,"and the people I met along the way."]
    precondition(segment(clauses.joined(separator:" ")).map { $0.text } == clauses)
}
precondition(segment("I always love the recording every life.").count == 1)
let longRows = segment("The walk through the city was beautiful and we watched the sun go down along the way.")
precondition(longRows.count == 2 && longRows.allSatisfy { $0.words.count >= 3 })
let paused = Transcript.rows([Token(timestamp:0,duration:1,substring:"Hello,"),
                              Token(timestamp:2,duration:1,substring:"world.")],length:3,language:"en")
precondition(paused.count == 2 && paused[0].end == 1.5 && paused[1].start == 1.5)
print("Transcript segmentation checks passed")

func clauses(_ input:[String], _ expected:[String]){
    let tokens = input.enumerated().map { Token(timestamp: Double($0.offset),duration:1,substring:$0.element) }
    let rows = Transcript.rows(tokens,length:Double(tokens.count),language:"zh")
    precondition(rows.map{$0.text} == expected, "Split failed: " + input.joined())
    precondition(rows.first?.start == 0 && rows.last?.end == Double(tokens.count))
    for i in rows.indices {
        precondition(rows[i].end > rows[i].start)
        if i > 0 { precondition(rows[i-1].end == rows[i].start) }
    }
}
clauses(["今天，天气不错。我们走吧！"],["今天，","天气不错。","我们走吧！"])
clauses(["你好","，","世界","。","再见"],["你好，","世界。","再见"])
clauses(["他说：“好。”","然后走了。"],["他说：“好。”","然后走了。"])
clauses(["Hello, world. Next!"],["Hello,","world.","Next!"])
clauses(["一，","二。","三"],["一，","二。","三"])
clauses(["3.14元，1,000个。"],["3.14元，","1,000个。"])
clauses(["3",".","14","。","好"],["3.14。","好"])
clauses(["甲！？乙；丙"],["甲！？","乙；","丙"])
clauses(["你好。  ","下一句"],["你好。","下一句"])
print("9 punctuation checks passed")

var example = Phrase(start:1.5,end:3.75,text:"天气真号。",keep:false,words:[Word(start:1.5,text:"天气")])
let oldID = example.id
example.correct(" 天气真好。 ")
precondition(example.text=="天气真好。" && example.original=="天气真号。")
precondition(example.id==oldID && example.start==1.5 && example.end==3.75 && !example.keep && example.words[0].start==1.5)
example.correct("  ")
precondition(example.text=="天气真好。")
example.correct("天气真号。")
precondition(example.original == nil)
var joined = [Token]()
for part in ["你好","世界","。"] {
    Transcript.collect(Token(timestamp:0,duration:1,substring:part),into:&joined,length:2)
}
precondition(joined.count==1 && joined[0].substring=="你好世界。")
print("Caption correction checks passed")

func checkCutActions() {
    var rows = [Phrase(start:0,end:1,text:"First"), Phrase(start:1,end:2,text:"第二句")]
    var search = CaptionSearch()
    search.draft = " FIRST "
    precondition(rows.filter(search.matches).count == 2)
    search.submit()
    precondition(rows.filter(search.matches).map(\.text) == ["First"])
    let initial = CutSelection(rows)
    precondition(initial.canSave && !initial.canDelete && initial.deleteFraction < 0.5)
    rows[0].keep = false
    search.draft = "第二"
    search.submit()
    let selected = CutSelection(rows)
    precondition(rows.filter(search.matches).count == 1 && selected.pending == 1)
    precondition(selected.canDelete && !selected.canSave && selected.deleteFraction > 0.5)
    rows[1].keep = false
    precondition(!CutSelection(rows).canDelete && !CutSelection(rows).canSave)
    rows[1].keep = true
    let saved = CutSelection(rows.filter { $0.keep })
    precondition(saved.canSave && saved.deleteFraction == initial.deleteFraction)
}
checkCutActions()
print("Editor search and action checks passed")
var clearSentence = Phrase(start:0,end:2,text:"one two")
clearSentence.marked.formUnion(CaptionWord.choices(in:clearSentence.text)[1].range)
var clearPause = Phrase(start:2,end:3,text:"",pause:true)
clearPause.keep = false
let clearedAll = CutSelection.cleared([clearSentence,clearPause])
precondition(CutSelection(clearedAll).pending == 0 && clearedAll.allSatisfy { $0.keep && $0.marked.isEmpty })
precondition(clearedAll.map(\.id) == [clearSentence.id,clearPause.id])


func checkCharacterCuts() {
    var row = Phrase(start:0,end:3,text:"今天好。",words:[Word(start:0,text:"今天"),Word(start:2,text:"好。")])
    row.marked.insert(1)
    precondition(row.visibleText == "今好。" && row.playbackRanges == [0.0..<1.0,2.0..<3.0])
    precondition(CutSelection([row]).canDelete)
    var kept = row.confirmed()!
    precondition(kept.id == row.id && kept.text == "今好。" && kept.playbackRanges == row.playbackRanges)
    kept.marked.insert(0)
    precondition(kept.playbackRanges == [2.0..<3.0])
    row.marked.remove(1)
    precondition(row.visibleText == row.text && row.playbackRanges == [0.0..<3.0])
    row.marked = [0,1,2]
    precondition(!CutSelection([row]).canDelete && row.confirmed() == nil)
    var emoji = Phrase(start:0,end:3,text:"甲👩‍💻乙")
    emoji.marked.insert(1)
    precondition(emoji.visibleText == "甲乙" && emoji.playbackRanges.count == 2)
}
checkCharacterCuts()
print("Inline character deletion checks passed")

var indicator = Phrase(start:0,end:1,text:"示例")
precondition(indicator.selectionSymbol == "circle")
indicator.marked.insert(0)
precondition(indicator.selectionSymbol == "xmark.circle")
indicator.keep = false
precondition(indicator.selectionSymbol == "xmark.circle.fill")
print("Selection symbol checks passed")

let rates = PlaybackRates.ticks.map { PlaybackRates.value(Double($0)) }
precondition(rates.count == 16 && rates.first == 0.5 && rates.last == 2)
for (a,b) in zip(rates,rates.dropFirst()) { precondition(abs(b-a-0.1)<0.000001) }
precondition(PlaybackRates.value(12.999999) == 1.3)
precondition(PlaybackRates.position(12,from:1,to:1.5) == 8)
print("Speed slider tests passed")

let padded = Transcript.rows([Token(timestamp:1,duration:1,substring:"你好。"),Token(timestamp:4,duration:1,substring:"再见。")],length:6,language:"zh")
precondition(padded.count == 5 && padded[1].start == 0.5 && padded[1].end == 2.5)
precondition(padded[3].start == 3.5 && padded[3].end == 5.5)
precondition(padded[2].pause && padded[2].start == 2.5 && padded[2].end == 3.5)
let tight = Transcript.rows([Token(timestamp:0,duration:1,substring:"你好。"),Token(timestamp:1.25,duration:1,substring:"再见。")],length:2.25,language:"zh")
precondition(tight.count == 2 && tight[0].end == 1.125 && tight[1].start == tight[0].end)
precondition(tight[0].start == 0 && tight[1].end == 2.25)
var partial = padded[1]
partial.marked.insert(1)
precondition(partial.playbackRanges.count == 2)
precondition(abs(partial.playbackRanges[0].upperBound-1.56)<0.000001)
precondition(partial.playbackRanges[1] == 2.0..<2.5)
print("Sentence padding checks passed")

func verifyWordSelection() {
    var row = Phrase(start:0,end:4,text:"The story I hear,",words:[
        Word(start:0,text:"The"),Word(start:1,text:"story"),Word(start:2,text:"I"),Word(start:3,text:"hear,")])
    let choices = CaptionWord.choices(in:row.text)
    precondition(choices.map(\.text) == ["The","story","I","hear"])
    row.marked.formUnion(choices[1].range)
    precondition(row.visibleText == "The I hear," && row.markedWordCount == 1)
    precondition(row.playbackRanges == [0.0..<1.0,2.0..<4.0])
    precondition(row.confirmed()?.id == row.id && row.confirmed()?.text == "The I hear,")
    row.marked.subtract(choices[1].range)
    precondition(row.visibleText == row.text)
    var repeated = Phrase(start:0,end:3,text:"go go home.")
    let second = CaptionWord.choices(in:repeated.text)[1]
    precondition(second.id == 3)
    repeated.marked.formUnion(second.range)
    precondition(repeated.visibleText == "go home.")
    precondition(CaptionWord.choices(in:"don't re-enter!").map(\.text) == ["don't","re-enter"])
    let chinese = CaptionWord.choices(in:"今天去北京。")
    precondition(chinese.map(\.text).joined() == "今天去北京" && chinese.contains { $0.text.count > 1 })
}
verifyWordSelection()
print("Word picker checks passed")

// Word deletion must not eat speech around either cut boundary.
var speech = Phrase(start:0,end:3,text:"one two three",words:[
    Word(start:0,text:"one",speechEnd:1),
    Word(start:1,text:"two",speechEnd:2),
    Word(start:2,text:"three",speechEnd:3)])
speech.marked.formUnion(CaptionWord.choices(in:speech.text)[1].range)
let protected = speech.playbackRanges
precondition(protected.count == 2 && abs(protected[0].upperBound-1.06)<0.000001 && abs(protected[1].lowerBound-1.94)<0.000001)
precondition(speech.visibleText == "one three")
speech.marked = []
speech.correct("one longer three")
speech.marked.formUnion(CaptionWord.choices(in:speech.text)[1].range)
let corrected = speech.playbackRanges
precondition(corrected.count == 2 && abs(corrected[0].upperBound-1.06)<0.000001 && abs(corrected[1].lowerBound-1.94)<0.000001)
print("Adjacent speech boundary and corrected text timing checks passed")

func checkPauseSelection() {
    var text = Phrase(start:0,end:2,text:"Hello world")
    text.marked = Set(0..<5)
    let rows = [text, Phrase(start:2,end:3,text:"",pause:true),
                Phrase(start:3,end:4,text:"Bye",keep:false),
                Phrase(start:4,end:5,text:"",keep:false,pause:true)]
    let initial = PauseSelection(rows)
    precondition(initial.count == 2 && !initial.allMarked)
    let all = initial.toggled(rows)
    precondition(PauseSelection(all).allMarked && !all[1].keep && !all[3].keep)
    precondition(all[0].marked == text.marked && !all[2].keep)
    let cleared = PauseSelection(all).toggled(all)
    precondition(cleared[1].keep && cleared[3].keep && !cleared[2].keep && cleared[0].marked == text.marked)
    precondition(CutSelection(all).pending == 4 && CutSelection(cleared).pending == 2)
    let remaining = all.compactMap { $0.confirmed() }
    precondition(remaining.count == 1 && remaining[0].visibleText == "world")
    precondition(PauseSelection(remaining).count == 0 && !PauseSelection(remaining).allMarked)
}
checkPauseSelection()
print("Pause selection checks passed")
