import AVFoundation
import Speech

/// Captures only after permissions and any language assets are ready. Neither engine has a network fallback.
@MainActor
final class PhoneDictationSession: DictationSession {
    private let engine = AVAudioEngine()
    private var activated = false
    private var tapped = false
    private var endInput: (() -> Void)?
    private var abort: (() -> Void)?
    private var results: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private static let vocabulary = ["Snuffle", "RevenueCat", "PostHog", "App Store Connect", "Google Play", "GitHub", "Linear"]

    func start(locale: Locale, update: @escaping @MainActor (String) -> Void, ended: @escaping @MainActor (DictationIssue?) -> Void) async throws {
        try Task.checkCancellation()
        guard await AVAudioApplication.requestRecordPermission() else { throw DictationIssue.permission }
        try Task.checkCancellation()
        if #available(iOS 26, *), SpeechTranscriber.isAvailable,
           let language = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
            let module = SpeechTranscriber(locale: language, preset: .progressiveTranscription)
            try await prepareAnalyzer(module: module, text: \.text, update: update, ended: ended)
        } else if #available(iOS 26, *), let language = await DictationTranscriber.supportedLocale(equivalentTo: locale) {
            let module = DictationTranscriber(locale: language, preset: .progressiveLongDictation)
            try await prepareAnalyzer(module: module, text: \.text, update: update, ended: ended)
        } else {
            try await prepareLegacy(locale: locale, update: update, ended: ended)
        }
        try Task.checkCancellation()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in ended(.interrupted) }
        })
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { _ in
            Task { @MainActor in ended(.interrupted) }
        })
        engine.prepare()
        try engine.start()
    }

    private func activate() throws -> AVAudioFormat {
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.record, mode: .measurement, options: [.allowBluetoothHFP])
        try audio.setActive(true)
        activated = true
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw DictationIssue.interrupted }
        return format
    }

    @available(iOS 26, *)
    private func prepareAnalyzer<M: SpeechModule>(module: M, text: KeyPath<M.Result, AttributedString>, update: @escaping @MainActor (String) -> Void, ended: @escaping @MainActor (DictationIssue?) -> Void) async throws {
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try Task.checkCancellation()
            do { try await request.downloadAndInstall() }
            catch { throw DictationIssue.unavailable }
        }
        try Task.checkCancellation()
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else { throw DictationIssue.unavailable }
        let analyzer = SpeechAnalyzer(modules: [module])
        let context = AnalysisContext()
        context.contextualStrings[.general] = Self.vocabulary
        try await analyzer.setContext(context)
        try await analyzer.prepareToAnalyze(in: format)
        try Task.checkCancellation()
        let (inputs, continuation) = AsyncThrowingStream<AnalyzerInput, Error>.makeStream(bufferingPolicy: .bufferingOldest(24))
        abort = {
            continuation.finish()
            Task { await analyzer.cancelAndFinishNow() }
        }
        try await analyzer.start(inputSequence: inputs)
        try Task.checkCancellation()
        let source = try activate()
        let bridge = try DictationAudioBridge(source: source, target: format, continuation: continuation)
        engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: source, block: bridge.receive)
        tapped = true
        endInput = {
            continuation.finish()
            Task {
                do { try await analyzer.finalizeAndFinishThroughEndOfInput() }
                catch { ended(.interrupted) }
            }
        }
        results = Task {
            var committed = ""
            do {
                for try await result in module.results {
                    try Task.checkCancellation()
                    let full = committed + String(result[keyPath: text].characters)
                    if result.isFinal { committed = full }
                    update(full)
                }
                if !Task.isCancelled { ended(nil) }
            } catch {
                if !Task.isCancelled { ended(.interrupted) }
            }
        }
    }

    private func prepareLegacy(locale: Locale, update: @escaping @MainActor (String) -> Void, ended: @escaping @MainActor (DictationIssue?) -> Void) async throws {
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else { throw DictationIssue.unavailable }
        let authorization = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        try Task.checkCancellation()
        guard authorization == .authorized else { throw DictationIssue.permission }
        guard recognizer.isAvailable else { throw DictationIssue.unavailable }
        let source = try activate()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.contextualStrings = Self.vocabulary
        engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: source, block: Self.legacyTap(request))
        tapped = true
        let recognition = recognizer.recognitionTask(with: request) { result, error in
            let words = result?.bestTranscription.formattedString
            let final = result?.isFinal == true
            let failed = error != nil
            Task { @MainActor in
                if let words { update(words) }
                if final || failed { ended(final ? nil : .interrupted) }
            }
        }
        endInput = { request.endAudio() }
        abort = { recognition.cancel() }
    }

    private nonisolated static func legacyTap(_ request: SFSpeechAudioBufferRecognitionRequest) -> AVAudioNodeTapBlock {
        { buffer, _ in request.append(buffer) }
    }

    func finish() {
        stopMicrophone()
        endInput?()
        endInput = nil
    }

    func cancel() {
        stopMicrophone()
        results?.cancel()
        results = nil
        abort?()
        abort = nil
        endInput = nil
    }

    private func stopMicrophone() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        if engine.isRunning { engine.stop() }
        if tapped { engine.inputNode.removeTap(onBus: 0); tapped = false }
        if activated { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation); activated = false }
    }
}

/// Only the serial audio tap accesses the converter. Overload ends the stream visibly instead of losing words.
@available(iOS 26, *)
nonisolated final class DictationAudioBridge: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let continuation: AsyncThrowingStream<AnalyzerInput, Error>.Continuation

    init(source: AVAudioFormat, target: AVAudioFormat, continuation: AsyncThrowingStream<AnalyzerInput, Error>.Continuation) throws {
        guard let converter = AVAudioConverter(from: source, to: target) else { throw DictationIssue.unavailable }
        self.converter = converter
        self.continuation = continuation
        converter.primeMethod = .none
    }

    func receive(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) {
        let ratio = converter.outputFormat.sampleRate / converter.inputFormat.sampleRate
        let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 1
        guard let out = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else {
            continuation.finish(throwing: DictationIssue.interrupted)
            return
        }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, state in
            state.pointee = supplied ? .noDataNow : .haveData
            defer { supplied = true }
            return supplied ? nil : buffer
        }
        if status == .error { continuation.finish(throwing: DictationIssue.interrupted); return }
        if out.frameLength > 0, case .dropped = continuation.yield(AnalyzerInput(buffer: out)) {
            continuation.finish(throwing: DictationIssue.interrupted)
        }
    }
}
