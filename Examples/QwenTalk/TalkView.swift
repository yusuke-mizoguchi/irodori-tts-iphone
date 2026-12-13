import SwiftUI
import UniformTypeIdentifiers
import IrodoriTTSV5

/// Dark blue palette shared by every screen.
enum Theme {
    static let background = Color(red: 0.04, green: 0.063, blue: 0.133)
    static let panel = Color(red: 0.067, green: 0.102, blue: 0.2)
    static let panel2 = Color(red: 0.09, green: 0.133, blue: 0.247)
    static let line = Color(red: 0.145, green: 0.2, blue: 0.36)
    static let dock = Color(red: 0.047, green: 0.078, blue: 0.16)
    static let text = Color(red: 0.91, green: 0.933, blue: 0.988)
    static let sub = Color(red: 0.557, green: 0.612, blue: 0.761)
    static let blue = Color(red: 0.357, green: 0.549, blue: 1.0)
    static let deepBlue = Color(red: 0.184, green: 0.373, blue: 0.878)
    static let userBubble = Color(red: 0.137, green: 0.251, blue: 0.541)
    static let green = Color(red: 0.29, green: 0.84, blue: 0.69)
    static let amber = Color(red: 0.96, green: 0.725, blue: 0.26)
    static let violet = Color(red: 0.627, green: 0.549, blue: 1.0)
    static let coral = Color(red: 1.0, green: 0.541, blue: 0.42)
    static let gray = Color(red: 0.36, green: 0.4, blue: 0.48)
    static let red = Color(red: 1.0, green: 0.365, blue: 0.424)
}

@main
struct QwenTalkApp: App {
    @StateObject private var model: TalkModel

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        _model = StateObject(wrappedValue: TalkModel(support: support))
    }

    var body: some Scene {
        WindowGroup {
            TalkView(model: model)
                .preferredColorScheme(.dark)
                .tint(Theme.blue)
        }
    }
}

struct TalkView: View {
    @ObservedObject var model: TalkModel
    @State private var page = 0

    var body: some View {
        TabView(selection: $page) {
            ConversationView(model: model)
                .tabItem { Label("会話", systemImage: "bubble.left.and.bubble.right") }.tag(0)
            NavigationStack { SetupView(model: model) }
                .tabItem { Label("準備", systemImage: "arrow.down.circle") }.tag(1)
            NavigationStack { SettingsView(model: model) }
                .tabItem { Label("設定", systemImage: "slider.horizontal.3") }.tag(2)
        }
        .toolbarBackground(Theme.dock, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        .onAppear {
            if model.ready { model.warmUp() } else { page = model.voiceInstalled && model.recognitionInstalled ? 2 : 1 }
        }
    }
}

// MARK: - Conversation

private struct ConversationView: View {
    @ObservedObject var model: TalkModel
    @State private var typed = ""
    @AppStorage("talk.metricsExpanded") private var metricsExpanded = true

