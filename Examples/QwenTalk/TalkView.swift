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
        .onAppear { if !model.ready { page = 1 } }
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
                row("Qwen4 35B-A3B JA-NoZhLeak", "約32.0 GB · 返事を考えます", installed: model.qwenInstalled, action: model.downloadQwen)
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
              footer: { Text("Wi-Fi で、充電しながら取得してください。取得中は画面が消えないようにします。途中で止めても、もう一度押すと続きから再開します。どれも SHA-256 で確かめます。") }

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
                    Button("Qwen4 のモデルを削除", role: .destructive) { confirmRemove = true }
                        .disabled(model.busy || model.downloading)
                }
            }
        }
        .navigationTitle("準備")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio]) { result in
            if case let .success(url) = result { model.importReference(url) }
        }
        .confirmationDialog("Qwen4 のモデル（約32 GB）を削除しますか？", isPresented: $confirmRemove, titleVisibility: .visible) {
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
                Stepper("最大 \(model.maxReplyTokens) トークン", value: $model.maxReplyTokens, in: 40...512, step: 20)
            } header: { Text("返事の長さ") }
              footer: { Text("サンプリングは推奨設定（温度 0.7・top_p 0.8・top_k 20・min_p 0.05）で固定しています。") }
        }
        .navigationTitle("設定")
    }
}
