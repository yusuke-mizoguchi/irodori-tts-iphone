// Voice conversation: ReazonSpeech (speech.cpp) -> Qwen4 (llama.cpp) or Claude Haiku 5.5 -> Irodori v5 (Core ML).
// Replies stream sentence by sentence into the synthesizer so speech starts before the reply ends.
import AVFoundation
import Foundation
import SwiftUI
import UIKit
import IrodoriSpeechCpp
import IrodoriTTSV5
import PocketQwen

struct TalkLine: Identifiable {
    enum Speaker { case user, assistant }
    let id = UUID()
    let speaker: Speaker
    var text: String
    var note: String?
}

/// Which Irodori v5 model makes the voice.
enum VoiceModel: String, CaseIterable, Identifiable {
    case mf, pdd2
    var id: String { rawValue }
    var label: String { self == .mf ? "Small MF INT8" : "PDD2（速い）" }
    var short: String { self == .mf ? "Irodori MF" : "Irodori PDD2" }
}

/// Timing of the latest turn, for the breakdown card.
struct TurnMetrics {
    var brain: ReplyBrain
    /// Speech recognition time (nil for typed input).
    var hearing: Double?
    /// From sending the conversation to the first whole piece of the reply.
    var firstPiece: Double?
    /// Synthesis time of the first piece.
    var firstVoice: Double?
    /// From the end of speaking (or pressing send) to the first sound.
    var total: Double?
    /// Synthesis time / audio length over the whole reply.
    var rtf: Double?
    var tokensPerSecond: Double = 0
    /// Silence between pieces while the next one was still being made.
    var gapSeconds: Double = 0
    var draft: (kept: Int, drafted: Int)?
    var draftNote: String?

    /// Time in the total that is none of the three named parts (session setup, queueing).
    var other: Double? {
        guard let total else { return nil }
        return max(0, total - (hearing ?? 0) - (firstPiece ?? 0) - (firstVoice ?? 0))
    }
}

/// A saved character (system prompt). Five slots; an empty text means the slot is unused.
struct PromptPreset: Codable, Identifiable, Equatable {
    var id: Int
    var name: String
    var text: String
    var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// Per-turn timing written from the text callback and the synthesizer task (main actor only).
private final class TurnTiming: @unchecked Sendable {
    var firstPiece: Double?
    var synthesis = 0.0
    var audio = 0.0
    var firstSynthesis: Double?
}

private struct TalkMessage: LocalizedError {
    let text: String
    var errorDescription: String? { text }
}

@MainActor
final class TalkModel: ObservableObject {
    // Setup state
    @Published private(set) var qwenInstalled = false
    @Published private(set) var installedVariants = Set<QwenVariant>()
    @Published private(set) var voiceInstalled = false
    @Published private(set) var mfInstalled = false
    @Published private(set) var pdd2Installed = false
    /// The model the user picked; PDD2 falls back to Small MF until it is downloaded.
    @Published var voiceModel: VoiceModel {
        didSet {
            UserDefaults.standard.set(voiceModel.rawValue, forKey: "talk.voiceModel")
            if oldValue != voiceModel { replaceVoiceEngineIfNeeded() }
        }
    }
    /// Warm-up step for the banner: 0 brain, 1 ear, 2 voice; nil when idle.
    @Published private(set) var warmStage: Int?
    /// Short confirmation at the bottom of the screen.
    @Published private(set) var toast: String?
    private var toastTask: Task<Void, Never>?
    @Published private(set) var recognitionInstalled = false
    @Published private(set) var references: [IrodoriV5Reference] = []
    @Published var selectedReferenceID: UUID? {
        didSet {
            UserDefaults.standard.set(selectedReferenceID?.uuidString, forKey: "talk.reference")
            if oldValue != selectedReferenceID { warmedUp = false; warmUp() }
        }
    }
    @Published private(set) var warmedUp = false
    @Published private(set) var downloadText: String?
    @Published private(set) var downloadFraction: Double?

    // Conversation state
    @Published private(set) var lines: [TalkLine] = []
    @Published private(set) var recording = false
    @Published private(set) var recordingSeconds = 0.0
    @Published private(set) var thinking = false
    @Published private(set) var speaking = false
    @Published private(set) var busy = false
    @Published private(set) var status = ""
    @Published private(set) var failed = false
    @Published private(set) var memoryMiB: Double?
    @Published private(set) var metrics: TurnMetrics?
    @Published private(set) var recognizerReady = false
    @Published private(set) var brainLoaded = false

    // Claude
    @Published var brain: ReplyBrain {
        didSet {
            UserDefaults.standard.set(brain.rawValue, forKey: "talk.brain")
            guard oldValue != brain else { return }
            warmedUp = false
            if brain == .claude {
                // Qwen4 holds about 5 GB; free it while Claude writes the replies.
                let old = qwen; qwen = nil; brainLoaded = false
                Task { await old?.release() }
            }
            refresh()
            warmUp()
        }
    }
    @Published private(set) var apiKeyTail: String?
    @Published private(set) var apiTestText: String?
    @Published private(set) var apiTestFailed = false

    /// Saved characters; `systemPrompt` always holds the active one's text.
    @Published private(set) var presets: [PromptPreset]
    @Published private(set) var activePreset: Int

    /// Display names for reference voices, by id. The files keep their original names.
    @Published private(set) var referenceNames: [String: String]