    var body: some View {
        VStack(spacing: 0) {
            header
            chips
            MetricsCard(metrics: model.metrics, expanded: $metricsExpanded)
                .padding(.horizontal, 12).padding(.bottom, 8)
            chat
            dock
        }
        .background(Theme.background.ignoresSafeArea())
        .foregroundStyle(Theme.text)
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(model.characterName).font(.system(size: 20, weight: .bold))
                Text("Qwen Talk 4-v5").font(.caption2).foregroundStyle(Theme.sub)
            }
            Spacer()
            Button(action: model.resetConversation) {
                Label("はじめから", systemImage: "arrow.counterclockwise")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Theme.panel2, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line))
            }
            .foregroundStyle(Theme.text)
            .disabled(model.recording)
        }
        .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 8)
    }

    private enum ChipState { case ready, loading, missing }

    private func state(installed: Bool, loaded: Bool) -> ChipState {
        !installed ? .missing : (loaded ? .ready : (model.busy ? .loading : .missing))
    }

    private var chips: some View {
        let brainState: ChipState = !model.brainAvailable ? .missing
            : (model.brainLoaded && model.warmedUp ? .ready : .loading)
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
            chip("頭", model.brainLabel, brainState, highlight: true)
            chip("声", "Irodori v5 INT8", state(installed: model.voiceInstalled, loaded: model.warmedUp))
            chip("耳", "ReazonSpeech", state(installed: model.recognitionInstalled, loaded: model.recognizerReady))
            chip("参照", model.selectedReferenceName, model.voiceInstalled ? .ready : .missing)
        }
        .padding(.horizontal, 12).padding(.bottom, 8)
    }

    private func chip(_ label: String, _ value: String, _ state: ChipState, highlight: Bool = false) -> some View {
        let dot: Color = state == .ready ? (highlight ? Theme.blue : Theme.green) : (state == .loading ? Theme.amber : Theme.gray)
        return HStack(spacing: 6) {
            Circle().fill(dot).frame(width: 8, height: 8)
            Text(label).foregroundStyle(Theme.sub).frame(width: 26, alignment: .leading)
            Text(value).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(highlight ? Theme.deepBlue.opacity(0.28) : Theme.panel, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(highlight ? Theme.deepBlue.opacity(0.8) : Theme.line))
    }

    private var chat: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(model.lines) { line in
                        bubble(line).id(line.id)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 6)
            }
            .onChange(of: model.lines.last?.text) { _, _ in
                if let last = model.lines.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    private func bubble(_ line: TalkLine) -> some View {
        let user = line.speaker == .user
        return VStack(alignment: user ? .trailing : .leading, spacing: 3) {
            if !user { Text(model.characterName).font(.caption2).foregroundStyle(Theme.sub) }
            Text(line.text.isEmpty ? "…" : line.text)
                .font(.system(size: 15))
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(user ? Theme.userBubble : Theme.panel2,
                            in: UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: user ? 18 : 4,
                                                       bottomTrailingRadius: user ? 4 : 18, topTrailingRadius: 18))
                .overlay {
                    if !user {
                        UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 4,
                                               bottomTrailingRadius: 18, topTrailingRadius: 18).stroke(Theme.line)
                    }
                }
                .textSelection(.enabled)
            if let note = line.note {
                Text(note).font(.system(size: 10.5)).foregroundStyle(Theme.sub).monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity, alignment: user ? .trailing : .leading)
        .padding(user ? .leading : .trailing, 48)
    }

    private var dock: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                if model.busy || model.thinking {
                    ProgressView().controlSize(.small)
                } else {
                    Circle().fill(model.failed ? Theme.red : Theme.blue).frame(width: 8, height: 8)
                        .shadow(color: Theme.blue.opacity(0.5), radius: 4)
                }
                Text(model.status).font(.footnote)
                    .foregroundStyle(model.failed ? Theme.red : Theme.sub)
                    .lineLimit(3)
                Spacer()
                if let memory = model.memoryMiB {
                    Text(String(format: "メモリ %.0f MiB", memory)).font(.caption2).foregroundStyle(Theme.sub).monospacedDigit()
                }
            }
            HStack(spacing: 8) {
                TextField("", text: $typed, prompt: Text("文字で話しかける").foregroundStyle(Theme.sub))
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.line))
                    .submitLabel(.send)
                    .onSubmit { model.send(text: typed); typed = "" }
                Button("送る") { model.send(text: typed); typed = "" }
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .background(Theme.panel2, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.line))
                    .disabled(!model.ready || model.busy || typed.isEmpty)
            }
            Button(action: model.toggleRecording) {
                HStack(spacing: 10) {
                    Image(systemName: model.recording ? "stop.fill" : (model.busy ? "hand.raised.fill" : "mic.fill"))
                    Text(micTitle).monospacedDigit()
                }
                .font(.system(size: 17, weight: .heavy))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity).frame(height: 56)
                .background(micBackground, in: RoundedRectangle(cornerRadius: 20))
            }
            .disabled(!model.ready)
            .opacity(model.ready ? 1 : 0.5)
            .accessibilityLabel(model.recording ? "話し終えた" : (model.busy ? "止める" : "話しかける"))
        }
        .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 10)
        .background(Theme.dock)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private var micTitle: String {
        if model.recording { return String(format: "話し終えたら押す  %.1f 秒", model.recordingSeconds) }
        return model.busy ? "止める" : "押して話す"
    }

    private var micBackground: LinearGradient {
        model.recording
            ? LinearGradient(colors: [Theme.red.opacity(0.85), Theme.red], startPoint: .leading, endPoint: .trailing)
            : LinearGradient(colors: [Theme.deepBlue, Theme.blue], startPoint: .leading, endPoint: .trailing)
    }
}

