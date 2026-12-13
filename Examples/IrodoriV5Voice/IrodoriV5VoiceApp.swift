import SwiftUI

@main
struct IrodoriV5VoiceApp: App {
    private let model: TrialViewModel
    #if os(iOS)
    private let recognizer: VoiceRecognizer
    #endif

    init() {
        let files = FileManager.default
        #if os(macOS)
        let documents = Bundle.main.bundleURL.deletingLastPathComponent()
        #else
        let documents = files.urls(for: .documentDirectory, in: .userDomainMask)[0]
        #endif
        let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let cache = files.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        model = TrialViewModel(documents: documents, support: support, cache: cache)
        #if os(iOS)
        recognizer = VoiceRecognizer(support: support)
        #endif
    }

    var body: some Scene {
        #if os(macOS)
        Window("Irodori V5", id: "trial") {
            TrialView(model: model).frame(minWidth: 480, minHeight: 500)
        }
        .defaultSize(width: 620, height: 800)
        #else
        WindowGroup { TrialView(model: model, recognizer: recognizer) }
        #endif
    }
}
