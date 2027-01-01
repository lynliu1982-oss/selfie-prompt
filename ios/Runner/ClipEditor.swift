import SwiftUI
import PhotosUI
import AVKit

import Flutter

@MainActor enum ClipPresenter {
    static func open(_ arguments: [String:Any], result: @escaping FlutterResult) {
        guard #available(iOS 26.0, *) else {
            result(FlutterError(code:"requires26",message:nil,details:nil))
            return
        }
        guard let root = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where:{ $0.activationState == .foregroundActive })?.keyWindow?.rootViewController,
            root.presentedViewController == nil, let labels = arguments["labels"] as? [String:String] else {
            result(FlutterError(code:"editorBusy",message:nil,details:nil))
            return
        }
        let path = arguments["path"] as? String
        let language = arguments["locale"] as? String ?? Locale.preferredLanguages.first ?? Locale.current.identifier
        let editor = ClipEditor(initialURL:path.map { URL(fileURLWithPath:$0) },identifier:language,labels:labels) { [weak root] output in
            root?.dismiss(animated:true) { result(output) }
        }
        let host = UIHostingController(rootView:editor)
        host.modalPresentationStyle = .fullScreen
        root.present(host,animated:true)
    }
}

private enum CutPalette {
    static let canvas = Color(red:0.98,green:0.965,blue:0.933)
    static let muted = Color(red:0.949,green:0.933,blue:0.902)
    static let ink = Color(white:0.17)
    static let accent = Color(red:1,green:0.788,blue:0.078)
    static let focus = Color(red:1,green:0.941,blue:0.769)
    static let mark = Color(red:0.851,green:0.451,blue:0.4)
}

@available(iOS 26.0, *)
private extension View {
    func cutGlass<S: Shape>(_ shape: S, selected: Bool = false) -> some View {
        let colors: [Color] = selected
            ? [Color(red:1,green:0.986,blue:0.906), CutPalette.focus,
               Color(red:1,green:0.92,blue:0.675)]
            : [.white.opacity(0.90), .white.opacity(0.53), .white.opacity(0.72)]
        return self.background(
            shape.fill(LinearGradient(colors:colors,startPoint:.top,endPoint:.bottom))
                .shadow(color:.black.opacity(0.08),radius:5,x:0,y:3)
        ).overlay(shape.stroke(Color.white.opacity(0.87),lineWidth:0.85).allowsHitTesting(false))
    }

    func cutCanvas() -> some View {
        frame(maxWidth:.infinity,maxHeight:.infinity)
            .background(
                LinearGradient(
                    colors: [
                        Color(red:0.698,green:0.902,blue:0.831),
                        Color(red:0.965,green:0.953,blue:0.902),
                        Color(red:0.988,green:0.871,blue:0.788),
                    ],
                    startPoint:.topLeading,endPoint:.bottomTrailing
                ).ignoresSafeArea()
            )
            .toolbarBackground(.hidden,for:.navigationBar)
            .toolbarBackground(.visible,for:.navigationBar)
    }
}

@available(iOS 26.0, *)
private struct ClipEditor: View {
    let initialURL: URL?
    let identifier: String
    let labels: [String:String]
    let finish: ([String:Any]?) -> Void
    @StateObject private var studio = Studio()
    @State private var pick: PhotosPickerItem?
    @State private var picking = false
    @State private var started = false
    @State private var importedURL: URL?
    @State private var closing = false

    func t(_ key: String) -> String { labels[key] ?? key }
    func close(_ output: [String:Any]?) {
        guard !closing else { return }
        closing = true
        studio.stop()
        if let importedURL { try? FileManager.default.removeItem(at:importedURL) }
        finish(output)
    }
    func exportClip() {
        run {
            let url = try await studio.save(subtitles:subtitles)
            let size = try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize
            close(["path":url.path,"audio":studio.audioOnly,"duration":studio.duration,"bytes":size ?? 0])
        }
    }
    @State private var subtitles = true
    @State private var speedTick = 10.0
    @State private var showSpeed = false
    @State private var draggingSpeed = false
    private var speedLabel: String { String(format:"%.1f×", PlaybackRates.value(speedTick)) }