    // Settings
    @Published var systemPrompt: String { didSet { UserDefaults.standard.set(systemPrompt, forKey: "talk.systemPrompt") } }
    @Published var voiceStyle: String { didSet { UserDefaults.standard.set(voiceStyle, forKey: "talk.voiceStyle") } }
    @Published var maxReplyTokens: Int { didSet { UserDefaults.standard.set(maxReplyTokens, forKey: "talk.maxTokens") } }
    /// When off, voice markers are still hidden but no v5 tags are sent.
    @Published var useVoiceMarkers: Bool { didSet { UserDefaults.standard.set(useVoiceMarkers, forKey: "talk.voiceMarkers") } }
    /// Experimental MTP speculative decoding in Qwen4. Switching reloads the model on the next reply.
    @Published var speculative: Bool {
        didSet {
            UserDefaults.standard.set(speculative, forKey: "talk.speculative")
            if oldValue != speculative { warmedUp = false }
        }
    }
    /// Speak the first piece at a comma (faster start, but a short piece can sound flat).
    @Published var earlyFirstPiece: Bool { didSet { UserDefaults.standard.set(earlyFirstPiece, forKey: "talk.earlyFirstPiece") } }
    @Published var variant: QwenVariant {
        didSet {
            UserDefaults.standard.set(variant.rawValue, forKey: "talk.variant")
            // A different GGUF needs a new session.
            let old = qwen; qwen = nil; warmedUp = false; brainLoaded = false
            Task { await old?.release() }
            refresh()
        }
    }
    @Published var temperature: Double { didSet { save(temperature, "talk.temperature") } }
    @Published var topP: Double { didSet { save(topP, "talk.topP") } }
    @Published var topK: Int { didSet { save(topK, "talk.topK") } }
    @Published var minP: Double { didSet { save(minP, "talk.minP") } }
    @Published var repeatPenalty: Double { didSet { save(repeatPenalty, "talk.repeatPenalty") } }
    @Published var repeatWindow: Int { didSet { save(repeatWindow, "talk.repeatWindow") } }

    /// Recommended sampling from the JA-NoZhLeak model card (Qwen4 recommendation).
    static let defaultSampling = (temperature: 0.7, topP: 0.8, topK: 20, minP: 0.05, repeatPenalty: 1.1, repeatWindow: 128)

    private func save(_ value: Any, _ key: String) { UserDefaults.standard.set(value, forKey: key) }

    func resetSampling() {
        let d = Self.defaultSampling
        temperature = d.temperature; topP = d.topP; topK = d.topK; minP = d.minP
        repeatPenalty = d.repeatPenalty; repeatWindow = d.repeatWindow
    }

    /// True when the JA model would sample without a cutoff; min_p is raised to 0.01 in that case.
    var samplingNeedsCutoff: Bool { variant.needsCutoff && temperature > 0 && (topK <= 0 || topK > 40) && minP < 0.01 }

    static let defaultPrompt = """
    あなたは「ラナ」という少女。理知的で中性的な話し方をする。一人称は「ぼく」で敬語は絶対に使わず、相手を「きみ」、または「イスケ」と呼ぶ。あなたと相手は仲が良く、あなたは相手に優しく接する。返事は必ず日本語だけで、2〜3文の短い話し言葉にする。
    """

    /// How to write voice markers. The app adds it to the character prompt, so presets hold only
    /// the character. Qwen also gets the markers for intimate scenes; Claude does not.
    static let markerGuide = """
    声の調子を変える文の頭に目印を1つ付ける：【にこ】【からかい】【照れ】【しょんぼり】【すね】【囁き】。笑い・ため息・間・息をのむ音はその位置に【笑】【ため息】【間】【息のむ】。目印は1つの返事に2つまで。それ以外の記号や絵文字は使わない。
    例：【からかい】ふうん、きみもそういうところあるんだ。【笑】
    """
    static let adultMarkerGuide = """
    親密な場面や性的な場面では、次の目印も使ってよい。調子：【甘え】【誘い】【恥じらい】【懇願】【息切れ】【昂り】【余韻】。息や声：【吐息】【喘ぎ】【甘い声】【高い声】【荒い息】【震える息】【キス】。こうした場面では目印を息継ぎの位置（文頭・「……」の後・文末）に置き、1つの返事に4つまで使ってよい。
    例：【恥じらい】あ、んっ……【息のむ】そこ、だめ……【喘ぎ】声、出ちゃうから……
    """

    /// The system prompt actually sent. Marker lines that older presets carried are dropped,
    /// since the guide is added here.
    func prompt(for brain: ReplyBrain) -> String {
        let character = systemPrompt.components(separatedBy: "\n")
            .filter { !$0.hasPrefix("声の調子を変える文の頭に") && !$0.hasPrefix("例：【") }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard useVoiceMarkers else { return character }
        return character + "\n" + Self.markerGuide + (brain == .qwen ? "\n" + Self.adultMarkerGuide : "")
    }

    private let qwenStore: QwenModelStore
    private let voiceStore: IrodoriV5ModelStore
    private let library: IrodoriV5ReferenceLibrary
    private let recognitionFile: URL
    private let recordingFile: URL
    private let recognizer = SpeechRecognitionEngine(preferGpuGreedy: true)
    private var recognizerLoaded = false
    private var qwen: QwenSession?
    private var voice: IrodoriV5Engine?
    private var history: [ChatTurn] = []
    private var recorder: AVAudioRecorder?
    private var timer: Timer?
    private var memoryTimer: Timer?
    private var turnTask: Task<Void, Never>?
    private var downloadTask: Task<Void, Never>?

    private let audioEngine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let playFormat = AVAudioFormat(standardFormatWithSampleRate: Double(IrodoriV5Audio.sampleRate), channels: 1)!
    private var pendingBuffers = 0
    private var firstVoiceSeconds: Double?
    // Gap tracking for the breakdown card.
    private var turnPlaying = false
    private var lastDrain: Date?
    private var gapSeconds = 0.0

