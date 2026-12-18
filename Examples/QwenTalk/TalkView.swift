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
                .tabItem { Label("声とモデル", systemImage: "waveform") }.tag(1)
            NavigationStack { SettingsView(model: model) }
                .tabItem { Label("設定", systemImage: "slider.horizontal.3") }.tag(2)
        }
        .toolbarBackground(Theme.dock, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        .overlay(alignment: .bottom) { ToastView(text: model.toast).padding(.bottom, 96) }
        .onAppear {
            if model.ready { model.warmUp() } else { page = model.voiceInstalled && model.recognitionInstalled ? 2 : 1 }
        }
    }
}

/// Short confirmation that slides up from the bottom and disappears on its own.
private struct ToastView: View {
    let text: String?

    var body: some View {
        ZStack {
            if let text {
                Label(text, systemImage: "checkmark.circle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(Theme.panel2, in: Capsule())
                    .overlay(Capsule().stroke(Theme.line))
                    .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3), value: text)
        .allowsHitTesting(false)
    }
}

/// Step indicator shown while the models load: brain, ear, voice.
private struct WarmUpBanner: View {
    let stage: Int

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).tint(Theme.amber)
            Text("準備しています（頭 → 耳 → 声）").font(.caption)
            Spacer()
            HStack(spacing: 4) {
                ForEach(0..<3) { index in
                    Circle().fill(index <= stage ? Theme.amber : Theme.amber.opacity(0.25)).frame(width: 8, height: 8)
                }
            }
        }
        .foregroundStyle(Color(red: 0.95, green: 0.83, blue: 0.54))
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(Color(red: 0.16, green: 0.14, blue: 0.07), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(red: 0.35, green: 0.29, blue: 0.11)))
    }
}

// MARK: - Conversation

private struct ConversationView: View {
    @ObservedObject var model: TalkModel
    @State private var typed = ""
    @State private var detailsOpen = false
    @State private var statusSheet = false
    @AppStorage("talk.metricsVisible") private var metricsVisible = true

    var body: some View {
        VStack(spacing: 0) {
            navigationBar
            if let stage = model.warmStage {
                WarmUpBanner(stage: stage).padding(.horizontal, 14).padding(.bottom, 8)
            }
            statusPills
            if metricsVisible { metrics }
            chat
            if model.failed { errorBar }
            dock
        }
        .background(Theme.background.ignoresSafeArea())
        .foregroundStyle(Theme.text)
        .sheet(isPresented: $statusSheet) { StatusSheet(model: model).presentationDetents([.medium]) }
    }