/// The latest turn: total wait to the first sound, its parts as a stacked bar, and a few rates.
private struct MetricsCard: View {
    let metrics: TurnMetrics?
    @Binding var expanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("前のターン　話し終わり → 声が出るまで").font(.caption).foregroundStyle(Theme.sub)
                Spacer()
                if let total = metrics?.total {
                    Text(String(format: "%.2f", total)).font(.system(size: 22, weight: .heavy)).foregroundStyle(Theme.blue).monospacedDigit()
                    + Text(" 秒").font(.caption).foregroundStyle(Theme.sub)
                } else {
                    Text("—").font(.system(size: 22, weight: .heavy)).foregroundStyle(Theme.sub)
                }
                Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2).foregroundStyle(Theme.sub)
            }
            if expanded {
                if let metrics, let total = metrics.total, total > 0 {
                    bar(metrics, total: total).padding(.top, 8).padding(.bottom, 6)
                    legend(metrics)
                    Divider().overlay(Theme.line).padding(.vertical, 7)
                    stats(metrics)
                } else {
                    Text("話しかけると、ここに時間の内訳が出るよ。").font(.caption).foregroundStyle(Theme.sub).padding(.top, 6)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.line))
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() } }
    }

    private struct Part: Identifiable {
        let name: String
        let seconds: Double
        let color: Color
        var id: String { name }
    }

    private func parts(_ m: TurnMetrics) -> [Part] {
        [Part(name: "聞き取り", seconds: m.hearing ?? 0, color: Theme.violet),
         Part(name: "1文目まで", seconds: m.firstPiece ?? 0, color: Theme.blue),
         Part(name: "声1文目", seconds: m.firstVoice ?? 0, color: Theme.coral),
         Part(name: "その他", seconds: m.other ?? 0, color: Theme.gray)]
    }

    private func bar(_ m: TurnMetrics, total: Double) -> some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                ForEach(parts(m)) { part in
                    Rectangle().fill(part.color).frame(width: max(0, geometry.size.width * min(1, part.seconds / total)))
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: 10)
        .background(Theme.background)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func legend(_ m: TurnMetrics) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 4) {
            ForEach(Array(parts(m).prefix(3))) { part in
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).fill(part.color).frame(width: 8, height: 8)
                    Text(part.name).foregroundStyle(Theme.sub)
                    Spacer(minLength: 2)
                    Text(part.seconds > 0 ? String(format: "%.2f s", part.seconds) : "—").monospacedDigit()
                }
                .font(.system(size: 11))
            }
        }
    }

    private func stats(_ m: TurnMetrics) -> some View {
        HStack {
            stat("声の RTF", m.rtf.map { String(format: "%.2f", $0) } ?? "—")
            Spacer()
            stat("返事", m.tokensPerSecond > 0 ? String(format: "%.0f tok/s", m.tokensPerSecond) : "—")
            Spacer()
            if let draft = m.draft {
                stat("先読み", "\(draft.kept)/\(draft.drafted)")
            } else {
                stat("文の間", String(format: "%.0f ms", m.gapSeconds * 1000))
            }
        }
        .font(.system(size: 11))
    }

    private func stat(_ label: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(Theme.sub)
            Text(value).fontWeight(.semibold).monospacedDigit()
        }
    }
}

// MARK: - Setup

private struct SetupView: View {
    @ObservedObject var model: TalkModel
    @State private var importing = false
    @State private var confirmRemove = false
    @State private var renaming: IrodoriV5Reference?
    @State private var newName = ""

