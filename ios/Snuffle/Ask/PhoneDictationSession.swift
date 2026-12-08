import AVFoundation
import Speech

/// Captures only after permissions and any language assets are ready. Neither engine has a network fallback.
@MainActor
final class PhoneDictationSession: DictationSession {
    private let meter = DictationMeter()
    var level: Double { meter.level }
    private(set) var provisional = ""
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
        engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: source, block: Self.metered(meter, tap: bridge.receive))
        tapped = true
        endInput = {
            bridge.finish()
            Task {
                do { try await analyzer.finalizeAndFinishThroughEndOfInput() }
                catch { ended(.interrupted) }
            }
        }
        results = Task { [weak self] in
            var committed = ""
            do {
                for try await result in module.results {
                    try Task.checkCancellation()
                    let segment = String(result[keyPath: text].characters)
                    self?.provisional = result.isFinal ? "" : segment
                    let full = committed + segment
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
            SFSpeechRecognizer.requestAuthorization { @Sendable status in continuation.resume(returning: status) }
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
        engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: source, block: Self.metered(meter, tap: Self.legacyTap(request)))
        tapped = true
        recognizer.queue = .main
        let recognition = recognizer.recognitionTask(with: request) { [weak self] result, error in
            if let result {
                let words = result.bestTranscription.formattedString
                self?.provisional = result.isFinal ? "" : words
                update(words)
            }
            if result?.isFinal == true { ended(nil) }
            else if error != nil { ended(.interrupted) }
        }
        endInput = { request.endAudio() }
        abort = { recognition.cancel() }
    }

    private nonisolated static func metered(_ meter: DictationMeter, tap: @escaping AVAudioNodeTapBlock) -> AVAudioNodeTapBlock {
        { buffer, time in
            meter.receive(buffer)
            tap(buffer, time)
        }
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
        if activated {
            activated = false
            // Deactivating AVAudioSession blocks the calling thread for 50–120 ms; run it off main so UI never hitches.
            Task.detached(priority: .utility) {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }
}

/// The tap and its final flush share the converter. Overload interrupts instead of silently losing words.
@available(iOS 26, *)
nonisolated final class DictationAudioBridge: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let continuation: AsyncThrowingStream<AnalyzerInput, Error>.Continuation

    private let lock = NSLock()
    private var closed = false

    init(source: AVAudioFormat, target: AVAudioFormat, continuation: AsyncThrowingStream<AnalyzerInput, Error>.Continuation) throws {
        guard let converter = AVAudioConverter(from: source, to: target) else { throw DictationIssue.unavailable }
        self.converter = converter
        self.continuation = continuation
    }

    func receive(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        let ratio = converter.outputFormat.sampleRate / converter.inputFormat.sampleRate
        let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 1
        var supplied = false
        _ = convert(capacity: capacity) { _, state in
            state.pointee = supplied ? .noDataNow : .haveData
            defer { supplied = true }
            return supplied ? nil : buffer
        }
    }

    func finish() {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        // Drain the sample-rate filter after the tap stops so the final consonant reaches the recognizer.
        while convert(capacity: 4096, input: { _, state in state.pointee = .endOfStream; return nil }) == 4096 {}
        closed = true
        continuation.finish()
    }

    private func convert(capacity: AVAudioFrameCount, input: AVAudioConverterInputBlock) -> AVAudioFrameCount {
        guard let out = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else {
            closed = true
            continuation.finish(throwing: DictationIssue.interrupted)
            return 0
        }
        var error: NSError?
        let status = converter.convert(to: out, error: &error, withInputFrom: input)
        if status == .error {
            closed = true
            continuation.finish(throwing: DictationIssue.interrupted)
            return 0
        }
        if out.frameLength > 0, case .dropped = continuation.yield(AnalyzerInput(buffer: out)) {
            closed = true
            continuation.finish(throwing: DictationIssue.interrupted)
            return 0
        }
        return out.frameLength
    }
}
