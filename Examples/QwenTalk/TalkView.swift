import SwiftUI
import UniformTypeIdentifiers
import IrodoriTTSV5

@main
struct QwenTalkApp: App {
    @StateObject private var model: TalkModel

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        _model = StateObject(wrappedValue: TalkModel(support: support))
    }

    var body: some Scene {
        WindowGroup { TalkView(model: model) }
    }
}

struct TalkView: View {
    @ObservedObject var model: TalkModel
    @State private var page = 0

    var body: some View {
        TabView(selection: $page) {
            NavigationStack { ConversationView(model: model) }
                .tabItem { Label("会話", systemImage: "bubble.left.and.bubble.right") }.tag(0)
            NavigationStack { SetupView(model: model) }
                .tabItem { Label("準備", systemImage: "arrow.down.circle") }.tag(1)
            NavigationStack { SettingsView(model: model) }
                .tabItem { Label("設定", systemImage: "slider.horizontal.3") }.tag(2)
        }
        .onAppear {
            if model.ready { model.warmUp() } else { page = 1 }
        }
    }
}

private struct ConversationView: View {
    @ObservedObject var model: TalkModel
    @State private var typed = ""

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(model.lines) { line in
                            VStack(alignment: line.speaker == .user ? .trailing : .leading, spacing: 4) {
                                Text(line.text.isEmpty ? "…" : line.text)
                                    .padding(12)
                                    .background(line.speaker == .user ? Color.accentColor.opacity(0.18) : Color(uiColor: .secondarySystemBackground),
                                                in: RoundedRectangle(cornerRadius: 14))
                                    .textSelection(.enabled)
                                if let note = line.note {
                                    Text(note).font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: line.speaker == .user ? .trailing : .leading)
                            .id(line.id)
                        }
                    }
                    .padding()
                }
                .onChange(of: model.lines.last?.text) { _, _ in
                    if let last = model.lines.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }

            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    if model.busy || model.thinking { ProgressView() }
                    Text(model.status).font(.callout)
                        .foregroundStyle(model.failed ? Color.red : Color.secondary)
                    Spacer()
                    if let memory = model.memoryMiB {
                        Text(String(format: "%.0f MiB", memory)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                Button(action: model.toggleRecording) {
                    ZStack {
                        Circle().fill(model.recording ? Color.red : Color.accentColor).frame(width: 84, height: 84)
                        Image(systemName: model.recording ? "stop.fill" : (model.busy ? "hand.raised.fill" : "mic.fill"))
                            .font(.system(size: 32, weight: .semibold)).foregroundStyle(.white)
                    }
                }
                .disabled(!model.ready)
                .accessibilityLabel(model.recording ? "話し終えた" : (model.busy ? "止める" : "話しかける"))
                if model.recording {
                    Text(String(format: "%.1f 秒", model.recordingSeconds)).monospacedDigit().foregroundStyle(.red)
                }
                HStack {
                    TextField("文字で話しかける", text: $typed)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.send)
                        .onSubmit { model.send(text: typed); typed = "" }
                    Button("送る") { model.send(text: typed); typed = "" }
                        .disabled(!model.ready || model.busy || typed.isEmpty)
                }
            }
            .padding()
            .background(.bar)
        }
        .navigationTitle("Qwen 会話")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("はじめから", action: model.resetConversation).disabled(model.recording)
            }
        }
    }
}

private struct SetupView: View {
    @ObservedObject var model: TalkModel
    @State private var importing = false
    @State private var confirmRemove = false

    private func row(_ title: String, _ detail: String, installed: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: installed ? "checkmark.circle.fill" : "arrow.down.circle")
                .foregroundStyle(installed ? Color.green : Color.accentColor)
            VStack(alignment: .leading) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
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
                        ? String(format: "約%.1f GB · 返事を考えます", Double(model.variant.totalBytes) / 1e9)
                        : String(format: "取得 約%.1f GB · 返事を考えます", Double(model.qwenDownloadBytes) / 1e9),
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
              footer: { Text("2つのモデルは2つ目のファイル（約11.5 GB）が共通なので、切り替えて取得するのは1つ目だけです。Wi-Fi で、充電しながら取得してください。取得中は画面が消えないようにします。途中で止めても、もう一度押すと続きから再開します。どれも SHA-256 で確かめます。") }