    // Navigation bar: avatar, character, voice and a context menu.
    private var navigationBar: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(LinearGradient(colors: [Theme.deepBlue, Theme.blue], startPoint: .topLeading, endPoint: .bottomTrailing))
                Text(String(model.characterName.prefix(1))).font(.system(size: 16, weight: .heavy))
            }
            .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.characterName).font(.system(size: 17, weight: .bold))
                Text("\(model.selectedReferenceName)の声で話します").font(.caption2).foregroundStyle(Theme.sub).lineLimit(1)
            }
            Spacer()
            Menu {
                Button("はじめから", systemImage: "arrow.counterclockwise", action: model.resetConversation)
                    .disabled(model.recording)
                Button(metricsVisible ? "速さの表示を隠す" : "速さの表示を出す", systemImage: "gauge.with.dots.needle.33percent") {
                    withAnimation { metricsVisible.toggle() }
                }
                Button("モデルの状態", systemImage: "info.circle") { statusSheet = true }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .bold))
                    .frame(width: 36, height: 36)
                    .background(Theme.panel2, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line))
                    .foregroundStyle(Theme.sub)
            }
        }
        .padding(.horizontal, 14).padding(.top, 6).padding(.bottom, 8)
    }

    // Status indicators: brain, voice, ear. Tap for details.
    private var statusPills: some View {
        HStack(spacing: 6) {
            pill(model.brain == .claude ? "Claude" : "Qwen4", brainColor)
            pill(model.activeVoiceModel?.short ?? "声なし", voiceColor)
            pill("ReazonSpeech", earColor)
        }
        .padding(.horizontal, 14).padding(.bottom, 8)
        .contentShape(Rectangle())
        .onTapGesture { statusSheet = true }
    }

    private var brainColor: Color {
        !model.brainAvailable ? Theme.gray : (model.brainLoaded && model.warmedUp ? Theme.blue : Theme.amber)
    }
    private var voiceColor: Color { !model.voiceInstalled ? Theme.gray : (model.warmedUp ? Theme.green : Theme.amber) }
    private var earColor: Color { !model.recognitionInstalled ? Theme.gray : (model.recognizerReady ? Theme.green : Theme.amber) }

    private func pill(_ text: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).lineLimit(1)
        }
        .font(.system(size: 11.5))
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(Theme.panel, in: Capsule())
        .overlay(Capsule().stroke(Theme.line))
    }

    // KPI cards and the breakdown bar with an accordion for the details.
    private var metrics: some View {
        let m = model.metrics
        return VStack(spacing: 6) {
            HStack(spacing: 6) {
                kpi("声が出るまで", m?.total.map { String(format: "%.2f", $0) }, unit: "秒", main: true)
                kpi("1文目まで", m?.firstPiece.map { String(format: "%.2f", $0) }, unit: "秒")
                kpi("声の RTF", m?.rtf.map { String(format: "%.2f", $0) }, unit: "")
            }
            if let m, let total = m.total, total > 0 {
                BreakdownBar(metrics: m, total: total).frame(height: 6)
                DisclosureGroup(isExpanded: $detailsOpen) {
                    VStack(alignment: .leading, spacing: 4) {
                        detail("聞き取り", m.hearing, Theme.violet)
                        detail("返事の1文目まで", m.firstPiece, Theme.blue)
                        detail("声の1文目", m.firstVoice, Theme.coral)
                        detail("その他", m.other, Theme.gray)
                        HStack {
                            Text(m.tokensPerSecond > 0 ? String(format: "返事 %.0f tok/s", m.tokensPerSecond) : "返事 —")
                            Spacer()
                            if let draft = m.draft { Text("先読み \(draft.kept)/\(draft.drafted)") }
                            else { Text(String(format: "文の間 %.0f ms", m.gapSeconds * 1000)) }
                        }
                        .padding(.top, 2)
                    }
                    .font(.system(size: 11.5)).monospacedDigit()
                    .padding(.top, 4)
                } label: {
                    Text(String(format: "聞き取り %@ · 1文目 %@ · 声 %@ · その他 %@",
                                short(m.hearing), short(m.firstPiece), short(m.firstVoice), short(m.other)))
                        .font(.system(size: 11)).foregroundStyle(Theme.sub).monospacedDigit().lineLimit(1)
                }
                .tint(Theme.sub)
            }
        }
        .padding(.horizontal, 14).padding(.bottom, 6)
    }

    private func short(_ value: Double?) -> String { value.map { String(format: "%.2f", $0) } ?? "—" }

    private func kpi(_ title: String, _ value: String?, unit: String, main: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 10.5)).foregroundStyle(Theme.sub).lineLimit(1).minimumScaleFactor(0.8)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value ?? "—").font(.system(size: main ? 22 : 19, weight: .heavy)).monospacedDigit()
                    .foregroundStyle(main && value != nil ? Theme.blue : Theme.text)
                if value != nil, !unit.isEmpty { Text(unit).font(.system(size: 11)).foregroundStyle(Theme.sub) }
            }
            .lineLimit(1).minimumScaleFactor(0.7)
        }
        // Equal widths: a layout priority here squeezed the other two cards into a narrow column.
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.line))
    }

    private func detail(_ title: String, _ value: Double?, _ color: Color) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(title).foregroundStyle(Theme.sub)
            Spacer()
            Text(value.map { String(format: "%.2f 秒", $0) } ?? "—")
        }
    }

    private var chat: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if model.lines.isEmpty {
                    emptyState.padding(.top, 40)
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(model.lines) { line in
                            bubble(line).id(line.id)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 6)
                }
            }
            .onChange(of: model.lines.last?.text) { _, _ in
                if let last = model.lines.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    // Empty state: what to do first.
    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "bubble.left.and.text.bubble.right")
                .font(.system(size: 38)).foregroundStyle(Theme.blue.opacity(0.8))
            Text("まだ話していません").font(.headline)
            Text(model.ready ? "下のボタンを押して話しかけるか、文字で送ってみてね。"
                             : "「声とモデル」と「設定」で準備をそろえると話せます。")
                .font(.footnote).foregroundStyle(Theme.sub).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 40)
    }

    private func bubble(_ line: TalkLine) -> some View {
        let user = line.speaker == .user
        let shape = UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: user ? 18 : 4,
                                           bottomTrailingRadius: user ? 4 : 18, topTrailingRadius: 18)
        return VStack(alignment: user ? .trailing : .leading, spacing: 3) {
            Group {
                if line.text.isEmpty {
                    TypingDots().padding(.horizontal, 14).padding(.vertical, 13)
                } else {
                    Text(line.text).font(.system(size: 15))
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .textSelection(.enabled)
                }
            }
            .background(user ? Theme.userBubble : Theme.panel2, in: shape)
            .overlay { if !user { shape.stroke(Theme.line) } }
            if let note = line.note {
                Text(note).font(.system(size: 10.5)).foregroundStyle(Theme.sub).monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity, alignment: user ? .trailing : .leading)
        .padding(user ? .leading : .trailing, 48)
    }

    // Snackbar for errors, with a retry when the models are not ready yet.
    private var errorBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.red)
            Text(model.status).font(.footnote).lineLimit(3)
            Spacer()
            if !model.warmedUp && model.ready {
                Button("再試行", action: model.warmUp).font(.footnote.weight(.bold)).foregroundStyle(Theme.blue)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Color(red: 0.2, green: 0.09, blue: 0.13), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.red.opacity(0.4)))
        .padding(.horizontal, 14).padding(.bottom, 6)
    }

    private var dock: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                if model.busy || model.thinking {
                    ProgressView().controlSize(.small)
                } else {
                    Circle().fill(Theme.blue).frame(width: 8, height: 8).shadow(color: Theme.blue.opacity(0.5), radius: 4)
                }
                Text(model.failed ? "うまくいかなかったよ" : model.status).font(.footnote).foregroundStyle(Theme.sub).lineLimit(2)
                Spacer()
                if let memory = model.memoryMiB {
                    Text(String(format: "メモリ %.0f MiB", memory)).font(.caption2).foregroundStyle(Theme.sub).monospacedDigit()
                }
            }
            HStack(spacing: 8) {
                TextField("", text: $typed, prompt: Text("文字で話しかける").foregroundStyle(Theme.sub))
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Theme.panel, in: Capsule())
                    .overlay(Capsule().stroke(Theme.line))
                    .submitLabel(.send)
                    .onSubmit { model.send(text: typed); typed = "" }
                Button {
                    model.send(text: typed); typed = ""
                } label: {
                    Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold))
                        .frame(width: 40, height: 40)
                        .background(typed.isEmpty ? Theme.panel2 : Theme.blue, in: Circle())
                        .overlay(Circle().stroke(Theme.line))
                        .foregroundStyle(typed.isEmpty ? Theme.sub : .white)
                }
                .disabled(!model.ready || model.busy || typed.isEmpty)
                .accessibilityLabel("送る")
            }
            Button(action: model.toggleRecording) {
                HStack(spacing: 10) {
                    Image(systemName: model.recording ? "stop.fill" : (model.busy ? "hand.raised.fill" : "mic.fill"))
                    Text(micTitle).monospacedDigit()
                }
                .font(.system(size: 17, weight: .heavy))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity).frame(height: 56)
                .background(micBackground, in: Capsule())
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

