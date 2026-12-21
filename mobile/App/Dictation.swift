import AVFoundation
import Speech

/// The assistant's microphone: Apple's own speech recognition in Mandarin, on the device when it can be
/// (no account, no API key, nothing leaves the phone then). The words go into the input box; the user
/// reads them and taps send.
@MainActor
final class Dictation: ObservableObject {
    @Published private(set) var listening = false
    @Published private(set) var text = ""
    @Published var problem: String?

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    func toggle() async {
        if listening { stop() } else { await start() }
    }

    func start() async {
        problem = nil
        text = ""
        guard let recognizer, recognizer.isAvailable else { problem = "这台设备现在用不了中文语音识别。"; return }
        let speech = await withCheckedContinuation { done in SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0) } }
        guard speech == .authorized else { problem = "要在「设置 › Parcel」里允许语音识别。"; return }
        guard await AVAudioApplication.requestRecordPermission() else { problem = "要在「设置 › Parcel」里允许使用麦克风。"; return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.addsPunctuation = true
            if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
            let engine = AVAudioEngine()
            try Self.feed(engine, into: request)
            self.engine = engine
            self.request = request
            listening = true
            task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                let words = result?.bestTranscription.formattedString
                let finished = error != nil || result?.isFinal == true
                Task { @MainActor in
                    guard let self else { return }
                    if let words { self.text = words }
                    if finished { self.stop() }
                }
            }
        } catch {
            stop()
            problem = "麦克风没能打开：\(error.localizedDescription)"
        }
    }

    func stop() {
        guard engine != nil || task != nil else { return }
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.finish()
        engine = nil
        request = nil
        task = nil
        listening = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Outside the main actor: the tap runs on an audio thread.
    nonisolated private static func feed(_ engine: AVAudioEngine, into request: SFSpeechAudioBufferRecognitionRequest) throws {
        let input = engine.inputNode
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in
            request.append(buffer)
        }
        engine.prepare()
        try engine.start()
    }
}