    private func row(_ title: String, _ detail: String, installed: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: installed ? "checkmark.circle.fill" : "arrow.down.circle")
                .foregroundStyle(installed ? Theme.green : Theme.blue)
            VStack(alignment: .leading) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(Theme.sub)
            }
            Spacer()
            if !installed {
                Button("取得", action: action).disabled(model.downloading || model.busy)
            }
        }
    }

    var body: some View {
        Form {
            Section {
                Picker("Qwen4 のモデル", selection: $model.variant) {
                    ForEach(QwenVariant.allCases) { variant in
                        Text(variant.label + (model.installedVariants.contains(variant) ? " ✓" : "")).tag(variant)
                    }
                }
                .disabled(model.downloading || model.busy)
                row("Qwen4 35B-A3B \(model.variant.label)",
                    model.qwenInstalled
                        ? String(format: "約%.1f GB · 返事を考えます（オフライン）", Double(model.variant.totalBytes) / 1e9)
                        : String(format: "取得 約%.1f GB · Claude だけで使うなら不要です", Double(model.qwenDownloadBytes) / 1e9),
                    installed: model.qwenInstalled, action: model.downloadQwen)
                row("Irodori v5 Small MF INT8", "約1.5 GB · 声にします", installed: model.voiceInstalled, action: model.downloadVoice)
                row("ReazonSpeech Q4_K", "約357 MB · 声を文字にします", installed: model.recognitionInstalled, action: model.downloadRecognition)
                if let text = model.downloadText {
                    VStack(alignment: .leading) {
                        Text(text).font(.callout).monospacedDigit()
                        if let fraction = model.downloadFraction { ProgressView(value: fraction) }
                        Button("止める", role: .destructive, action: model.cancelDownload)
                    }
                }
            } header: { Text("モデル") }
              footer: { Text("2つの Qwen4 モデルは2つ目のファイル（約11.5 GB）が共通なので、切り替えて取得するのは1つ目だけです。Wi-Fi で、充電しながら取得してください。途中で止めても、もう一度押すと続きから再開します。どれも SHA-256 で確かめます。") }
              .listRowBackground(Theme.panel)

            Section {
                referenceRow(nil)
                ForEach(model.references) { item in
                    referenceRow(item)
                        .swipeActions {
                            Button("削除", role: .destructive) { model.removeReference(item) }
                        }
                }
                Button {
                    importing = true
                } label: {
                    Label("WAV を取り込む", systemImage: "plus")
                }
                .disabled(!model.voiceInstalled || model.busy)
            } header: { Text("参照音声") }
              footer: { Text("押すとその声を使います。鉛筆で名前を変えられます（声のファイルはそのまま）。左にずらすと削除します。使用許可のある声だけを使ってください。30秒を超える音声は先頭30秒を使います。") }
              .listRowBackground(Theme.panel)

            Section {
                Text(model.status).font(.callout).foregroundStyle(model.failed ? Theme.red : Theme.sub)
                if model.qwenInstalled {
                    Button("選んでいる Qwen4 のモデルを削除", role: .destructive) { confirmRemove = true }
                        .disabled(model.busy || model.downloading)
                }
            }
            .listRowBackground(Theme.panel)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .navigationTitle("準備")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio]) { result in
            if case let .success(url) = result { model.importReference(url) }
        }
        .confirmationDialog("\(model.variant.label) を削除しますか？（もう一方のモデルが使う共通ファイルは残します）", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("削除", role: .destructive, action: model.removeQwen)
        }
        .alert("名前を変える", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("名前", text: $newName)
            Button("やめる", role: .cancel) { renaming = nil }
            Button("変える") {
                if let item = renaming { model.renameReference(item, to: newName) }
                renaming = nil
            }
        } message: {
            if let item = renaming {
                Text(String(format: "%@（%.0f 秒）\n空にすると元の名前に戻します。", item.title, item.seconds))
            }
        }
    }

    private func referenceRow(_ item: IrodoriV5Reference?) -> some View {
        let selected = model.selectedReferenceID == item?.id
        return HStack(spacing: 10) {
            Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                .foregroundStyle(selected ? Theme.blue : Theme.sub)
            Text(item.map(model.displayName) ?? "なし（標準の声）").foregroundStyle(Theme.text)
            Spacer()
            if let item {
                Text(String(format: "%.0f 秒", item.seconds)).font(.caption).foregroundStyle(Theme.sub).monospacedDigit()
                Button {
                    newName = model.displayName(item); renaming = item
                } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Theme.blue)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if !model.busy { model.selectedReferenceID = item?.id } }
    }
}