    init(support: URL) {
        let root = support.appendingPathComponent("QwenTalk", isDirectory: true)
        qwenStore = QwenModelStore(support: support)
        voiceStore = IrodoriV5ModelStore(directory: root.appendingPathComponent("Voice"))
        library = IrodoriV5ReferenceLibrary(root: root.appendingPathComponent("References"))
        recognitionFile = root.appendingPathComponent("Recognition/\(ReazonSpeechModel.fileName)")
        recordingFile = root.appendingPathComponent("Recognition/recording.wav")
        let defaults = UserDefaults.standard
        systemPrompt = defaults.string(forKey: "talk.systemPrompt") ?? Self.defaultPrompt
        voiceStyle = defaults.string(forKey: "talk.voiceStyle") ?? ""
        maxReplyTokens = defaults.object(forKey: "talk.maxTokens") as? Int ?? 160
        useVoiceMarkers = defaults.object(forKey: "talk.voiceMarkers") as? Bool ?? true
        earlyFirstPiece = defaults.object(forKey: "talk.earlyFirstPiece") as? Bool ?? true
        speculative = defaults.object(forKey: "talk.speculative") as? Bool ?? false
        variant = QwenVariant(rawValue: defaults.string(forKey: "talk.variant") ?? "") ?? .jaNoZhLeak
        let d = Self.defaultSampling
        temperature = defaults.object(forKey: "talk.temperature") as? Double ?? d.temperature
        topP = defaults.object(forKey: "talk.topP") as? Double ?? d.topP
        topK = defaults.object(forKey: "talk.topK") as? Int ?? d.topK
        minP = defaults.object(forKey: "talk.minP") as? Double ?? d.minP
        repeatPenalty = defaults.object(forKey: "talk.repeatPenalty") as? Double ?? d.repeatPenalty
        repeatWindow = defaults.object(forKey: "talk.repeatWindow") as? Int ?? d.repeatWindow
        selectedReferenceID = defaults.string(forKey: "talk.reference").flatMap(UUID.init(uuidString:))
        brain = ReplyBrain(rawValue: defaults.string(forKey: "talk.brain") ?? "") ?? .qwen
        voiceModel = VoiceModel(rawValue: defaults.string(forKey: "talk.voiceModel") ?? "") ?? .pdd2
        let savedPresets = defaults.data(forKey: "talk.presets").flatMap { try? JSONDecoder().decode([PromptPreset].self, from: $0) }
        if let savedPresets, savedPresets.count == Self.presetCount {
            presets = savedPresets
            activePreset = min(max(0, defaults.integer(forKey: "talk.activePreset")), Self.presetCount - 1)
        } else {
            // First run with presets: the current prompt becomes the first slot.
            let current = defaults.string(forKey: "talk.systemPrompt") ?? Self.defaultPrompt
            presets = (0..<Self.presetCount).map {
                PromptPreset(id: $0, name: $0 == 0 ? Self.characterName(in: current) ?? "プリセット 1" : "プリセット \($0 + 1)",
                             text: $0 == 0 ? current : "")
            }
            activePreset = 0
        }
        referenceNames = defaults.dictionary(forKey: "talk.referenceNames") as? [String: String] ?? [:]
        apiKeyTail = ClaudeKeychain.load().map { String($0.suffix(4)) }
        if !presets[activePreset].isEmpty { systemPrompt = presets[activePreset].text }
        audioEngine.attach(player)
        audioEngine.connect(player, to: audioEngine.mainMixerNode, format: playFormat)
        // Switching the session to play-and-record reconfigures the engine and stops it;
        // without a restart the first reply after launch played nothing.
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: audioEngine,
                                               queue: .main) { [weak self] _ in
            Task { @MainActor in self?.restartAudio() }
        }
        refresh()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.memoryMiB = IrodoriV5Memory.current().map { Double($0) / 1_048_576 } }
        }
        memoryTimer = timer; RunLoop.main.add(timer, forMode: .common)
    }

    /// Download size for the selected Qwen4 model, without an already finished shared file.
    var qwenDownloadBytes: Int64 { qwenStore.downloadBytes(variant) }

    var ready: Bool { brainAvailable && voiceInstalled && recognitionInstalled }

    /// The selected reply writer can be used: Qwen4 is downloaded, or a Claude key is saved.
    var brainAvailable: Bool { brain == .qwen ? qwenInstalled : apiKeyTail != nil }

    var brainLabel: String { brain == .qwen ? "Qwen4 \(variant.label)" : "Claude Haiku 5.5" }

    /// The character's name from the prompt (「ラナ」という…), for the header.
    var characterName: String { Self.characterName(in: systemPrompt) ?? "会話" }

    static func characterName(in prompt: String) -> String? {
        guard let open = prompt.firstIndex(of: "「"),
              let close = prompt[open...].firstIndex(of: "」"),
              prompt.distance(from: open, to: close) <= 12 else { return nil }
        let name = prompt[prompt.index(after: open)..<close]
        return name.isEmpty ? nil : String(name)
    }

    // MARK: - Character presets

    static let presetCount = 5

    private func savePresets() {
        if let data = try? JSONEncoder().encode(presets) { UserDefaults.standard.set(data, forKey: "talk.presets") }
        UserDefaults.standard.set(activePreset, forKey: "talk.activePreset")
    }

    func updatePreset(_ index: Int, text: String) {
        guard presets.indices.contains(index) else { return }
        presets[index].text = text
        if index == activePreset { systemPrompt = text }
        savePresets()
    }

    func renamePreset(_ index: Int, to name: String) {
        guard presets.indices.contains(index) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        presets[index].name = trimmed.isEmpty ? "プリセット \(index + 1)" : trimmed
        savePresets()
    }

    /// Switches the character; the conversation starts over so the old character's replies do not carry over.
    func usePreset(_ index: Int) {
        guard presets.indices.contains(index), !presets[index].isEmpty, index != activePreset, !busy else { return }
        activePreset = index
        systemPrompt = presets[index].text
        savePresets()
        resetConversation()
        status = "「\(presets[index].name)」に切り替えました。"
        showToast("「\(presets[index].name)」に切り替えました")
        warmedUp = false
        warmUp()
    }

    func fillPresetWithDefault(_ index: Int) { updatePreset(index, text: Self.defaultPrompt) }

    func clearPreset(_ index: Int) {
        guard index != activePreset else { return }
        updatePreset(index, text: "")
    }

    func refresh() {
        qwenInstalled = qwenStore.installed(variant)
        installedVariants = Set(QwenVariant.allCases.filter { qwenStore.installed($0) })
        mfInstalled = voiceStore.installed(.mfInt8) != nil
        pdd2Installed = voiceStore.installed(.pdd2) != nil
        voiceInstalled = mfInstalled || pdd2Installed
        recognitionInstalled = (try? ReazonSpeechModel.validate(recognitionFile)) != nil
        references = (try? library.list()) ?? []
        if let id = selectedReferenceID, !references.contains(where: { $0.id == id }) { selectedReferenceID = nil }
        if status.isEmpty || !busy {
            status = ready ? "マイクを押して話しかけてね。"
                : (brain == .claude && apiKeyTail == nil && voiceInstalled && recognitionInstalled
                   ? "「設定」で Claude の API キーを保存してください。"
                   : "「準備」でモデルをそろえてください。")
            failed = false
        }
    }

    private func report(_ error: Error) {
        failed = true
        status = error.localizedDescription
    }

    // MARK: - Downloads

    func downloadQwen() {
        let variant = variant
        startDownload("Qwen4 \(variant.label)") { update in
            try await self.qwenStore.download(variant) { done, total, verifying in
                update(Double(done) / Double(total), verifying
                       ? "Qwen4 のファイルを確かめています…"
                       : String(format: "Qwen4 を取得中 %.1f / %.1f GB", Double(done) / 1e9, Double(total) / 1e9))
            }
        }
    }

    func downloadVoice() {
        startDownload("Irodori v5 INT8") { update in
            try await self.voiceStore.install(.int8) { progress in
                update(progress.fraction, String(format: "Irodori v5 を取得中 %.0f%%", progress.fraction * 100))
            }
        }
    }

    /// PDD2 reuses the shared files of an installed Small MF INT8 (about 940 MB instead of 1.46 GB).
    func downloadPDD2() {
        let reuse = voiceStore.installed(.mfInt8)?.directory
        startDownload("Irodori v5 PDD2") { update in
            try await self.voiceStore.install(.pdd2, reusing: reuse) { progress in
                update(progress.fraction, String(format: "PDD2 を取得中 %.0f%%", progress.fraction * 100))
            }
            self.voiceModel = .pdd2
        }
    }

    /// The model actually used: PDD2 only once it is installed.
    var activeVoiceModel: VoiceModel? {
        switch voiceModel {
        case .pdd2: return pdd2Installed ? .pdd2 : (mfInstalled ? .mf : nil)
        case .mf: return mfInstalled ? .mf : (pdd2Installed ? .pdd2 : nil)
        }
    }

    private var voiceEngineModel: VoiceModel?

    private func replaceVoiceEngineIfNeeded() {
        guard voice != nil, voiceEngineModel != activeVoiceModel else { return }
        guard !busy else { return }
        let old = voice
        voice = nil; voiceEngineModel = nil; warmedUp = false
        Task { await old?.unload() }
        warmUp()
    }

    func showToast(_ text: String) {
        toastTask?.cancel()
        toast = text
        toastTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.2))
            if !Task.isCancelled { self.toast = nil }
        }
    }

    func downloadRecognition() {
        let target = recognitionFile
        startDownload("ReazonSpeech") { update in
            try await ReazonSpeechModel.download(to: target) { count in
                let fraction = Double(count) / Double(ReazonSpeechModel.bytes)
                update(fraction, String(format: "音声認識モデルを取得中 %.0f%%", fraction * 100))
            }
        }
    }

    private func startDownload(_ name: String,
                               _ body: @escaping @MainActor (@escaping @Sendable (Double, String) -> Void) async throws -> Void) {
        guard downloadTask == nil else { return }
        UIApplication.shared.isIdleTimerDisabled = true
        downloadFraction = 0; downloadText = "\(name) の取得を始めます…"; failed = false
        downloadTask = Task { @MainActor in
            defer {
                self.downloadTask = nil; self.downloadFraction = nil; self.downloadText = nil
                UIApplication.shared.isIdleTimerDisabled = false
                self.refresh()
                self.replaceVoiceEngineIfNeeded()
                self.warmUp()
            }
            do {
                try await body { fraction, text in
                    Task { @MainActor in self.downloadFraction = fraction; self.downloadText = text }
                }
                self.status = "\(name) の取得と確認が終わりました。"
                self.showToast("\(name) を取得しました")
            } catch is CancellationError {
                self.status = "取得を止めました。もう一度押すと続きから再開します。"
            } catch {
                self.report(error)
            }
        }
    }

    var downloading: Bool { downloadTask != nil }
    func cancelDownload() { downloadTask?.cancel() }

    func removeQwen() {
        Task { @MainActor in
            await qwen?.release(); qwen = nil
            do { try qwenStore.remove(variant) } catch { report(error) }
            refresh()
        }
    }

    // MARK: - Reference voice

    func importReference(_ url: URL) {
        run("参照音声を登録しています…") {
            let allowed = url.startAccessingSecurityScopedResource()
            defer { if allowed { url.stopAccessingSecurityScopedResource() } }
            let engine = try self.voiceEngine()
            let (item, clipped) = try await engine.importReference(from: url)
            self.refresh()
            self.selectedReferenceID = item.id
            self.status = clipped ? "先頭30秒を参照音声として登録しました。" : "参照音声を登録しました。"
        }
    }

    func removeReference(_ item: IrodoriV5Reference) {
        run("参照音声を削除しています…") {
            try await self.voiceEngine().removeReference(item)
            self.refresh()
        }
    }

    func displayName(_ item: IrodoriV5Reference) -> String {
        referenceNames[item.id.uuidString].flatMap { $0.isEmpty ? nil : $0 } ?? item.title
    }

    var selectedReferenceName: String {
        selectedReferenceID.flatMap { id in references.first { $0.id == id } }.map(displayName) ?? "なし（標準）"
    }

    func renameReference(_ item: IrodoriV5Reference, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == item.title { referenceNames[item.id.uuidString] = nil }
        else { referenceNames[item.id.uuidString] = trimmed }
        UserDefaults.standard.set(referenceNames, forKey: "talk.referenceNames")
        showToast("名前を変えました")
    }

    // MARK: - Claude key

    func saveAPIKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if ClaudeKeychain.save(trimmed) {
            apiKeyTail = String(trimmed.suffix(4)); apiTestText = nil; apiTestFailed = false
            showToast("API キーを保存しました")
            refresh(); warmUp()
        } else {
            apiTestText = "キーを保存できませんでした。"; apiTestFailed = true
        }
    }

    func deleteAPIKey() {
        ClaudeKeychain.delete()
        apiKeyTail = nil; apiTestText = nil; apiTestFailed = false
        refresh()
    }

    func testAPIKey() {
        guard let key = ClaudeKeychain.load() else { return }
        apiTestText = "確かめています…"; apiTestFailed = false
        Task { @MainActor in
            do {
                let seconds = try await ClaudeChat(apiKey: key).test()
                self.apiTestText = String(format: "OK · %.2f 秒", seconds)
            } catch {
                self.apiTestText = error.localizedDescription; self.apiTestFailed = true
            }
        }
    }

    private var currentReferenceURL: URL? {
        selectedReferenceID.flatMap { id in references.first { $0.id == id } }.map { library.url(for: $0) }
    }

    private func currentOptions() -> QwenOptions {
        QwenOptions(context: .tokens4K, maxOutputTokens: maxReplyTokens, thinking: false,
                    temperature: temperature, topP: topP, topK: max(0, topK),
                    minP: samplingNeedsCutoff ? 0.01 : minP,
                    repeatPenalty: repeatPenalty, repeatWindow: repeatWindow, speculative: speculative)
    }

    private var warmTask: Task<Void, Never>?

    /// Loads everything before the first question, Qwen4 first so it sees the most free memory:
    /// Qwen4 with the system prompt cached, ReazonSpeech, then Irodori v5 with its decoder windows,
    /// the selected reference and one short warm-up utterance.
    func warmUp() {
        guard ready, !warmedUp, warmTask == nil, !busy, !downloading else { return }
        busy = true; failed = false
        warmTask = Task { @MainActor in
            defer { self.warmTask = nil; self.busy = false; self.warmStage = nil }
            do {
                try self.configureSession()
                self.warmStage = 0
                if self.brain == .qwen {
                    if self.qwen == nil {
                        self.status = "Qwen4 を読み込んでいます…"
                        self.qwen = QwenSession(model: try QwenModelFiles(textShards: self.qwenStore.shardURLs(self.variant)))
                    }
                    self.status = "キャラクターの設定を読み込んでいます…"
                    try await self.qwen!.prepare([.system(self.prompt(for: .qwen))], options: self.currentOptions())
                }
                self.brainLoaded = true
                self.warmStage = 1
                if !self.recognizerLoaded {
                    self.status = "音声認識を読み込んでいます…"
                    try await self.recognizer.prepare(modelFile: self.recognitionFile)
                    self.recognizerLoaded = true
                }
                self.recognizerReady = true
                self.warmStage = 2
                self.status = "声の準備をしています…"
                let voice = try self.voiceEngine()
                let reference = self.currentReferenceURL
                try await voice.prepareForConversation(referenceURL: reference)
                _ = try await voice.preload(IrodoriV5Request(text: "うん、準備できたよ。", style: self.voiceStyle, referenceURL: reference))
                self.warmedUp = true
                self.status = "準備できたよ。マイクを押して話しかけてね。"
            } catch {
                self.report(error)
            }
        }
    }

    private func voiceEngine() throws -> IrodoriV5Engine {
        if let voice, voiceEngineModel == activeVoiceModel { return voice }
        guard let model = activeVoiceModel,
              let installed = voiceStore.installed(model == .pdd2 ? .pdd2 : .mfInt8) else {
            throw TalkMessage(text: "Irodori v5 のモデルを取得してください。")
        }
        // Conversation mode keeps two decoder windows so new sentence lengths load nothing new.
        // A standalone PDD2 folder is detected by the engine and uses its own decoder.
        let engine = IrodoriV5Engine(conversationModelDirectory: installed.directory, referenceLibrary: library)
        voice = engine
        voiceEngineModel = model
        return engine
    }

    private func run(_ text: String, _ body: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true; failed = false; status = text
        Task { @MainActor in
            defer { self.busy = false }
            do { try await body() } catch { self.report(error) }
        }
    }

    // MARK: - Conversation

    func resetConversation() {
        stopSpeaking()
        turnTask?.cancel()
        history = []
        lines = []
        metrics = nil
        status = "会話をはじめからにしました。"
    }

    func toggleRecording() {
        if recording { finishRecording() } else { startRecording() }
    }

    private func configureSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
        try session.setActive(true)
        if !audioEngine.isRunning { try audioEngine.start() }
    }

    private func startRecording() {
        guard ready else { status = "先に「準備」でモデルを3つそろえてください。"; failed = true; return }
        if busy {
            // A second press during a reply stops it.
            turnTask?.cancel(); stopSpeaking(); status = "止めました。"
            return
        }
        stopSpeaking()
        Task { @MainActor in
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                self.report(TalkMessage(text: "マイクが許可されていません。設定アプリで許可してください。")); return
            }
            do {
                try self.configureSession()
                try FileManager.default.createDirectory(at: self.recordingFile.deletingLastPathComponent(), withIntermediateDirectories: true)
                let recorder = try AVAudioRecorder(url: self.recordingFile, settings: [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
                    AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false])
                guard recorder.record(forDuration: 60) else { throw TalkMessage(text: "録音を始められませんでした。") }
                self.recorder = recorder
                self.recording = true; self.recordingSeconds = 0; self.failed = false
                self.status = "聞いてるよ。話し終えたらもう一度押してね。"
                let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, let recorder = self.recorder else { return }
                        self.recordingSeconds = recorder.currentTime
                        if recorder.currentTime >= 60 || !recorder.isRecording { self.finishRecording() }
                    }
                }
                self.timer = timer; RunLoop.main.add(timer, forMode: .common)
            } catch {
                self.report(error)
            }
        }
    }

    private func finishRecording() {
        guard let recorder else { return }
        timer?.invalidate(); timer = nil
        recorder.stop(); self.recorder = nil; recording = false
        let file = recordingFile
        let ended = Date()
        turnTask = Task { @MainActor in await self.takeTurn(audio: file, started: ended) }
    }

    /// Sends typed text instead of speech.
    func send(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ready, !busy, !trimmed.isEmpty else { return }
        stopSpeaking()
        turnTask?.cancel()
        let pressed = Date()
        turnTask = Task { @MainActor in await self.takeTurn(text: trimmed, started: pressed) }
    }

    private func takeTurn(audio: URL? = nil, text typed: String? = nil, started turnStart: Date) async {
        busy = true; failed = false
        defer { busy = false; thinking = false }
        do {
            try configureSession()
            var userText = typed ?? ""
            var userNote = "文字で入力"
            var current = TurnMetrics(brain: brain)
            if let audio {
                if !recognizerLoaded {
                    status = "音声認識モデルを読み込んでいます…"
                    try await recognizer.prepare(modelFile: recognitionFile)
                    recognizerLoaded = true; recognizerReady = true
                }
                status = "聞き取っています…"
                let result = try await recognizer.transcribe(audio, decoding: .greedy)
                userText = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                current.hearing = result.inferenceMilliseconds / 1000
                userNote = String(format: "声で入力 · 認識 %.2f 秒", result.inferenceMilliseconds / 1000)
                guard !userText.isEmpty else { status = "うまく聞き取れなかった。もう一度話しかけてね。"; return }
            }
            lines.append(TalkLine(speaker: .user, text: userText, note: userNote))

            let useClaude = brain == .claude
            var claudeKey: String?
            if useClaude {
                guard let key = ClaudeKeychain.load() else { throw TalkMessage(text: "「設定」で Claude の API キーを保存してください。") }
                claudeKey = key
            } else if qwen == nil {
                status = "Qwen4 を読み込んでいます…（初回は少しかかります）"
                qwen = QwenSession(model: try QwenModelFiles(textShards: qwenStore.shardURLs(variant)))
                brainLoaded = true
            }
            let voice = try voiceEngine()
            let referenceURL = currentReferenceURL
            let style = voiceStyle

            history.append(ChatTurn(role: .user, text: userText))
            // Claude needs the conversation to start with the user.
            let recent = Array(history.suffix(12).drop(while: { $0.role == .assistant }))
            let options = currentOptions()

            // Pieces flow from the text callback to the synthesizer through this stream.
            let (sentences, sink) = AsyncStream<String>.makeStream()
            let replyStart = Date()
            firstVoiceSeconds = nil
            turnPlaying = true; lastDrain = nil; gapSeconds = 0
            let timing = TurnTiming()
            let markers = useVoiceMarkers
            let speaker = Task { @MainActor in
                var voiceTone = VoiceTone()
                for await sentence in sentences {
                    if Task.isCancelled { break }
                    guard let spoken = voiceTone.prepare(Self.speakable(sentence), tags: markers) else { continue }
                    do {
                        let result = try await voice.synthesize(IrodoriV5Request(text: spoken, style: style, referenceURL: referenceURL))
                        if Task.isCancelled { break }
                        timing.synthesis += result.metrics.synthesisMS / 1000
                        timing.audio += result.metrics.audioSeconds
                        if timing.firstSynthesis == nil { timing.firstSynthesis = result.metrics.elapsedMS / 1000 }
                        if self.firstVoiceSeconds == nil { self.firstVoiceSeconds = Date().timeIntervalSince(turnStart) }
                        self.play(result.samples)
                    } catch {
                        self.report(error)
                    }
                }
            }

            defer { sink.finish(); speaker.cancel(); turnPlaying = false }
            lines.append(TalkLine(speaker: .assistant, text: ""))
            let index = lines.count - 1
            thinking = true
            status = "考えています…"
            let splitter = SentenceSplitter(earlyComma: earlyFirstPiece)
            let filter = MarkerFilter()
            let onText: @Sendable (String) -> Void = { chunk in
                let (display, speech) = filter.push(chunk)
                let ready = splitter.push(speech)
                Task { @MainActor in
                    if index < self.lines.count { self.lines[index].text += display }
                    if self.thinking { self.thinking = false; self.status = "話しています…" }
                    if !ready.isEmpty, timing.firstPiece == nil { timing.firstPiece = Date().timeIntervalSince(replyStart) }
                }
                for sentence in ready { sink.yield(sentence) }
            }

            let rawReply: String
            if let claudeKey {
                let system = prompt(for: .claude)
                let reply = try await ClaudeChat(apiKey: claudeKey).reply(system: system, turns: recent,
                                                                          maxTokens: maxReplyTokens, onText: onText)
                rawReply = reply.text
                current.tokensPerSecond = reply.tokensPerSecond
            } else {
                let messages = [QwenMessage.system(prompt(for: .qwen))] + recent.map {
                    $0.role == .user ? QwenMessage.user($0.text) : QwenMessage.assistant($0.text)
                }
                let response = try await qwen!.generate(messages, options: options, onToken: onText)
                rawReply = response.text
                current.tokensPerSecond = response.decodeTokensPerSecond
                if let drafted = response.draftTokens, let kept = response.acceptedTokens {
                    current.draft = (kept, drafted)
                } else if speculative {
                    current.draftNote = response.speculativeNote ?? "不明"
                }
            }
            let (_, tail) = filter.flush()
            let tailPieces = splitter.push(tail)
            let rest = splitter.flush()
            if timing.firstPiece == nil, !tailPieces.isEmpty || rest != nil { timing.firstPiece = Date().timeIntervalSince(replyStart) }
            for sentence in tailPieces { sink.yield(sentence) }
            if let rest { sink.yield(rest) }
            sink.finish()
            thinking = false
            await speaker.value
            let reply = rawReply.trimmingCharacters(in: .whitespacesAndNewlines)
            // Keep markers in the history so the model keeps the format; hide them on screen.
            history.append(ChatTurn(role: .assistant, text: reply))
            current.firstPiece = timing.firstPiece
            current.firstVoice = timing.firstSynthesis
            current.total = firstVoiceSeconds
            current.rtf = timing.audio > 0 ? timing.synthesis / timing.audio : nil
            current.gapSeconds = gapSeconds
            metrics = current
            guard index < lines.count else { return }
            lines[index].text = MarkerFilter.strip(reply)
            var note = useClaude ? "Claude" : "Qwen4"
            note += " · 声 " + (firstVoiceSeconds.map { String(format: "%.1f 秒", $0) } ?? "—")
            if let rtf = current.rtf { note += String(format: " · RTF %.2f", rtf) }
            if !useClaude { note += String(format: " · %.1f tok/s", current.tokensPerSecond) }
            lines[index].note = note
            status = "マイクを押して話しかけてね。"
        } catch is CancellationError {
            status = "止めました。"
        } catch {
            report(error)
        }
    }

    // MARK: - Playback

    private func restartAudio() {
        guard !audioEngine.isRunning else { return }
        do {
            try audioEngine.start()
            if pendingBuffers > 0 { player.play() }
        } catch {
            report(error)
        }
    }

    private func play(_ samples: [Float]) {
        guard !samples.isEmpty, let buffer = AVAudioPCMBuffer(pcmFormat: playFormat, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            buffer.floatChannelData![0].update(from: source.baseAddress!, count: samples.count)
        }
        if turnPlaying, pendingBuffers == 0, let drained = lastDrain {
            gapSeconds += Date().timeIntervalSince(drained)
        }
        pendingBuffers += 1; speaking = true
        player.scheduleBuffer(buffer) { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.pendingBuffers = max(0, self.pendingBuffers - 1)
                if self.pendingBuffers == 0 { self.speaking = false; self.lastDrain = Date() }
            }
        }
        if !audioEngine.isRunning { try? audioEngine.start() }
        if !player.isPlaying { player.play() }
    }

    func stopSpeaking() {
        player.stop()
        pendingBuffers = 0; speaking = false
    }

    func stopAll() {
        turnTask?.cancel()
        stopSpeaking()
        if recorder != nil {
            timer?.invalidate(); timer = nil
            recorder?.stop(); recorder = nil; recording = false
        }
    }

    /// Removes markup the synthesizer should not read aloud.
    static func speakable(_ text: String) -> String {
        var out = text
        for mark in ["**", "__", "`", "#", "*", "＊", "・"] { out = out.replacingOccurrences(of: mark, with: "") }
        out = out.replacingOccurrences(of: #"\s*[-•]\s+"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: #"[\p{So}\p{Sk}]"#, with: "", options: .regularExpression)
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Collects streamed text and releases whole sentences.
/// Very short pieces are held and joined with the next one: v5 renders a few
/// characters flat and with a reverberant tail, so each piece keeps some length.
final class SentenceSplitter: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = ""
    private var held = ""
    private let earlyComma: Bool
    private static let enders: Set<Character> = ["。", "！", "？", "!", "?", "\n"]
    /// Spoken characters a piece needs before it is sent on its own (pieces aim at 15-28).
    static let minimumCharacters = 15
    /// Longer pieces are cut at a comma: a long piece makes v5 split and join
    /// segments internally, which sounded reverberant.
    static let maximumCharacters = 28

    init(earlyComma: Bool) { self.earlyComma = earlyComma }

    private static func spokenCount(_ text: String) -> Int {
        VoiceMarkers.placeholderPattern
            .stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
            .filter { !$0.isWhitespace && !"。、！？!?,.」』）)".contains($0) }.count
    }

    private func release(_ piece: String, into out: inout [String]) {
        for part in Self.cutLong(piece) {
            if !held.isEmpty, Self.spokenCount(held + part) > Self.maximumCharacters {
                out.append(held); held = ""
            }
            let joined = held + part
            if Self.spokenCount(joined) < Self.minimumCharacters { held = joined } else { held = ""; out.append(joined) }
        }
    }

    /// Cuts a long sentence after commas so each part stays near the maximum length.
    private static func cutLong(_ text: String) -> [String] {
        guard spokenCount(text) > maximumCharacters else { return [text] }
        var parts: [String] = []
        var current = ""
        for character in text {
            current.append(character)
            if (character == "、" || character == ","), spokenCount(current) >= minimumCharacters + 4 {
                parts.append(current); current = ""
            }
        }
        if !current.isEmpty {
            if spokenCount(current) < minimumCharacters, let last = parts.popLast() { parts.append(last + current) }
            else { parts.append(current) }
        }
        return parts
    }

    func push(_ chunk: String) -> [String] {
        lock.lock(); defer { lock.unlock() }
        buffer += chunk
        var out: [String] = []
        while let cut = buffer.firstIndex(where: { Self.enders.contains($0) }) {
            var end = buffer.index(after: cut)
            // Keep closing quotes and brackets with their sentence.
            while end < buffer.endIndex, "」』）)".contains(buffer[end]) { end = buffer.index(after: end) }
            let sentence = String(buffer[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            buffer = String(buffer[end...])
            if !sentence.isEmpty { release(sentence, into: &out) }
        }
        // Optional: the first piece may speak at a comma once it is long enough.
        if earlyComma, out.isEmpty, held.isEmpty,
           let comma = buffer.firstIndex(where: { $0 == "、" || $0 == "," }),
           Self.spokenCount(String(buffer[..<comma])) >= Self.minimumCharacters {
            let end = buffer.index(after: comma)
            out.append(String(buffer[..<end]))
            buffer = String(buffer[end...])
        }
        // Very long sentences start speaking at a comma.
        if buffer.count > 60, let comma = buffer.lastIndex(where: { $0 == "、" || $0 == "," }) {
            let end = buffer.index(after: comma)
            release(String(buffer[..<end]), into: &out)
            buffer = String(buffer[end...])
        }
        return out
    }

    func flush() -> String? {
        lock.lock(); defer { lock.unlock() }
        let rest = (held + buffer).trimmingCharacters(in: .whitespacesAndNewlines)
        buffer = ""; held = ""
        return rest.isEmpty ? nil : rest
    }
}

/// Short Japanese voice markers that Qwen4 writes (for example 【からかい】) and the
/// Irodori v5 inline tags they stand for (IrodoriV5Markup.tones / .events).
enum VoiceMarkers {
    static let tones: [(marker: String, tag: String)] = [
        ("にこ", "warm, smiling tone"), ("からかい", "playful, teasing"), ("照れ", "shy, hesitant"),
        ("しょんぼり", "sad, subdued"), ("すね", "sulky"), ("囁き", "breathy half-whisper"),
        // Intimate scenes (offered to Qwen only). Delivery combinations from the official NSFW examples.
        ("甘え", "affectionate, breathy"), ("誘い", "teasing, breathy"), ("恥じらい", "shy, breathy"),
        ("懇願", "breathy, pleading"), ("息切れ", "breathless, trembling"),
        ("昂り", "breathy, trembling, overwhelmed"), ("余韻", "breathy, exhausted"),
    ]
    static let events: [(marker: String, tag: String)] = [
        ("笑", "soft breathy giggle"), ("ため息", "soft breathy sigh"), ("間", "brief pause"),
        ("息のむ", "sharp gasp"),
        // [吐息] and [喘ぎ] stay Japanese: they work better than the English tags for these sounds.
        ("吐息", "吐息"), ("喘ぎ", "喘ぎ"), ("甘い声", "soft breathy moan"), ("高い声", "high-pitched breathy moan"),
        ("荒い息", "panting"), ("震える息", "shaky breathy exhale"), ("キス", "wet kissing sound"),
    ]
    // Placeholders carry no commas or sentence enders, so splitting never cuts a tag.
    static func tonePlaceholder(_ index: Int) -> String { "⟦T\(index)⟧" }
    static func eventPlaceholder(_ index: Int) -> String { "⟦E\(index)⟧" }
    static let placeholderPattern = try! NSRegularExpression(pattern: "⟦([TE])(\\d+)⟧")
}

/// Removes 【…】 markers from the streamed reply. The screen gets plain text; the
/// speech stream gets placeholders for known markers. Unknown markers are dropped.
final class MarkerFilter: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: String?

    func push(_ chunk: String) -> (display: String, speech: String) {
        lock.lock(); defer { lock.unlock() }
        var display = "", speech = ""
        for character in chunk {
            if var marker = pending {
                marker.append(character)
                if character == "】" {
                    speech += Self.placeholder(for: String(marker.dropFirst().dropLast()))
                    pending = nil
                } else if marker.count > 8 {
                    // Not a marker after all: give the text back.
                    display += marker; speech += marker; pending = nil
                } else {
                    pending = marker
                }
            } else if character == "【" {
                pending = "【"
            } else {
                display.append(character); speech.append(character)
            }
        }
        return (display, speech)
    }

    func flush() -> (display: String, speech: String) {
        lock.lock(); defer { lock.unlock() }
        let rest = pending ?? ""
        pending = nil
        return (rest, rest)
    }

    private static func placeholder(for name: String) -> String {
        if let index = VoiceMarkers.tones.firstIndex(where: { $0.marker == name }) { return VoiceMarkers.tonePlaceholder(index) }
        if let index = VoiceMarkers.events.firstIndex(where: { $0.marker == name }) { return VoiceMarkers.eventPlaceholder(index) }
        return ""
    }

    static func strip(_ text: String) -> String {
        text.replacingOccurrences(of: "【[^】]{0,8}】", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Turns placeholders into v5 tags sentence by sentence. A tone lasts until the next tone
/// marker, so later sentences get the tag again; a marker-only piece joins the next sentence.
struct VoiceTone {
    private var tone: Int?
    private var carry = ""

    mutating func prepare(_ sentence: String, tags: Bool) -> String? {
        let pattern = VoiceMarkers.placeholderPattern
        var text = carry + sentence
        let plain = pattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !plain.isEmpty else { carry = text; return nil }
        carry = ""
        guard tags else { return plain }
        if !text.hasPrefix("⟦T"), let tone { text = VoiceMarkers.tonePlaceholder(tone) + text }
        var result = ""
        var last = text.startIndex
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text),
                  let kindRange = Range(match.range(at: 1), in: text),
                  let numberRange = Range(match.range(at: 2), in: text),
                  let number = Int(text[numberRange]) else { continue }
            result += text[last..<range.lowerBound]
            if text[kindRange] == "T", VoiceMarkers.tones.indices.contains(number) {
                result += "[" + VoiceMarkers.tones[number].tag + "]"
                tone = number
            } else if VoiceMarkers.events.indices.contains(number) {
                result += "[" + VoiceMarkers.events[number].tag + "]"
            }
            last = range.upperBound
        }
        result += text[last...]
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
