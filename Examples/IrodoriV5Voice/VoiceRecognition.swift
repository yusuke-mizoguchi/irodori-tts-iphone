// Speech recognition tab for the v5 voice app.
// Adapted from Examples/Shared/SampleRecognition.swift and RecognitionPanel.swift
// so that ReazonSpeech (speech.cpp) can feed text to the Irodori v5 synthesizer.
#if os(iOS)
import AVFoundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import IrodoriSpeechCpp

private struct RecognitionMessage: LocalizedError {
    let text: String
    var errorDescription: String? { text }
}

@MainActor
final class VoiceRecognizer: ObservableObject {
    @Published private(set) var installed = false
    @Published private(set) var busy = false
    @Published private(set) var recording = false
    @Published private(set) var recordingSeconds = 0.0
    @Published private(set) var downloadFraction: Double?
    @Published private(set) var status = ""
    @Published private(set) var failed = false
    @Published private(set) var text = ""
    @Published private(set) var detail: String?
    @Published var decoding = RecognitionDecoding(rawValue: UserDefaults.standard.string(forKey: "v5voice.decoding") ?? "beam") ?? .beam {
        didSet { UserDefaults.standard.set(decoding.rawValue, forKey: "v5voice.decoding") }
    }

    private let engine = SpeechRecognitionEngine(preferGpuGreedy: UIDevice.current.userInterfaceIdiom == .phone)
    private let modelFile: URL
    private let recordingFile: URL
    private var loaded = false
    private var recorder: AVAudioRecorder?
    private var timer: Timer?

    init(support: URL) {
        let root = support.appendingPathComponent("IrodoriV5Voice", isDirectory: true)
        modelFile = root.appendingPathComponent("Models/reazonspeech-q4/\(ReazonSpeechModel.fileName)")
        recordingFile = root.appendingPathComponent("Recognition/recording.wav")
        refresh()
        status = installed ? "録音して話しかけてください。" : "まず音声認識モデルをダウンロードしてください。"
    }

    func refresh() { installed = (try? ReazonSpeechModel.validate(modelFile)) != nil }

    private func run(_ body: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true; failed = false
        Task { @MainActor in
            defer { self.busy = false }
            do { try await body() } catch {
                self.failed = true
                self.status = error.localizedDescription
            }
        }
    }

    func download(importing source: URL? = nil) {
        run {
            let target = self.modelFile
            self.status = source == nil ? "ReazonSpeech Q4_K を取得しています…" : "Q4_K をコピーして検証しています…"
            self.downloadFraction = 0
            defer { self.downloadFraction = nil }
            if let source {
                let allowed = source.startAccessingSecurityScopedResource()
                defer { if allowed { source.stopAccessingSecurityScopedResource() } }
                try await Task.detached { try ReazonSpeechModel.importFile(source, to: target) }.value
            } else {
                try await ReazonSpeechModel.download(to: target) { count in
                    Task { @MainActor in self.downloadFraction = Double(count) / Double(ReazonSpeechModel.bytes) }
                }
            }
            self.refresh()
            self.status = "取得と検証が終わりました。録音して話しかけてください。"
        }
    }

    func deleteModel() {
        run {
            await self.engine.release(); self.loaded = false
            if FileManager.default.fileExists(atPath: self.modelFile.path) {
                try FileManager.default.removeItem(at: self.modelFile)
            }
            self.refresh(); self.status = "音声認識モデルを削除しました。"
        }
    }

    func releaseModel() {
        run {
            await self.engine.release(); self.loaded = false
            self.status = "音声認識モデルをメモリから外しました。"
        }
    }

    func startRecording() {
        run {
            guard self.installed else { throw RecognitionMessage(text: "まず音声認識モデルをダウンロードしてください。") }
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                throw RecognitionMessage(text: "マイクが許可されていません。設定アプリで許可できます。")
            }
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
            try FileManager.default.createDirectory(at: self.recordingFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            let recorder = try AVAudioRecorder(url: self.recordingFile, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false])
            guard recorder.record(forDuration: 60) else {
                try? session.setActive(false)
                throw RecognitionMessage(text: "録音を始められませんでした。")
            }
            self.recorder = recorder
            self.recordingSeconds = 0; self.recording = true
            self.status = "録音中。話し終えたら「止めて認識」を押してください。"
            let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let recorder = self.recorder else { return }
                    self.recordingSeconds = recorder.currentTime
                    if recorder.currentTime >= 60 || !recorder.isRecording { self.finishRecording() }
                }
            }
            self.timer = timer; RunLoop.main.add(timer, forMode: .common)
        }
    }

    func finishRecording(recognize: Bool = true) {
        guard let recorder else { return }
        timer?.invalidate(); timer = nil
        recorder.stop(); self.recorder = nil; recording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        if recognize { transcribe(recordingFile) } else { status = "録音を破棄しました。" }
    }

    func transcribe(_ file: URL, imported: Bool = false) {
        let decoding = decoding
        run {
            guard self.installed else { throw RecognitionMessage(text: "まず音声認識モデルをダウンロードしてください。") }
            var input = file
            if imported {
                let allowed = file.startAccessingSecurityScopedResource()
                defer { if allowed { file.stopAccessingSecurityScopedResource() } }
                let copy = self.recordingFile.deletingLastPathComponent().appendingPathComponent("input.\(file.pathExtension)")
                try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: copy)
                try FileManager.default.copyItem(at: file, to: copy)
                input = copy
            }
            var loadMilliseconds = 0.0
            if !self.loaded {
                self.status = "音声認識モデルを読み込んでいます…"
                loadMilliseconds = try await self.engine.prepare(modelFile: self.modelFile)
                self.loaded = true
            }
            self.status = "\(decoding.rawValue) で認識しています…"
            let result = try await self.engine.transcribe(input, decoding: decoding)
            self.text = result.text
            self.detail = String(format: "音声 %.2f 秒 · 認識 %.0f ms · RTF %.3f · 読み込み %@",
                                 result.audioSeconds, result.inferenceMilliseconds, result.rtf,
                                 loadMilliseconds == 0 ? "なし（再利用）" : String(format: "%.0f ms", loadMilliseconds))
            self.status = result.text.isEmpty ? "発話を認識できませんでした。" : "認識できました。"
        }
    }
}