    func applySpeed() {
        let next = PlaybackRates.value(speedTick)
        let old = studio.speed
        guard old != next else { return }
        let resume = studio.player.rate > 0
        let rawTime = studio.player.currentTime().seconds
        let position = PlaybackRates.position(rawTime.isFinite ? rawTime : studio.position,from:old,to:next)
        studio.speed = next
        do {
            try studio.rebuild(play:false)
            studio.seek(min(max(0,position),studio.duration))
            if resume { studio.player.play() }
        } catch {
            studio.speed = old
            speedTick = (old * 10).rounded()
            try? studio.rebuild(play:false)
            studio.error = error.localizedDescription
        }
    }

    var speedBar: some View {
        HStack(spacing:10) {
            Text("0.5×")
            Slider(value:$speedTick, in:5...20, step:1, onEditingChanged: { editing in
                draggingSpeed = editing
                if !editing {
                    applySpeed()
                    withAnimation(.easeInOut(duration:0.18)) { showSpeed = false }
                }
            })
            .accessibilityLabel(t("speed")).accessibilityValue(speedLabel)
            Text("2.0×")
        }
        .font(.caption.monospacedDigit())
        .padding(.horizontal,14).padding(.vertical,6)
        .cutGlass(RoundedRectangle(cornerRadius:14))
        .padding(.horizontal,16)
        .onDisappear { draggingSpeed = false; applySpeed() }
    }
    func transcribe(_ url:URL) {
        run {
            try await studio.recognize(url,language:identifier)
            history = []
            future = []
            closeSearch()
        }
    }
    func run(_ work: @escaping @MainActor () async throws -> Void) {
        studio.busy = true
        studio.player.pause()
        Task { @MainActor in
            defer { studio.busy = false }
            do { try await work() }
            catch Failure.permission { studio.error = t("settings") }
            catch Failure.video { studio.error = t("invalidMedia") }
            catch Failure.empty { studio.error = t("empty") }
            catch Failure.speech { studio.error = t("unsupported") }
            catch { studio.error = error.localizedDescription }
        }
    }
    @State private var editing: Phrase?
    @State private var draft = ""
    @FocusState private var typing: Bool
    private var editLabel: String { t("editCaption") }