// MARK: - Settings

private struct SettingsView: View {
    @ObservedObject var model: TalkModel
    @State private var keyText = ""
    @State private var openPreset: Int?
    @State private var renamingPreset: Int?
    @State private var presetName = ""

    var body: some View {
        Form {
            Section {
                Picker("返事を考える", selection: $model.brain) {
                    Text("Qwen4（オフライン）").tag(ReplyBrain.qwen)
                    Text("Claude Haiku 5.5").tag(ReplyBrain.claude)
                }
                .pickerStyle(.segmented)
                .disabled(model.busy)
                if let tail = model.apiKeyTail {
                    HStack {
                        Text("API キー")
                        Spacer()
                        Text("sk-ant-…\(tail)").font(.system(.callout, design: .monospaced)).foregroundStyle(Theme.sub)
                        Text("● 保存済み").font(.caption).foregroundStyle(Theme.green)
                    }
                    HStack {
                        Button("接続を確かめる", action: model.testAPIKey)
                        Spacer()
                        if let result = model.apiTestText {
                            Text(result).font(.caption).foregroundStyle(model.apiTestFailed ? Theme.red : Theme.green)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    Button("API キーを削除", role: .destructive, action: model.deleteAPIKey)
                } else {
                    SecureField("API キー（sk-ant-…）", text: $keyText)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("保存する") { model.saveAPIKey(keyText); keyText = "" }
                        .disabled(keyText.trimmingCharacters(in: .whitespaces).isEmpty)
                    if let result = model.apiTestText, model.apiTestFailed {
                        Text(result).font(.caption).foregroundStyle(Theme.red)
                    }
                }
            } header: { Text("返事を考える") }
              footer: { Text("Claude を選ぶと、返事を考える部分だけがインターネット経由になります（会話の文字が Anthropic に送られます）。声の認識と合成は iPhone の中のままです。キーは iPhone のキーチェーンに保存し、画面には末尾4文字だけ出します。電波がないときは Qwen4 に切り替えてください。") }
              .listRowBackground(Theme.panel)

            Section {
                ForEach(model.presets) { preset in
                    presetRow(preset)
                }
            } header: { Text("キャラクター（システムプロンプト）") }
              footer: { Text("丸を押すとそのキャラクターに切り替わります（会話ははじめからになります）。行を押すと開いて中身を編集します。短いほど返事が早くなります。") }
              .listRowBackground(Theme.panel)

            Section {
                TextField("例：落ち着いた声で、少しゆっくり", text: $model.voiceStyle)
            } header: { Text("話し方の指定（任意）") }
              .listRowBackground(Theme.panel)

            Section {
                Toggle("声の調子の目印を使う", isOn: $model.useVoiceMarkers)
                Toggle("最初の一言を読点で早く出す", isOn: $model.earlyFirstPiece)
                Text(VoiceMarkers.tones.map { "【\($0.marker)】" }.joined() + " " + VoiceMarkers.events.map { "【\($0.marker)】" }.joined())
                    .font(.caption).foregroundStyle(Theme.sub)
            } header: { Text("声の調子") }
              footer: { Text("キャラクターの設定で返事に目印を書かせ、Irodori v5 の調子のタグに置き換えます（画面には出しません）。オフにすると目印は読まずに消すだけになります。声は15〜28文字ずつのまとまりで作ります。15文字に満たない文は次の文とつなげ、28文字を超える文は読点で分けます。") }
              .listRowBackground(Theme.panel)

            Section {
                Stepper("最大 \(model.maxReplyTokens) トークン", value: $model.maxReplyTokens, in: 40...512, step: 20)
            } header: { Text("返事の長さ") }
              .listRowBackground(Theme.panel)

            Section {
                NavigationLink("サンプリング（温度・top_p など）") { SamplingView(model: model) }
                Toggle("先読み生成（MTP・試験中）", isOn: $model.speculative)
            } header: { Text("Qwen4 だけの設定") }
              footer: { Text("Claude のときは使いません。先読み生成は今のところ遅くなるので、オフをおすすめします。") }
              .listRowBackground(Theme.panel)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .navigationTitle("設定")
        .alert("名前を変える", isPresented: Binding(get: { renamingPreset != nil }, set: { if !$0 { renamingPreset = nil } })) {
            TextField("名前", text: $presetName)
            Button("やめる", role: .cancel) { renamingPreset = nil }
            Button("変える") {
                if let index = renamingPreset { model.renamePreset(index, to: presetName) }
                renamingPreset = nil
            }
        }
    }

    @ViewBuilder
    private func presetRow(_ preset: PromptPreset) -> some View {
        let active = preset.id == model.activePreset
        let open = openPreset == preset.id
        HStack(spacing: 10) {
            Button {
                model.usePreset(preset.id)
            } label: {
                Image(systemName: active ? "largecircle.fill.circle" : "circle")
                    .font(.title3)
                    .foregroundStyle(active ? Theme.blue : (preset.isEmpty ? Theme.gray : Theme.sub))
            }
            .buttonStyle(.borderless)
            .disabled(preset.isEmpty || model.busy)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(preset.name).foregroundStyle(preset.isEmpty ? Theme.sub : Theme.text)
                    if active {
                        Text("使用中").font(.system(size: 10.5)).foregroundStyle(Theme.green)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.green.opacity(0.5)))
                    }
                }
                if !open {
                    Text(preset.isEmpty ? "（空）" : firstLine(preset.text))
                        .font(.caption).foregroundStyle(Theme.sub).lineLimit(1)
                }
            }
            Spacer()
            Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption).foregroundStyle(Theme.sub)
        }
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { openPreset = open ? nil : preset.id } }
        if open {
            TextEditor(text: Binding(get: { model.presets[preset.id].text },
                                     set: { model.updatePreset(preset.id, text: $0) }))
                .frame(minHeight: 160)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(Theme.background, in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Button("これを使う") { model.usePreset(preset.id) }
                    .buttonStyle(.borderedProminent)
                    .disabled(active || preset.isEmpty || model.busy)
                Spacer()
                Button("名前を変える") { presetName = preset.name; renamingPreset = preset.id }
                    .buttonStyle(.bordered)
            }
            HStack {
                Button("既定の文章を入れる") { model.fillPresetWithDefault(preset.id) }
                    .buttonStyle(.bordered)
                Spacer()
                Button("空にする", role: .destructive) { model.clearPreset(preset.id) }
                    .buttonStyle(.bordered)
                    .disabled(active)
            }
        }
    }

    private func firstLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    }
}

