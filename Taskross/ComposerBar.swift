import AVFoundation
import Observation
@preconcurrency import Speech
import SwiftUI

@MainActor @Observable
final class VoiceInput {
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var generation = UUID()
    private(set) var active = false
    private(set) var starting = false
    var note: String?

    func start(update: @escaping @MainActor (String) -> Void) async {
        guard !active, !starting else { return }
        let token = UUID()
        generation = token
        starting = true
        note = nil
        defer { if generation == token { starting = false } }
        let permission = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { result in continuation.resume(returning: result) }
        }
        guard generation == token else { return }
        guard permission == .authorized else { note = "请允许语音识别，或使用键盘输入。"; return }
        let microphone = await AVAudioApplication.requestRecordPermission()
        guard generation == token else { return }
        guard microphone else { note = "请在设置中允许使用麦克风。"; return }
        guard let recognizer = SFSpeechRecognizer(locale: .current), recognizer.isAvailable else {
            note = "听写暂时不可用，可使用键盘输入。"
            return
        }
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.record, mode: .measurement)
            try audio.setActive(true)
            let engine = AVAudioEngine()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw ClientError.unavailable }
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
            Self.installTap(input, format: format, request: request)
            self.request = request
            self.engine = engine
            recognition = recognizer.recognitionTask(with: request, resultHandler: Self.handler { [weak self] text, finished, failed in
                guard let self, self.generation == token else { return }
                if let text { update(text) }
                if finished || failed {
                    self.stop()
                    if failed && text == nil { self.note = "听写已停止，可继续输入。" }
                }
            })
            engine.prepare()
            try engine.start()
            active = true
        } catch {
            stop()
            note = "听写暂时不可用，可使用键盘输入。"
        }
    }

    nonisolated private static func installTap(_ input: AVAudioInputNode, format: AVAudioFormat,
                                                request: SFSpeechAudioBufferRecognitionRequest) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
    }

    nonisolated private static func handler(_ receive: @escaping @MainActor @Sendable (String?, Bool, Bool) -> Void)
        -> @Sendable (SFSpeechRecognitionResult?, (any Error)?) -> Void {
        { result, error in
            let text = result?.bestTranscription.formattedString
            let finished = result?.isFinal == true
            let failed = error != nil
            Task { @MainActor in receive(text, finished, failed) }
        }
    }

    func stop() {
        generation = UUID()
        starting = false
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        request?.endAudio()
        recognition?.cancel()
        if engine != nil || active { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        engine = nil
        request = nil
        recognition = nil
        active = false
    }
}

struct ComposerBar<Leading: View>: View {
    let placeholder: String
    @Binding var text: String
    let busy: Bool
    var autofocus = false
    let submit: () -> Void
    @ViewBuilder let leading: () -> Leading
    @State private var voice = VoiceInput()
    @FocusState private var focused: Bool
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(spacing: 6) {
            if let note = voice.note {
                Text(note).font(.maco(.footnote)).foregroundStyle(.secondary)
            }
            HStack(alignment: .bottom, spacing: 8) {
                leading()
                TextField(voice.active ? "正在听写…" : placeholder, text: $text, axis: .vertical)
                    .font(.maco(.body)).lineLimit(1...4).focused($focused)
                    .padding(.horizontal, 16).padding(.vertical, 10).frame(minHeight: 44)
                    .glass(Capsule(), interactive: false)
                    .accessibilityIdentifier("composer.field")
                Button {
                    if voice.active { voice.stop() }
                    else if !text.trimmed.isEmpty { focused = false; submit() }
                    else {
                        focused = false
                        let prefix = text
                        Task { await voice.start { text = prefix + $0 } }
                    }
                } label: {
                    if busy || voice.starting { ProgressView().frame(width: 44, height: 44).glass(Circle()) }
                    else {
                        RoundIcon(symbol: voice.active ? "stop.fill" : (text.trimmed.isEmpty ? "mic.fill" : "arrow.up"),
                                  diameter: 44, dark: !text.trimmed.isEmpty && !voice.active)
                    }
                }
                .accessibilityLabel(voice.active ? "结束听写" : (text.trimmed.isEmpty ? "听写" : "提交"))
                .accessibilityIdentifier("composer.action")
            }
        }
        .buttonStyle(.plain).disabled(busy || voice.starting)
        .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 6)
        .onAppear { if autofocus { focused = true } }
        .onDisappear { voice.stop() }
        .onChange(of: phase) { _, phase in if phase != .active { voice.stop() } }
    }
}