    func captionSheet(_ row: Phrase) -> some View {
        NavigationStack {
            VStack(alignment:.leading,spacing:14) {
                Text(clock(row.start) + " – " + clock(row.end)).monospacedDigit().foregroundStyle(.secondary)
                TextEditor(text:$draft)
                    .focused($typing).font(.title3)
                    .scrollContentBackground(.hidden).padding(10)
                    .cutGlass(RoundedRectangle(cornerRadius:14))
                HStack {
                    Button(t("restore")) { draft = row.original ?? row.text }
                    Spacer()
                    Text(t("onlyCaption")).font(.caption).foregroundStyle(.secondary)
                }
            }.padding()
            .cutCanvas()
            .navigationTitle(editLabel).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button(t("cancel")) { editing = nil }
                }
                ToolbarItem(placement:.confirmationAction) {
                    Button(t("save")) {
                        defer { editing = nil }
                        guard let i = studio.phrases.firstIndex(where: { $0.id == row.id }) else { return }
                        var rows = studio.phrases
                        rows[i].correct(draft)
                        guard rows[i].text != row.text else { return }
                        history.append(studio.phrases)
                        if history.count > 50 { history.removeFirst() }
                        future = []
                        studio.phrases = rows
                        if let j = studio.ids.firstIndex(of:row.id) { studio.captions[j].text = rows[i].text }
                        if !filter.matches(rows[i]) { filter = CaptionSearch() }
                    }.disabled(draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                }
            }
        }.onAppear { typing = true }
        .presentationDetents([.medium,.large])
        .interactiveDismissDisabled(draft != row.text)
    }

    @State private var history = [[Phrase]]()
    @State private var future = [[Phrase]]()
    @State private var filter = CaptionSearch()
    @FocusState private var searchFocus: Bool
    @State private var search = false
    @State private var fullscreen = false
    var selection: CutSelection { CutSelection(studio.phrases) }
    func change(_ rows:[Phrase], record:Bool = true) {
        if record {
            history.append(studio.phrases)
            if history.count > 50 { history.removeFirst() }
            future = []
        }
        studio.phrases = rows
        do { try studio.rebuild(play:false) } catch { studio.error = error.localizedDescription }
    }
    func clock(_ value:Double) -> String {
        String(format:"%02d:%02d",Int(value)/60,Int(value)%60)
    }
    private func editCaption(_ row: Phrase) {
        guard !row.pause, row.marked.isEmpty else { return }
        studio.player.pause()
        draft = row.text
        editing = row
    }

    @ViewBuilder
    private func captionOverlay(expanded: Bool) -> some View {
        if subtitles, let id = studio.active,
           let row = studio.phrases.first(where: { $0.id == id }), !row.pause {
            Text(row.visibleText)
                .font(expanded ? Font.headline : Font.caption.bold())
                .foregroundStyle(.white).shadow(radius:2)
                .multilineTextAlignment(.center)
                .padding(4).background(.black.opacity(0.42))
                .padding(.horizontal,8).frame(minHeight:44)
                .contentShape(Rectangle())
                .gesture(LongPressGesture(minimumDuration:0.4)
                    .exclusively(before:TapGesture())
                    .onEnded { gesture in
                        switch gesture {
                        case .first: editCaption(row)
                        case .second: studio.toggle()
                        }
                    })
                .accessibilityAction(named: Text(editLabel)) { editCaption(row) }
                .padding(.horizontal,expanded ? 16 : 58)
                .padding(.bottom,expanded ? 72 : 6)
        }
    }

    var preview: some View {
        ZStack(alignment:.bottom) {
            if studio.audioOnly {
                Image(systemName:"waveform").font(.system(size:52)).frame(maxWidth:.infinity,maxHeight:.infinity).onTapGesture{studio.toggle()}
            } else {
                Surface(player:studio.player).background(Color.black)
                    .overlay {
                        if let poster = studio.openingPoster {
                            Image(uiImage:poster).resizable().scaledToFit().frame(maxWidth:.infinity,maxHeight:.infinity)
                                .background(Color.black).allowsHitTesting(false)
                        }
                    }
                    .onTapGesture { studio.toggle() }
            }
            captionOverlay(expanded: false)
        }
    }
    var controls: some View {
        HStack(spacing:10) {
            Text(clock(studio.duration)).monospacedDigit()
            Button {
                withAnimation(.easeInOut(duration:0.18)) { showSpeed.toggle() }
            } label: {
                HStack(spacing:4) {
                    Text(speedLabel).monospacedDigit()
                    Image(systemName:showSpeed ? "chevron.up" : "chevron.down").font(.caption2)
                }.foregroundStyle(CutPalette.ink)
                    .padding(.horizontal,9).frame(height:32)
                    .cutGlass(Capsule(),selected:showSpeed)
            }.accessibilityLabel(t("speed")).accessibilityValue(speedLabel)
            Spacer()
            Button { studio.toggle() } label: { Image(systemName:studio.playing ? "pause.fill":"play.fill") }
            Spacer()
            Button {
                if let rows = history.popLast() { future.append(studio.phrases); change(rows,record:false) }
            } label: { Image(systemName:"arrow.uturn.backward") }.disabled(history.isEmpty)
            Button {
                if let rows = future.popLast() { history.append(studio.phrases); change(rows,record:false) }
            } label: { Image(systemName:"arrow.uturn.forward") }.disabled(future.isEmpty)
            if !studio.audioOnly { Button { studio.openingPoster = nil; fullscreen = true } label: { Image(systemName:"arrow.up.left.and.arrow.down.right") } }
        }.font(.subheadline).padding(.horizontal)
    }
    @State private var wordTarget: Phrase?

    func chooseWords(_ row:Phrase) {
        guard row.keep, !row.pause else { return }
        studio.player.pause()
        searchFocus = false
        wordTarget = row
    }

    func playRow(_ row:Phrase) {
        if let i = studio.ids.firstIndex(of:row.id) {
            studio.seek(studio.captions[i].start)
            studio.player.play()
        }
    }
    func line(_ row:Phrase) -> some View {
        HStack {
            Button {
                var rows = studio.phrases
                guard let i = rows.firstIndex(where:{$0.id == row.id}) else { return }
                rows[i].keep.toggle()
                change(rows)
            } label: { Image(systemName:row.selectionSymbol)
                    .foregroundStyle(row.keep && row.marked.isEmpty ? Color.secondary : CutPalette.mark)
                    .font(.title3).frame(width:40,height:44) }
                .accessibilityLabel(t("delete") + " " + row.text)
                .accessibilityAddTraits(row.keep && row.marked.isEmpty ? [] : .isSelected)
            Button { playRow(row) } label: {
                Text(clock(row.start)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .frame(minWidth:44,minHeight:44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(Text(clock(row.start)))
            if row.pause {
                Text(t("pause") + String(format:"%.2f s",row.end-row.start))
                    .strikethrough(!row.keep).foregroundStyle(row.keep ? Color.secondary : CutPalette.mark)
                    .frame(maxWidth:.infinity,alignment:.leading)
                    .onTapGesture { playRow(row) }
            } else {
                MarkedSentence(row:row)
                    .frame(maxWidth:.infinity,alignment:.leading)
                    .padding(.vertical,8).contentShape(Rectangle())
                    .gesture(LongPressGesture(minimumDuration:0.38).exclusively(before:TapGesture())
                        .onEnded { action in
                            switch action {
                            case .first: chooseWords(row)
                            case .second: playRow(row)
                            }
                        })
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { playRow(row) }
                    .accessibilityAction(named: Text(t("pickWords"))) { chooseWords(row) }
            }
            if !row.pause {
                Button {
                    editCaption(row)
                } label: {
                    Image(systemName:row.original == nil ? "pencil" : "pencil.circle.fill")
                        .foregroundStyle(row.original == nil ? Color.secondary : CutPalette.mark)
                        .frame(width:44,height:44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(editLabel).disabled(!row.marked.isEmpty)
            }
        }.padding(.horizontal,10).background(studio.active == row.id ? CutPalette.focus : .clear)
    }
    var transcript: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing:2) {
                    ForEach(studio.phrases.filter(filter.matches)) { row in
                        line(row).id(row.id)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .overlay {
                if !filter.keyword.isEmpty && !studio.phrases.contains(where:filter.matches) {
                    ContentUnavailableView.search(text:filter.keyword)
                }
            }
            .onChange(of:studio.active) { _,id in
                if let id, studio.playing { withAnimation { reader.scrollTo(id,anchor:.center) } }
            }
        }
    }
    func closeSearch() {
        searchFocus = false
        filter = CaptionSearch()
        search = false
    }

    func submitSearch() {
        filter.submit()
        searchFocus = false
    }

    var searchBar: some View {
        HStack(spacing:6) {
            if search {
                HStack {
                    TextField(t("search"),text:$filter.draft)
                        .focused($searchFocus).submitLabel(.search)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .onSubmit { submitSearch() }
                        .onAppear { searchFocus = true }
                    Button { closeSearch() } label: {
                        Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary)
                            .frame(width:36,height:38)
                    }.accessibilityLabel(t("cancel"))
                }.padding(.leading,12).cutGlass(Capsule())
            } else {
                let pauses = PauseSelection(studio.phrases)
                Button {
                    change(pauses.toggled(studio.phrases))
                } label: {
                    HStack(spacing:6) {
                        Image(systemName:pauses.allMarked ? "checkmark" : "waveform")
                        Text(t("selectPauses") + " (\(pauses.count))")
                            .lineLimit(1).minimumScaleFactor(0.75)
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(CutPalette.ink)
                    .padding(.horizontal,9).frame(height:30)
                    .cutGlass(Capsule(),selected:pauses.allMarked)
                    .frame(minHeight:44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(pauses.count == 0)
                .opacity(pauses.count == 0 ? 0.45 : 1)
                .accessibilityAddTraits(pauses.allMarked ? .isSelected : [])
                Button {
                    change(CutSelection.cleared(studio.phrases))
                } label: {
                    Text(t("deselectAll"))
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1).minimumScaleFactor(0.72)
                        .foregroundStyle(CutPalette.ink)
                        .padding(.horizontal,9).frame(height:30)
                        .cutGlass(Capsule())
                        .frame(minHeight:44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(selection.pending == 0)
                .opacity(selection.pending == 0 ? 0.45 : 1)
                Spacer(minLength:0)
            }
            Button {
                if search { submitSearch() } else { search = true }
            } label: {
                Image(systemName:search ? "arrow.right" : "magnifyingglass")
                    .font(.body.weight(.semibold)).frame(width:44,height:44)
                    .foregroundStyle(CutPalette.ink)
                    .cutGlass(Circle(),selected:search)
            }.accessibilityLabel(t("search"))
        }.padding(.horizontal,12)
    }

    func actionLabel(_ title:String, icon:String, active:Bool) -> some View {
        HStack(spacing:6) {
            Image(systemName:icon)
            Text(title).lineLimit(1).minimumScaleFactor(0.66)
        }.font(.subheadline.weight(.semibold))
            .foregroundStyle(active ? CutPalette.ink : Color.secondary)
            .padding(.horizontal,8)
            .frame(maxWidth:.infinity,minHeight:50)
            .cutGlass(Capsule(),selected:active)
            .contentShape(Rectangle())
    }

    var actions: some View {
        let state = selection
        let saveEnabled = state.canSave && studio.composition != nil
        let deleteTitle = t("delete") + (state.pending > 0 ? " (\(state.pending))" : "")
        return GeometryReader { proxy in
            HStack(spacing:10) {
                Button {
                    IntroScreen.bumpUsage("edit_delete")
                    closeSearch()
                    change(studio.phrases.compactMap { $0.confirmed() })
                } label: {
                    actionLabel(deleteTitle,icon:"trash",active:state.canDelete)
                }
                .frame(width:max(0,proxy.size.width-10)*CGFloat(state.deleteFraction))
                .disabled(!state.canDelete)
                Button { exportClip() } label: {
                    actionLabel(t("save"), icon:"square.and.arrow.down",active:saveEnabled)
                }.disabled(!saveEnabled)
            }.buttonStyle(.plain)
                .animation(.easeInOut(duration:0.2),value:state.pending > 0)
        }.frame(height:50).padding(.horizontal,16).padding(.bottom,6)
    }

    var timeline: some View {
        VStack(spacing:4) {
            preview.frame(height:searchFocus || studio.audioOnly ? 105 : 196)
                .clipShape(RoundedRectangle(cornerRadius: 20)).padding(.horizontal, 12)
                .overlay(alignment:.bottomTrailing) {
                    if !studio.audioOnly { Button { subtitles.toggle() } label: { Image(systemName:subtitles ? "captions.bubble.fill":"captions.bubble").padding(8).background(.regularMaterial,in:Circle()) }.padding() }
                }
            Slider(value:Binding(get:{min(studio.position,studio.duration)},set:{studio.seek($0)}),in:0...max(0.01,studio.duration)).padding(.horizontal)
            controls
            if showSpeed { speedBar }
            searchBar
            transcript.cutGlass(RoundedRectangle(cornerRadius:20))
                .clipShape(RoundedRectangle(cornerRadius: 20)).padding(.horizontal, 12)
            actions
        }.fullScreenCover(isPresented:$fullscreen) {
            VideoPlayer(player:studio.player)
                .overlay(alignment:.bottom) { captionOverlay(expanded: true) }
                .sheet(item:$editing) { row in captionSheet(row) }
                .overlay(alignment:.topLeading) { Button(t("back")) { fullscreen = false }.padding(10).background(.regularMaterial,in:Capsule()).padding() }
        }
    }
    var body: some View {
        NavigationStack {
            VStack {
                if studio.source != nil { timeline }
                else if !studio.busy {
                    Button(t(initialURL == nil ? "importMovie":"retranscribe")) {
                        if let initialURL { transcribe(initialURL) } else { picking = true }
                    }.buttonStyle(.plain).foregroundStyle(CutPalette.ink).padding(.horizontal,20).padding(.vertical,13).cutGlass(Capsule(),selected:true)
                }
            }.cutCanvas().navigationTitle(t("editTab")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.topBarLeading) {
                    Button { close(nil) } label: { Image(systemName:"xmark") }
                }
                ToolbarItem(placement:.topBarTrailing) {
                    if let url = studio.source {
                        Button { transcribe(url) } label: { Image(systemName:"arrow.clockwise") }
                            .accessibilityLabel(t("retranscribe"))
                    }
                }
            }
        }
        .preferredColorScheme(.light).tint(CutPalette.ink).disabled(studio.busy || closing)
        .overlay {
            if studio.busy {
                ProgressView(studio.downloading ? t("download"):t("processing"))
                    .padding(24).background(.regularMaterial,in:RoundedRectangle(cornerRadius:20))
            }
        }
        .task {
            guard !started else { return }
            started = true
            if let initialURL { transcribe(initialURL) } else { picking = true }
        }
        .photosPicker(isPresented:$picking,selection:$pick,matching:.videos)
        .onChange(of:pick) { _,item in
            guard let item else { return }
            run {
                defer { pick = nil }
                guard let file = try await item.loadTransferable(type:MovieFile.self) else { throw Failure.video }
                do {
                    try await studio.recognize(file.url,language:identifier)
                    importedURL = file.url
                } catch {
                    try? FileManager.default.removeItem(at:file.url)
                    throw error
                }
            }
        }
        .onChange(of:speedTick) { _,_ in
            if !draggingSpeed { applySpeed() }
        }
        .sheet(item:$wordTarget) { row in
            WordPicker(row:row,labels:labels) { marked in
                guard let i = studio.phrases.firstIndex(where: { $0.id == row.id }),
                      studio.phrases[i].text == row.text, studio.phrases[i].marked != marked else { return }
                var rows = studio.phrases
                rows[i].marked = marked
                change(rows)
            }
        }
        .sheet(item:Binding(get:{ fullscreen ? nil : editing },set:{ editing = $0 })) { row in captionSheet(row) }
        .alert(t("notice"),isPresented:Binding(get:{ !studio.error.isEmpty },set:{ if !$0 { studio.error = "" } })) {
            Button(t("done")) {}
            Button(t("settings")) { UIApplication.shared.open(URL(string:UIApplication.openSettingsURLString)!) }
        } message: { Text(studio.error) }
    }
}

final class CanvasView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
}
struct Surface: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context:Context) -> CanvasView { CanvasView() }
    func updateUIView(_ view:CanvasView,context:Context) { (view.layer as? AVPlayerLayer)?.player = player }
}


@available(iOS 26.0, *)
private struct MarkedSentence: View {
    let row: Phrase
    var body: some View {
        Text(attributed)
    }
    private var attributed: AttributedString {
        var output = AttributedString()
        var buffer = ""
        var struck = false
        func flush() {
            guard !buffer.isEmpty else { return }
            var part = AttributedString(buffer)
            part.foregroundColor = struck ? CutPalette.mark : CutPalette.ink
            if struck { part.strikethroughStyle = Text.LineStyle(pattern:.solid,color:CutPalette.mark) }
            output.append(part)
            buffer = ""
        }
        for (offset,c) in row.text.enumerated() {
            let deleted = !row.keep || row.marked.contains(offset)
            if deleted != struck { flush(); struck = deleted }
            buffer.append(c)
        }
        flush()
        return output
    }
}

@available(iOS 26.0, *)
private struct WordPicker: View {
    let row: Phrase
    let labels: [String: String]
    let apply: (Set<Int>) -> Void
    let choices: [CaptionWord]
    @State private var marked: Set<Int>
    @Environment(\.dismiss) private var dismiss

    init(row:Phrase,labels:[String: String],apply:@escaping (Set<Int>)->Void) {
        self.row = row
        self.labels = labels
        self.apply = apply
        choices = CaptionWord.choices(in:row.text)
        _marked = State(initialValue:row.marked)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment:.leading,spacing:12) {
                MarkedSentence(row:preview).font(.headline).padding(.horizontal)
                    .fixedSize(horizontal:false,vertical:true)
                ScrollView {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:90),spacing:8)],spacing:10) {
                        ForEach(choices) { word in
                            let selected = marked.contains(word.id)
                            Button {
                                if selected { marked.subtract(word.range) }
                                else { marked.formUnion(word.range) }
                            } label: {
                                Text(word.text).strikethrough(selected)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(selected ? CutPalette.mark : CutPalette.ink)
                                    .padding(.horizontal,6).frame(maxWidth:.infinity,minHeight:46)
                                    .cutGlass(RoundedRectangle(cornerRadius:12)).background(selected ? CutPalette.mark.opacity(0.44) : Color.clear,in:RoundedRectangle(cornerRadius:12))
                            }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }.padding(.horizontal)
                }
            }
            .cutCanvas()
            .navigationTitle(labels["pickWords"] ?? "pickWords")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button(labels["cancel"] ?? "cancel") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button(labels["done"] ?? "done") { apply(marked); dismiss() }
                        .disabled(marked == row.marked)
                }
            }
        }.presentationDetents([.medium,.large])
    }
    private var preview: Phrase {
        var p = row
        p.marked = marked
        return p
    }
}
