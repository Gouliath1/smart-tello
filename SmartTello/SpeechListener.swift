import AVFoundation
import Speech

/// Continuous on-device speech recognition. Each time a command word shows up in the live transcript,
/// it fires `onIntent` and restarts the recognition task so the same words are never handled twice.
final class SpeechListener: ObservableObject {
    @Published private(set) var listening = false
    @Published private(set) var status = "Mic off"
    @Published private(set) var liveText = ""  // what the mic currently hears
    @Published var locale = "en-US"

    var onIntent: ((Intent, String) -> Void)?

    private let engine = AVAudioEngine()
    private var recognizer: SFSpeechRecognizer?
    private var task: SFSpeechRecognitionTask?
    private let lock = NSLock()
    private var currentRequest: SFSpeechAudioBufferRecognitionRequest?
    private var lastLogged = ""
    private var taskStartedAt = Date()
    private var pendingFire: DispatchWorkItem?
    private let settleDelay: TimeInterval = 0.55  // wait for "…two meters" / "…180 degrees" after a move or turn word

    // MARK: Start / stop

    func toggle() { listening ? stop() : start() }

    func start() {
        SFSpeechRecognizer.requestAuthorization { auth in
            AVAudioApplication.requestRecordPermission { granted in
                DispatchQueue.main.async {
                    FileLog.shared.log("speech", "permissions: speech=\(auth.rawValue) mic=\(granted)")
                    guard auth == .authorized, granted else {
                        self.status = "Allow Microphone and Speech Recognition in Settings"
                        return
                    }
                    self.begin()
                }
            }
        }
    }

    private func begin() {
        guard let rec = SFSpeechRecognizer(locale: Locale(identifier: locale)), rec.isAvailable else {
            status = "Speech recognition unavailable for \(locale)"
            return
        }
        recognizer = rec
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let input = engine.inputNode
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { [weak self] buffer, _ in
                self?.append(buffer)
            }
            engine.prepare()
            try engine.start()
        } catch {
            status = "Audio error: \(error.localizedDescription)"
            return
        }
        listening = true
        status = rec.supportsOnDeviceRecognition ? "Listening (on-device)" : "Listening (needs internet)"
        FileLog.shared.log("speech", "start locale=\(locale) onDevice=\(rec.supportsOnDeviceRecognition)")
        newTask()
    }

    func stop() {
        FileLog.shared.log("speech", "stop")
        listening = false
        liveText = ""
        status = "Mic off"
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        task?.cancel()
        task = nil
        setRequest(nil)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Switches language, restarting the mic if it was on.
    func setLocale(_ id: String) {
        let wasListening = listening
        if wasListening { stop() }
        locale = id
        if wasListening { start() }
    }

    // MARK: Recognition

    private func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let req = currentRequest
        lock.unlock()
        req?.append(buffer)
    }

    private func setRequest(_ req: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        let old = currentRequest
        currentRequest = req
        lock.unlock()
        old?.endAudio()
    }

    private func newTask() {
        guard listening, let recognizer else { return }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.contextualStrings = VoiceParser.contextualStrings(locale: locale)
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        setRequest(req)
        lastLogged = ""
        taskStartedAt = Date()
        FileLog.shared.log("speech", "new recognition task")
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            DispatchQueue.main.async { self?.handle(result, error, req) }
        }
    }

    private func handle(_ result: SFSpeechRecognitionResult?, _ error: Error?, _ req: SFSpeechAudioBufferRecognitionRequest) {
        lock.lock()
        let isCurrent = currentRequest === req
        lock.unlock()
        guard listening, isCurrent else { return }  // ignore callbacks from replaced tasks

        if let result {
            let text = result.bestTranscription.formattedString
            if text != lastLogged {
                lastLogged = text
                liveText = text
                let ms = Int(Date().timeIntervalSince(taskStartedAt) * 1000)
                FileLog.shared.log("speech", "\(result.isFinal ? "final" : "partial") \"\(text)\" (+\(ms) ms into task)")
            }
            if let intent = VoiceParser.parse(text) {
                pendingFire?.cancel()
                if intent.takesAmount && !result.isFinal {
                    // Moves and turns may still get an amount; fire once the transcript has settled.
                    let w = DispatchWorkItem { [weak self] in
                        guard let self, self.listening else { return }
                        self.lock.lock(); let current = self.currentRequest === req; self.lock.unlock()
                        if current { self.fire(intent, text) }
                    }
                    pendingFire = w
                    DispatchQueue.main.asyncAfter(deadline: .now() + settleDelay, execute: w)
                } else {
                    fire(intent, text)
                }
                return
            }
            if result.isFinal { restart(after: 0, reason: "final result"); return }
        }
        if let error {
            let e = error as NSError
            FileLog.shared.log("speech", "error \(e.domain) \(e.code): \(e.localizedDescription)")
            restart(after: 0.5, reason: "error")
        }
    }

    private func fire(_ intent: Intent, _ text: String) {
        pendingFire?.cancel()
        pendingFire = nil
        FileLog.shared.log("speech", "matched \(intent.label) from \"\(text)\"")
        onIntent?(intent, text)
        restart(after: 0, reason: "command")
    }

    private func restart(after delay: TimeInterval, reason: String) {
        pendingFire?.cancel()
        pendingFire = nil
        FileLog.shared.log("speech", "restart (\(reason)), delay \(delay)s")
        task?.cancel()
        task = nil
        setRequest(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.newTask() }
    }
}