private struct SamplingView: View {
    @ObservedObject var model: TalkModel

    var body: some View {
        Form {
            Section {
                slider("温度", value: $model.temperature, range: 0...1.5, step: 0.05, format: "%.2f")
                slider("top_p", value: $model.topP, range: 0.05...1, step: 0.05, format: "%.2f")
                Stepper("top_k \(model.topK == 0 ? "なし" : String(model.topK))", value: $model.topK, in: 0...100, step: 5)
                slider("min_p", value: $model.minP, range: 0...0.3, step: 0.01, format: "%.2f")
                slider("繰り返しペナルティ", value: $model.repeatPenalty, range: 1...1.5, step: 0.01, format: "%.2f")
                Stepper("繰り返しの対象 \(model.repeatWindow) トークン", value: $model.repeatWindow, in: 0...512, step: 32)
                Button("推奨設定に戻す", action: model.resetSampling)
                if model.samplingNeedsCutoff {
                    Text("JA-NoZhLeak は top_k 40 以下か min_p 0.01 以上が必要なので、min_p を 0.01 にして使います。")
                        .font(.caption).foregroundStyle(Theme.amber)
                }
            } footer: { Text("推奨設定は 温度 0.7・top_p 0.8・top_k 20・min_p 0.05・繰り返しペナルティ 1.10・対象 128。温度を 0 にすると毎回同じ返事になります。変えた設定は次の返事から使います。") }
              .listRowBackground(Theme.panel)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .navigationTitle("サンプリング")
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double, format: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: format, value.wrappedValue)).monospacedDigit().foregroundStyle(Theme.sub)
            }
            Slider(value: value, in: range, step: step)
        }
    }
}