/// Skeleton for a reply that has not started yet.
private struct TypingDots: View {
    @State private var phase = 0.0

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3) { index in
                Circle().fill(Theme.sub).frame(width: 7, height: 7)
                    .opacity(0.35 + 0.65 * max(0, sin(phase - Double(index) * 0.8)))
            }
        }
        .onAppear { withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) { phase = .pi * 2 } }
    }
}

private struct BreakdownBar: View {
    let metrics: TurnMetrics
    let total: Double

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                    Rectangle().fill(part.1).frame(width: max(0, geometry.size.width * min(1, part.0 / total)))
                }
                Spacer(minLength: 0)
            }
        }
        .background(Theme.panel)
        .clipShape(Capsule())
    }

    private var parts: [(Double, Color)] {
        [(metrics.hearing ?? 0, Theme.violet), (metrics.firstPiece ?? 0, Theme.blue),
         (metrics.firstVoice ?? 0, Theme.coral), (metrics.other ?? 0, Theme.gray)]
    }
}

/// Bottom sheet with what each part is running on.
private struct StatusSheet: View {
    @ObservedObject var model: TalkModel

    var body: some View {
        NavigationStack {
            List {
                row("頭（返事）", model.brainLabel, model.brainAvailable ? (model.warmedUp ? "準備済み" : "準備中") : "未設定")
                row("声", model.activeVoiceModel.map { "Irodori v5 \($0.label)" } ?? "なし",
                    model.voiceInstalled ? (model.warmedUp ? "準備済み" : "準備中") : "未取得")
                row("耳（音声認識）", "ReazonSpeech Q4_K", model.recognitionInstalled ? (model.recognizerReady ? "準備済み" : "準備中") : "未取得")
                row("参照音声", model.selectedReferenceName, "")
                if let memory = model.memoryMiB { row("メモリ", String(format: "%.0f MiB", memory), "") }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("モデルの状態")
            .navigationBarTitleDisplayMode(.inline)
        }
        .preferredColorScheme(.dark)
    }

    private func row(_ title: String, _ value: String, _ state: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundStyle(Theme.sub)
                Text(value)
            }
            Spacer()
            if !state.isEmpty { Text(state).font(.caption).foregroundStyle(state == "準備済み" ? Theme.green : Theme.amber) }
        }
        .listRowBackground(Theme.panel)
    }
}