struct RecognitionTab: View {
    @ObservedObject var recognizer: VoiceRecognizer
    let synthesisBusy: Bool
    let send: (String, Bool) -> Void
    @State private var importing = false
    @State private var importingModel = false
    @State private var deleting = false

    var body: some View {
        Form {
            Section {
                Label(recognizer.installed ? "取得済み · 約357 MB" : "未取得 · 約357 MB",
                      systemImage: recognizer.installed ? "checkmark.circle" : "arrow.down.circle")
                if !recognizer.installed {
                    Button("音声認識モデルをダウンロード") { recognizer.download() }
                        .disabled(recognizer.busy)
                }
                if let fraction = recognizer.downloadFraction { ProgressView(value: fraction) }
                DisclosureGroup("モデル管理") {
                    Button("Q4_K GGUF を取り込む") { importingModel = true; importing = true }
                        .disabled(recognizer.busy || recognizer.recording)
                    Button("メモリから外す", action: recognizer.releaseModel)
                        .disabled(recognizer.busy || recognizer.recording)
                    Button("モデルを削除", role: .destructive) { deleting = true }
                        .disabled(recognizer.busy || recognizer.recording || !recognizer.installed)
                }
            } header: { Text("ReazonSpeech NeMo v2 · Q4_K") }
              footer: { Text("取得は Wi-Fi で行い、サイズと SHA-256 を検証します。認識は端末内で行います。") }

            Section {
                Picker("認識方式", selection: $recognizer.decoding) {
                    ForEach(RecognitionDecoding.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(recognizer.busy || recognizer.recording)
                Button {
                    if recognizer.recording { recognizer.finishRecording() } else { recognizer.startRecording() }
                } label: {
                    Label(recognizer.recording ? "止めて認識" : "録音して認識",
                          systemImage: recognizer.recording ? "stop.circle.fill" : "mic.fill")
                }
                .tint(recognizer.recording ? .red : .accentColor)
                .disabled(!recognizer.recording && (recognizer.busy || !recognizer.installed))
                if recognizer.recording {
                    Text(String(format: "録音中 %.1f / 60 秒", recognizer.recordingSeconds))
                        .monospacedDigit().foregroundStyle(.red)
                    Button("録音を破棄", role: .destructive) { recognizer.finishRecording(recognize: false) }
                }
                Button { importingModel = false; importing = true } label: {
                    Label("音声ファイルを認識", systemImage: "waveform.badge.plus")
                }
                .disabled(recognizer.busy || recognizer.recording || !recognizer.installed)
            } header: { Text("音声入力") }
              footer: { Text("録音を止めてから認識します（最大60秒）。") }

            Section {
                HStack {
                    if recognizer.busy { ProgressView() }
                    Text(recognizer.status).font(.callout)
                        .foregroundStyle(recognizer.failed ? Color.red : Color.secondary)
                }
            }

            if !recognizer.text.isEmpty {
                Section("認識結果") {
                    Text(recognizer.text).textSelection(.enabled)
                    if let detail = recognizer.detail {
                        Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Button {
                        send(recognizer.text, true)
                    } label: {
                        Label("v5 の声で読み上げる", systemImage: "play.circle.fill")
                    }
                    .disabled(synthesisBusy || recognizer.busy || recognizer.recording)
                    Button("合成の欄に入れるだけ") { send(recognizer.text, false) }
                        .disabled(recognizer.busy || recognizer.recording)
                    Button("コピー") { UIPasteboard.general.string = recognizer.text }
                }
            }
        }
        .navigationTitle("音声認識")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $importing, allowedContentTypes: importingModel ? [.data] : [.audio]) { result in
            guard case let .success(url) = result else { return }
            if importingModel { recognizer.download(importing: url) } else { recognizer.transcribe(url, imported: true) }
        }
        .confirmationDialog("音声認識モデルを削除しますか？", isPresented: $deleting, titleVisibility: .visible) {
            Button("モデルを削除", role: .destructive, action: recognizer.deleteModel)
        }
    }
}
#endif