            Section {
                if model.references.isEmpty {
                    Text("まだありません。なしでも話せます。").foregroundStyle(.secondary)
                }
                Picker("使う声", selection: $model.selectedReferenceID) {
                    Text("なし（標準の声）").tag(UUID?.none)
                    ForEach(model.references) { item in
                        Text(String(format: "%@（%.0f 秒）", item.title, item.seconds)).tag(Optional(item.id))
                    }
                }
                Button("WAV を取り込む") { importing = true }
                    .disabled(!model.voiceInstalled || model.busy)
                ForEach(model.references) { item in
                    Button("「\(item.title)」を削除", role: .destructive) { model.removeReference(item) }
                        .disabled(model.busy)
                }
            } header: { Text("参照音声") }
              footer: { Text("使用許可のある声だけを使ってください。30秒を超える音声は先頭30秒を使います。") }

            Section {
                Text(model.status).font(.callout).foregroundStyle(model.failed ? Color.red : Color.secondary)
                if model.qwenInstalled {
                    Button("選んでいる Qwen4 のモデルを削除", role: .destructive) { confirmRemove = true }
                        .disabled(model.busy || model.downloading)
                }
            }
        }
        .navigationTitle("準備")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio]) { result in
            if case let .success(url) = result { model.importReference(url) }
        }
        .confirmationDialog("\(model.variant.label) を削除しますか？（もう一方のモデルが使う共通ファイルは残します）", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("削除", role: .destructive, action: model.removeQwen)
        }
    }
}

private struct SettingsView: View {
    @ObservedObject var model: TalkModel

    var body: some View {
        Form {
            Section {
                TextEditor(text: $model.systemPrompt).frame(minHeight: 160)
                Button("最初の口調に戻す") { model.systemPrompt = TalkModel.defaultPrompt }
            } header: { Text("キャラクター（システムプロンプト）") }
              footer: { Text("短いほど返事が早くなります。変えたら「はじめから」を押すと確実に反映されます。") }
            Section {
                TextField("例：落ち着いた声で、少しゆっくり", text: $model.voiceStyle)
            } header: { Text("話し方の指定（任意）") }
            Section {
                Toggle("声の調子の目印を使う", isOn: $model.useVoiceMarkers)
                Toggle("最初の一言を読点で早く出す", isOn: $model.earlyFirstPiece)
                Toggle("先読み生成（MTP・試験中）", isOn: $model.speculative)
                Text(VoiceMarkers.tones.map { "【\($0.marker)】" }.joined() + " " + VoiceMarkers.events.map { "【\($0.marker)】" }.joined())
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("声の調子") }
              footer: { Text("キャラクターの設定で Qwen4 に目印を書かせ、Irodori v5 の調子のタグに置き換えます。オフにすると目印は読まずに消すだけになります。「最初の一言を読点で早く出す」は声が早く出ます。「先読み生成」は Qwen4 の MTP 層で数文字先を下書きしてまとめて確かめます。切り替えると次の返事でモデルを読み込み直し、メモリを数百MB多く使います。返事の下に採用された数/下書きの数が出ます。8文字に満たない文は次の文とつなげ、28文字を超える文は読点で分けて読みます。目印の使い方は「最初の口調に戻す」で入る既定の設定に書いてあります。") }
            Section {
                Stepper("最大 \(model.maxReplyTokens) トークン", value: $model.maxReplyTokens, in: 40...512, step: 20)
            } header: { Text("返事の長さ") }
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
                        .font(.caption).foregroundStyle(.orange)
                }
            } header: { Text("サンプリング") }
              footer: { Text("推奨設定は 温度 0.7・top_p 0.8・top_k 20・min_p 0.05・繰り返しペナルティ 1.10・対象 128。温度を 0 にすると毎回同じ返事になります。変えた設定は次の返事から使います。") }
        }
        .navigationTitle("設定")
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double, format: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: format, value.wrappedValue)).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: step)
        }
    }
}