// MARK: - Voice and models

private struct SetupView: View {
    @ObservedObject var model: TalkModel
    @State private var importing = false
    @State private var confirmRemove = false
    @State private var renaming: IrodoriV5Reference?
    @State private var deleting: IrodoriV5Reference?
    @State private var newName = ""

    private func badge(_ installed: Bool) -> some View {
        Text(installed ? "取得済み" : "未取得")
            .font(.system(size: 10.5))
            .foregroundStyle(installed ? Theme.green : Theme.sub)
            .padding(.horizontal, 7).padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke((installed ? Theme.green : Theme.sub).opacity(0.5)))
    }

    private func modelRow(_ title: String, _ detail: String, installed: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) { Text(title); badge(installed) }
                Text(detail).font(.caption).foregroundStyle(Theme.sub)
            }
            Spacer()
            if !installed {
                Button("取得", action: action).buttonStyle(.bordered).disabled(model.downloading || model.busy)
            }
        }
    }

    var body: some View {
        Form {
            if let stage = model.warmStage {
                Section { WarmUpBanner(stage: stage) }.listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            }
            Section {
                Picker("声のモデル", selection: $model.voiceModel) {
                    ForEach(VoiceModel.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(model.busy)
                modelRow("Irodori v5 PDD2", model.mfInstalled ? "取得 約940 MB（MF と共通のファイルを使い回します）" : "取得 約1.46 GB",
                         installed: model.pdd2Installed, action: model.downloadPDD2)
                modelRow("Irodori v5 Small MF INT8", "約1.5 GB", installed: model.mfInstalled, action: model.downloadVoice)
                if let text = model.downloadText {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(text).font(.callout).monospacedDigit()
                        if let fraction = model.downloadFraction { ProgressView(value: fraction).tint(Theme.blue) }
                        Button("止める", role: .destructive, action: model.cancelDownload)
                    }
                }
                if model.voiceModel == .pdd2 && !model.pdd2Installed && model.mfInstalled {
                    Text("PDD2 を取得するまでは Small MF INT8 で話します。").font(.caption).foregroundStyle(Theme.amber)
                }
            } header: { Text("声のモデル") }
              footer: { Text("PDD2 は DeNA の2ステップ版で、Small MF より速く声を作ります。どちらも残るので、切り替えて聴き比べられます。Wi-Fi で、充電しながら取得してください。") }
              .listRowBackground(Theme.panel)

            Section {
                Picker("Qwen4 のモデル", selection: $model.variant) {
                    ForEach(QwenVariant.allCases) { variant in
                        Text(variant.label + (model.installedVariants.contains(variant) ? " ✓" : "")).tag(variant)
                    }
                }
                .disabled(model.downloading || model.busy)
                modelRow("Qwen4 35B-A3B \(model.variant.label)",
                         model.qwenInstalled
                            ? String(format: "約%.1f GB · オフラインで返事を考えます", Double(model.variant.totalBytes) / 1e9)
                            : String(format: "取得 約%.1f GB · Claude だけで使うなら不要", Double(model.qwenDownloadBytes) / 1e9),
                         installed: model.qwenInstalled, action: model.downloadQwen)
                modelRow("ReazonSpeech Q4_K", "約357 MB · 声を文字にします", installed: model.recognitionInstalled, action: model.downloadRecognition)
                if model.qwenInstalled {
                    Button("選んでいる Qwen4 のモデルを削除", role: .destructive) { confirmRemove = true }
                        .disabled(model.busy || model.downloading)
                }
            } header: { Text("そのほかのモデル") }
              footer: { Text("2つの Qwen4 モデルは2つ目のファイル（約11.5 GB）が共通です。途中で止めても、もう一度押すと続きから再開します。どれも SHA-256 で確かめます。") }
              .listRowBackground(Theme.panel)

            Section {
                referenceRow(nil)
                ForEach(model.references) { item in
                    referenceRow(item)
                        .swipeActions { Button("削除", role: .destructive) { deleting = item } }
                }
                Button { importing = true } label: { Label("WAV を取り込む", systemImage: "plus") }
                    .disabled(!model.voiceInstalled || model.busy)
            } header: { Text("参照音声") }
              footer: { Text("押すとその声を使います。⋯ から名前の変更と削除ができます（名前を変えても声のファイルはそのまま）。使用許可のある声だけを使ってください。30秒を超える音声は先頭30秒を使います。") }
              .listRowBackground(Theme.panel)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .navigationTitle("声とモデル")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio]) { result in
            if case let .success(url) = result { model.importReference(url) }
        }
        .confirmationDialog("\(model.variant.label) を削除しますか？（もう一方のモデルが使う共通ファイルは残します）", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("削除", role: .destructive, action: model.removeQwen)
        }
        .confirmationDialog(deleting.map { "「\(model.displayName($0))」を削除しますか？" } ?? "",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("削除", role: .destructive) {
                if let item = deleting { model.removeReference(item) }
                deleting = nil
            }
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
                Menu {
                    Button("名前を変える", systemImage: "pencil") { newName = model.displayName(item); renaming = item }
                    Button("削除", systemImage: "trash", role: .destructive) { deleting = item }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 30, height: 30)
                }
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
    @State private var showKey = false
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
                    HStack {
                        Group {
                            if showKey { TextField("API キー（sk-ant-…）", text: $keyText) }
                            else { SecureField("API キー（sk-ant-…）", text: $keyText) }
                        }
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button { showKey.toggle() } label: {
                            Image(systemName: showKey ? "eye.slash" : "eye").foregroundStyle(Theme.sub)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(showKey ? "キーを隠す" : "キーを表示")
                    }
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
            } header: { Text("キャラクター") }
              footer: { Text("丸を押すとそのキャラクターに切り替わります（会話ははじめからになります）。行を押すと開いて中身を編集します。短いほど返事が早くなります。") }
              .listRowBackground(Theme.panel)

            Section {
                Toggle("声の調子の目印を使う", isOn: $model.useVoiceMarkers)
                Toggle("最初の一言を読点で早く出す", isOn: $model.earlyFirstPiece)
                VStack(alignment: .leading, spacing: 4) {
                    Text("話し方の指定（任意）").font(.caption).foregroundStyle(Theme.sub)
                    TextField("例：落ち着いた声で、少しゆっくり", text: $model.voiceStyle)
                }
                Text(VoiceMarkers.tones.map { "【\($0.marker)】" }.joined() + " " + VoiceMarkers.events.map { "【\($0.marker)】" }.joined())
                    .font(.caption).foregroundStyle(Theme.sub)
            } header: { Text("声の出し方") }
              footer: { Text("返事に目印を書くよう自動で頼み、Irodori v5 の英語の調子タグに置き換えます（画面には出しません）。Qwen4 には親密な場面用の目印も渡します。オフにすると目印は読まずに消すだけになります。声は15〜28文字ずつのまとまりで作ります。15文字に満たない文は次の文とつなげ、28文字を超える文は読点で分けます。") }
              .listRowBackground(Theme.panel)

            Section {
                Stepper("返事の長さ 最大 \(model.maxReplyTokens) トークン", value: $model.maxReplyTokens, in: 40...512, step: 20)
                NavigationLink("Qwen4 のサンプリング・先読み") { SamplingView(model: model) }
            } header: { Text("くわしい設定") }
              footer: { Text("サンプリングと先読みは Qwen4 のときだけ使います。") }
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
                Toggle("先読み生成（MTP・試験中）", isOn: $model.speculative)
                if model.samplingNeedsCutoff {
                    Text("JA-NoZhLeak は top_k 40 以下か min_p 0.01 以上が必要なので、min_p を 0.01 にして使います。")
                        .font(.caption).foregroundStyle(Theme.amber)
                }
            } footer: { Text("先読み生成は今のところ遅くなるので、オフをおすすめします。推奨設定は 温度 0.7・top_p 0.8・top_k 20・min_p 0.05・繰り返しペナルティ 1.10・対象 128。温度を 0 にすると毎回同じ返事になります。変えた設定は次の返事から使います。") }
              .listRowBackground(Theme.panel)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .navigationTitle("Qwen4 の設定")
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
