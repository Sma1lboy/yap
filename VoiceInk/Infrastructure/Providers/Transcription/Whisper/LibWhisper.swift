import Foundation
import os

#if canImport(whisper)
    import whisper
#else
    #error("Unable to import whisper module. Please check your project configuration.")
#endif

// Meet Whisper C++ constraint: Don't access from more than one thread at a time.
actor WhisperContext {
    private var context: OpaquePointer?
    private var language: String?
    private var languageCString: [CChar]?
    private var prompt: String?
    private var promptCString: [CChar]?
    private var vadModelPath: String?
    private let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "WhisperContext")

    private init() {}

    #if DEBUG
        /// A context without a model, for selfChecks that count loads.
        static func placeholder() -> WhisperContext { WhisperContext() }
    #endif

    init(context: OpaquePointer) {
        self.context = context
        preview.attach(context)
    }

    deinit {
        preview.attach(nil)
        if let context = context {
            whisper_free(context)
        }
    }

    private var transcription = ""
    /// This transcription's segments, in seconds from the start of the recording (windows and language
    /// pieces are decoded separately; their offsets are added back).
    private var segments: [TimedSegment] = []
    /// With language auto: every language this transcription was decoded in, in order, each once; and the time the
    /// detections took. Empty and 0 when the language was set.
    private var detectedLanguages: [String] = []
    private var languageDetectionTime: TimeInterval = 0

    /// What one `transcribe` produced.
    struct Transcript {
        let text: String
        /// In seconds from the start of the audio (see `segments`).
        let segments: [TimedSegment]
        /// With language auto: the languages it was decoded in and the time detecting them took (see
        /// `detectedLanguages`).
        let detectedLanguages: [String]
        let languageDetectionTime: TimeInterval
    }

    /// Stops a `transcribe` in flight: speech detection checks it between pieces of about a second, language detection
    /// before each attempt, whisper.cpp before each graph computation of a decode (`abort_callback`), and the window
    /// loop before each window. Set from any thread (a cancelled request's cancellation handler).
    final class Abort: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }
    private var abort: Abort?

    /// One whole transcription with this request's language and prompt. A single synchronous actor call, so no other
    /// request on this context can change the language or prompt between setting them and decoding, or reset the
    /// results before they're returned. Nil when whisper_full fails, `abort` is set, or the model has been released;
    /// an aborted transcription leaves the context usable for the next one. Reports its stage to
    /// `LocalModelActivity.current` (the turn's work).
    func transcribe(samples: [Float], language: String?, prompt: String?, abort: Abort? = nil) -> Transcript? {
        self.language = language
        self.prompt = prompt
        self.abort = abort
        defer { self.abort = nil }
        guard fullTranscribe(samples: samples), abort?.isSet != true else { return nil }
        return Transcript(
            text: transcription, segments: segments, detectedLanguages: detectedLanguages,
            languageDetectionTime: languageDetectionTime)
    }

    private func fullTranscribe(samples: [Float]) -> Bool {
        guard let context = context else { return false }
        transcription = ""
        segments = []
        detectedLanguages = []
        languageDetectionTime = 0
        whisper_reset_timings(context)

        let isVADEnabled = UserDefaults.standard.bool(forKey: "IsVADEnabled")
        let work = LocalModelActivity.current
        work?.stage(.speechDetection)
        let speechDetection = detectSpeech(samples)
        if abort?.isSet == true { return false }
        guard let (speech, probs) = speechDetection else {
            work?.stage(.decoding)
            return decode(samples[...], vad: isVADEnabled && vadModelPath != nil)
        }

        let windows = WhisperChunking.windows(
            speech: speech, probs: probs, total: samples.count, keepSilence: !isVADEnabled)
        logger.notice(
            "Decoding \(samples.count / WhisperChunking.sampleRate, privacy: .public)s in \(windows.count, privacy: .public) windows, VAD \(isVADEnabled, privacy: .public)"
        )
        let autoLanguage = (language ?? "auto") == "auto"
        var detections: [Int: (language: String, probability: Float)?] = [:]
        func detection(_ index: Int) -> (language: String, probability: Float)? {
            if let known = detections[index] { return known }
            let result = detectLanguage(samples[windows[index]])
            detections[index] = result
            return result
        }
        if autoLanguage { work?.stage(.languageDetection, interruptible: false) }
        // Each detection costs a full encoder pass, as much as decoding the window. When the first, middle
        // and last windows agree, decode every window in that language instead of detecting each one.
        let recordingLanguage =
            autoLanguage
            ? WhisperChunking.sharedLanguage(
                WhisperChunking.canaries(windows.count).map(detection), threshold: Self.singleLanguageThreshold)
            : nil
        for (index, window) in windows.enumerated() {
            if abort?.isSet == true { return false }
            if autoLanguage && recordingLanguage == nil { work?.stage(.languageDetection, interruptible: false) }
            let runs: [(range: Range<Int>, language: String)]
            if let recordingLanguage {
                runs = [(window, recordingLanguage)]
            } else if autoLanguage {
                runs = WhisperChunking.mergeRuns(languagePieces(samples, window, probs, known: detection(index)))
            } else {
                runs = []
            }
            if runs.count > 1 {
                logger.notice("Mixed-language window: \(runs.map(\.language).joined(separator: ","), privacy: .public)")
            }
            if abort?.isSet == true { return false }
            work?.stage(.decoding)
            if runs.isEmpty {
                guard decode(samples[window], vad: false) else { return false }
            }
            for run in runs {
                guard decode(samples[run.range], vad: false, language: run.language) else { return false }
            }
        }
        segments = TimedSegments.snapToSpeech(segments, speech: speech)
        return true
    }

    /// Clean single-language windows detect at p > 0.99; a window holding an English stretch followed
    /// by a Chinese one measured p = 0.56.
    private static let mixedLanguageThreshold: Float = 0.8
    /// Canary windows must all be this sure before the rest of the recording skips detection.
    private static let singleLanguageThreshold: Float = 0.95
    private static let minLanguagePiece = 6 * WhisperChunking.sampleRate

    /// Whisper decodes a window in one language, so a window holding an English stretch and a Chinese
    /// one came out entirely in English with the Chinese translated (upstream #940 / #914). An ambiguous
    /// window is halved at its quietest moment until each piece is confident or ~6 s long. A confident
    /// window is decoded with the detected language rather than letting whisper_full detect it again.
    /// Empty when detection fails; the caller then decodes with the configured language.
    private func languagePieces(
        _ samples: [Float], _ range: Range<Int>, _ probs: [Float],
        known: (language: String, probability: Float)?? = nil
    ) -> [(range: Range<Int>, language: String)] {
        guard let (language, probability) = known ?? detectLanguage(samples[range]) else { return [] }
        let quarter = range.count / 4
        guard probability < Self.mixedLanguageThreshold, range.count >= 2 * Self.minLanguagePiece,
            let middle = WhisperChunking.quietestPoint(
                probs, in: (range.lowerBound + quarter)..<(range.upperBound - quarter))
        else { return [(range, language)] }

        let left = languagePieces(samples, range.lowerBound..<middle, probs)
        let right = languagePieces(samples, middle..<range.upperBound, probs)
        return left.isEmpty || right.isEmpty ? [(range, language)] : left + right
    }

    /// Nil when it fails, or when the transcription was cancelled (one attempt is an encoder pass whisper.cpp can't
    /// stop, so the flag is checked before each).
    private func detectLanguage(_ samples: ArraySlice<Float>) -> (language: String, probability: Float)? {
        guard let context, abort?.isSet != true else { return nil }
        let start = ProcessInfo.processInfo.systemUptime
        defer { languageDetectionTime += ProcessInfo.processInfo.systemUptime - start }
        let threads = Int32(max(1, min(8, cpuCount() - 2)))
        let melStatus = samples.withUnsafeBufferPointer {
            whisper_pcm_to_mel(context, $0.baseAddress, Int32($0.count), threads)
        }
        guard melStatus == 0 else { return nil }
        var probabilities = [Float](repeating: 0, count: Int(whisper_lang_max_id()) + 1)
        let id = whisper_lang_auto_detect(context, 0, threads, &probabilities)
        guard id >= 0, let name = whisper_lang_str(id) else { return nil }
        return (String(cString: name), probabilities[Int(id)])
    }

    /// Speech ranges in samples plus Silero's per-window speech probabilities. Nil when the VAD model is
    /// unavailable, detection fails, or `abort` was set.
    ///
    /// The probabilities are computed a piece (`speechPieceSamples`) at a time, so a cancel stops between pieces:
    /// whisper.cpp has no abort callback for VAD, and one call over a whole recording took 0.14 s for 65 s of audio
    /// on an idle Mac but 86 s in one slowed-down run. Silero keeps an LSTM state from window to window;
    /// `whisper_vad_detect_speech_no_reset` carries it across calls, and with pieces a whole number of windows long
    /// only the last window is zero-padded, as in one call, so the probabilities are the same ones. whisper.cpp
    /// only turns the probabilities of its last call into segments, so `WhisperSpeechSegments` does that for the
    /// joined ones, the same way.
    private func detectSpeech(_ samples: [Float]) -> ([Range<Int>], [Float])? {
        guard let vadModelPath, let vctx = whisper_vad_init_from_file_with_params(vadModelPath, Self.vadContextParams())
        else { return nil }
        defer { whisper_vad_free(vctx) }
        let started = ProcessInfo.processInfo.systemUptime
        let params = vadParams()

        let centiseconds: [(start: Int64, end: Int64)]
        let probs: [Float]
        if samples.count > Self.speechPieceSamples, let (pieceProbs, window) = speechProbabilities(vctx, samples) {
            probs = pieceProbs
            centiseconds = WhisperSpeechSegments.segments(probs: probs, window: window, params: .init(params))
        } else {
            if abort?.isSet == true { return nil }
            // Up to one piece of audio (or a window that doesn't divide a piece): one call, as before.
            guard samples.withUnsafeBufferPointer({ whisper_vad_detect_speech(vctx, $0.baseAddress, Int32($0.count)) }),
                let segments = whisper_vad_segments_from_probs(vctx, params)
            else { return nil }
            defer { whisper_vad_free_segments(segments) }
            probs = Array(UnsafeBufferPointer(start: whisper_vad_probs(vctx), count: Int(whisper_vad_n_probs(vctx))))
            centiseconds = (0..<whisper_vad_segments_n_segments(segments)).map {
                (
                    Int64(whisper_vad_segments_get_segment_t0(segments, $0)),
                    Int64(whisper_vad_segments_get_segment_t1(segments, $0))
                )
            }
        }
        // With the thread's QoS class and the thermal state: one run took 600 times as long as usual (M4.3).
        logger.notice(
            "Speech detection: \(samples.count / WhisperChunking.sampleRate, privacy: .public)s of audio in \(String(format: "%.3f", ProcessInfo.processInfo.systemUptime - started), privacy: .public)s, QoS \(qos_class_self().rawValue, privacy: .public), thermal \(ProcessInfo.processInfo.thermalState.rawValue, privacy: .public)"
        )

        // Segment times are centiseconds.
        let perCs = WhisperChunking.sampleRate / 100
        let speech = centiseconds.map { segment in
            let t0 = Int(segment.start) * perCs
            let t1 = Int(segment.end) * perCs
            return min(t0, samples.count)..<min(max(t0, t1), samples.count)
        }
        return (speech, probs)
    }

    /// One thread instead of whisper.cpp's default four: Silero's graph is tiny (one 512-sample window at a time),
    /// so the threads mostly wait for each other. Same probabilities to the bit (`speechDetectionParity` compares
    /// against a default four-thread call), 0.11 s instead of 0.15 s for 65 s of audio, and 0.46 s instead of
    /// 0.88-1.09 s when the process runs at background QoS.
    private static func vadContextParams() -> whisper_vad_context_params {
        var params = whisper_vad_default_context_params()
        params.n_threads = 1
        return params
    }

    /// About a second of audio: 32 of Silero v5's 512-sample windows.
    private static let speechPieceSamples = 16_384

    /// Silero's probabilities for `samples`, one piece at a time with the state carried across (see `detectSpeech`),
    /// and its window in samples. Nil when `abort` was set, a call failed, or the window doesn't divide a piece
    /// (Silero's window isn't exposed; the first piece's count of probabilities tells it), after which the caller
    /// does it in one call.
    private func speechProbabilities(_ vctx: OpaquePointer, _ samples: [Float]) -> (probs: [Float], window: Int)? {
        whisper_vad_reset_state(vctx)
        var probs: [Float] = []
        var window = 0
        var start = 0
        while start < samples.count {
            if abort?.isSet == true { return nil }
            let end = min(start + Self.speechPieceSamples, samples.count)
            let detected = samples.withUnsafeBufferPointer {
                whisper_vad_detect_speech_no_reset(vctx, $0.baseAddress! + start, Int32(end - start))
            }
            let count = Int(whisper_vad_n_probs(vctx))
            guard detected, count > 0 else { return nil }
            if start == 0 {
                guard Self.speechPieceSamples % count == 0 else { return nil }
                window = Self.speechPieceSamples / count
                probs.reserveCapacity(samples.count / window + 1)
            }
            probs.append(contentsOf: UnsafeBufferPointer(start: whisper_vad_probs(vctx), count: count))
            start = end
        }
        return (probs, window)
    }

    #if DEBUG
        /// `make lifecycle-check`: speech detection a piece at a time against one whisper.cpp call over the same audio.
        /// Probabilities must be bit for bit the same, and the segments (centiseconds) the same as
        /// `whisper_vad_segments_from_probs` makes from the one call's.
        func speechDetectionParity(_ samples: [Float]) -> [String: Any] {
            guard let vadModelPath,
                let whole = whisper_vad_init_from_file_with_params(vadModelPath, whisper_vad_default_context_params()),
                let pieces = whisper_vad_init_from_file_with_params(vadModelPath, Self.vadContextParams())
            else { return ["ok": false, "error": "no VAD model"] }
            defer {
                whisper_vad_free(whole)
                whisper_vad_free(pieces)
            }
            let params = vadParams()
            guard samples.withUnsafeBufferPointer({ whisper_vad_detect_speech(whole, $0.baseAddress, Int32($0.count)) }),
                let native = whisper_vad_segments_from_probs(whole, params)
            else { return ["ok": false, "error": "whole call failed"] }
            defer { whisper_vad_free_segments(native) }
            let wholeProbs = Array(UnsafeBufferPointer(start: whisper_vad_probs(whole), count: Int(whisper_vad_n_probs(whole))))
            let nativeSegments = (0..<whisper_vad_segments_n_segments(native)).map {
                [Int64(whisper_vad_segments_get_segment_t0(native, $0)), Int64(whisper_vad_segments_get_segment_t1(native, $0))]
            }
            guard let (pieceProbs, window) = speechProbabilities(pieces, samples) else {
                return ["ok": false, "error": "pieces failed"]
            }
            let swiftSegments = WhisperSpeechSegments.segments(probs: pieceProbs, window: window, params: .init(params))
                .map { [$0.start, $0.end] }
            let probsEqual =
                wholeProbs.count == pieceProbs.count
                && zip(wholeProbs, pieceProbs).allSatisfy { $0.bitPattern == $1.bitPattern }
            return [
                "ok": probsEqual && swiftSegments == nativeSegments, "probs": wholeProbs.count, "window": window,
                "probsEqual": probsEqual, "segmentCount": nativeSegments.count,
                "segmentsEqual": swiftSegments == nativeSegments,
            ]
        }
    #endif

    private func vadParams() -> whisper_vad_params {
        var vadParams = whisper_vad_default_params()
        vadParams.threshold = 0.50
        vadParams.min_speech_duration_ms = 250
        vadParams.min_silence_duration_ms = 100
        vadParams.max_speech_duration_s = Float.greatestFiniteMagnitude
        vadParams.speech_pad_ms = 30
        vadParams.samples_overlap = 0.1
        return vadParams
    }

    /// `language` overrides the configured one (used with a language already detected for this audio).
    private func decode(_ samples: ArraySlice<Float>, vad: Bool, language: String? = nil) -> Bool {
        guard let context = context else { return false }

        let maxThreads = max(1, min(8, cpuCount() - 2))
        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)

        let selectedLanguage = language ?? self.language ?? "auto"
        if selectedLanguage != "auto" {
            languageCString = Array(selectedLanguage.utf8CString)
            params.language = languageCString?.withUnsafeBufferPointer { ptr in
                ptr.baseAddress
            }
        } else {
            languageCString = nil
            params.language = nil
        }

        if prompt != nil {
            promptCString = Array(prompt!.utf8CString)
            params.initial_prompt = promptCString?.withUnsafeBufferPointer { ptr in
                ptr.baseAddress
            }
        } else {
            promptCString = nil
            params.initial_prompt = nil
        }

        // whisper.cpp otherwise feeds each 30 s window's decoded text into the next window, so one
        // repeating window repeats until the end of long recordings. Give the context budget only to
        // the prompt (plus the <|prev|> token) and repeat it in every window, leaving none for decoded text.
        params.n_max_text_ctx = 0
        if let prompt, !prompt.isEmpty {
            var tokens = [whisper_token](repeating: 0, count: 512)
            let tokenCount = whisper_tokenize(context, prompt, &tokens, Int32(tokens.count))
            // A negative count means the prompt needs that many tokens; whisper.cpp keeps its tail.
            let promptTokenCount = abs(tokenCount)
            if promptTokenCount > 0 {
                params.carry_initial_prompt = true
                params.n_max_text_ctx = promptTokenCount + 1
            }
        }

        params.print_realtime = true
        params.print_progress = false
        params.print_timestamps = true
        params.print_special = false
        params.translate = false
        params.n_threads = Int32(maxThreads)
        params.offset_ms = 0
        params.no_context = true
        params.single_segment = false
        params.temperature = 0.2

        if vad, let vadModelPath = self.vadModelPath {
            params.vad = true
            params.vad_model_path = (vadModelPath as NSString).utf8String
            params.vad_params = vadParams()
        } else {
            params.vad = false
        }
        if let abort {
            params.abort_callback = { userData in
                guard let userData else { return false }
                return Unmanaged<Abort>.fromOpaque(userData).takeUnretainedValue().isSet
            }
            params.abort_callback_user_data = Unmanaged.passUnretained(abort).toOpaque()
        }

        var success = true
        samples.withUnsafeBufferPointer { samplesBuffer in
            if whisper_full(context, params, samplesBuffer.baseAddress, Int32(samplesBuffer.count)) != 0 {
                logger.error("❌ Failed to run whisper_full. VAD enabled: \(params.vad, privacy: .public)")
                success = false
            }
        }

        languageCString = nil
        promptCString = nil

        if success {
            let count = whisper_full_n_segments(context)
            for i in 0..<count {
                let text = String(cString: whisper_full_get_segment_text(context, i))
                transcription += text
                // Slices keep the recording's indices, so startIndex is this slice's offset. With whisper's own
                // VAD (the whole recording in one call) times are already mapped back to the original audio.
                segments.append(
                    TimedSegments.fromWhisper(
                        t0: whisper_full_get_segment_t0(context, i), t1: whisper_full_get_segment_t1(context, i),
                        text: text, offsetSamples: samples.startIndex, sliceSamples: samples.count))
            }
            // Under auto: the language this piece came out in, whether detected above or by whisper_full itself.
            if count > 0, (self.language ?? "auto") == "auto",
                let decoded = selectedLanguage != "auto"
                    ? selectedLanguage : whisper_lang_str(whisper_full_lang_id(context)).map({ String(cString: $0) }),
                !detectedLanguages.contains(decoded)
            {
                detectedLanguages.append(decoded)
            }
        }
        return success
    }

    // MARK: - Live preview (WhisperLivePreview)

    /// Previews run outside the actor on their own whisper_state (states on one context are independent in
    /// whisper.cpp), so the final transcription never queues behind one. The lock is held for a whole preview
    /// decode; releasing the model raises the abort flag and takes the lock first, so the context is never freed
    /// under a running preview.
    final class PreviewSlot: @unchecked Sendable {
        private let lock = NSLock()
        private let abortFlag = AbortFlag()
        private var context: OpaquePointer?
        private var state: OpaquePointer?

        /// `isSet` aborts the decode in flight. `closed` keeps new decodes from starting (and from clearing
        /// `isSet`) once a recording has stopped; checked and cleared in one step so stop can't be undone by a
        /// decode that was about to begin.
        final class AbortFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            private var closed = true
            var isSet: Bool {
                get { lock.withLock { value } }
                set { lock.withLock { value = newValue } }
            }
            func begin() -> Bool { lock.withLock { if closed { return false }; value = false; return true } }
            func setClosed(_ closed: Bool) { lock.withLock { self.closed = closed; if closed { value = true } } }
        }

        func attach(_ context: OpaquePointer?) {
            abortFlag.isSet = true
            lock.withLock {
                if let state { whisper_free_state(state) }
                state = nil
                self.context = context
            }
        }

        /// Lets decodes run (a recording started).
        func open() {
            abortFlag.setClosed(false)
        }

        /// Stops a decode in flight (whisper.cpp checks the flag between steps) and refuses new ones.
        func close() {
            abortFlag.setClosed(true)
        }

        /// Closes and frees the preview state. Waits for an aborted decode to return.
        func releaseState() {
            close()
            lock.withLock {
                if let state { whisper_free_state(state) }
                state = nil
            }
        }

        /// One quick decode for the recorder: greedy, no temperature fallback, no timestamps, one segment, a
        /// token cap, abortable. `language` nil = detect; the detected language is returned so later previews
        /// skip detection. No initial prompt: the app's zh prompt made previews repeat "好,好,好". Nil when
        /// closed, aborted, failed or no model is attached.
        func transcribe(_ samples: [Float], language: String?) -> (text: String, language: String)? {
            guard !samples.isEmpty else { return nil }
            return lock.withLock { () -> (text: String, language: String)? in
                guard let context, abortFlag.begin() else { return nil }
                if state == nil { state = whisper_init_state(context) }
                guard let state else { return nil }

                var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
                params.print_realtime = false
                params.print_progress = false
                params.print_timestamps = false
                params.no_timestamps = true
                params.no_context = true
                params.single_segment = true
                params.temperature = 0
                params.temperature_inc = 0
                // Speech runs at most ~6 tokens a second; the cap stops a repetition loop early.
                params.max_tokens = Int32(samples.count * 8 / 16_000 + 16)
                params.n_threads = Int32(max(1, min(8, cpuCount() - 2)))
                params.abort_callback = { userData in
                    guard let userData else { return false }
                    return Unmanaged<AbortFlag>.fromOpaque(userData).takeUnretainedValue().isSet
                }
                params.abort_callback_user_data = Unmanaged.passUnretained(abortFlag).toOpaque()

                let languageC = language.map { Array($0.utf8CString) }
                let status = languageC.withOptionalBufferPointer { languagePointer in
                    params.language = languagePointer
                    return samples.withUnsafeBufferPointer {
                        whisper_full_with_state(context, state, params, $0.baseAddress, Int32($0.count))
                    }
                }
                guard status == 0, !abortFlag.isSet else { return nil }
                let text = (0..<whisper_full_n_segments_from_state(state))
                    .map { String(cString: whisper_full_get_segment_text_from_state(state, $0)) }
                    .joined()
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let detected = whisper_lang_str(whisper_full_lang_id_from_state(state)).map { String(cString: $0) }
                return (text, language ?? detected ?? "auto")
            }
        }
    }

    nonisolated let preview = PreviewSlot()

    static func createContext(path: String) async throws -> WhisperContext {
        let whisperContext = WhisperContext()
        try await whisperContext.initializeModel(path: path)

        // Load VAD model from bundle resources
        let vadModelPath = await VADModelManager.shared.getModelPath()
        await whisperContext.setVADModelPath(vadModelPath)

        return whisperContext
    }

    private func initializeModel(path: String) throws {
        var params = whisper_context_default_params()
        #if targetEnvironment(simulator)
            params.use_gpu = false
            logger.info("Running on the simulator, using CPU")
        #else
            params.flash_attn = true  // Enable flash attention for Metal
            logger.info("Flash attention enabled for Metal")
        #endif

        let context = whisper_init_from_file_with_params(path, params)
        if let context {
            self.context = context
            preview.attach(context)
        } else {
            logger.error("❌ Couldn't load model at \(path, privacy: .public)")
            throw VoiceInkEngineError.modelLoadFailed
        }
    }

    private func setVADModelPath(_ path: String?) {
        self.vadModelPath = path
        if path != nil {
            logger.info("VAD model loaded from bundle resources")
        }
    }

    func releaseResources() {
        preview.attach(nil)
        if let context = context {
            whisper_free(context)
            self.context = nil
        }
        languageCString = nil
    }
}

fileprivate func cpuCount() -> Int {
    ProcessInfo.processInfo.processorCount
}

extension Optional where Wrapped == [CChar] {
    /// Calls `body` with a pointer to the array's storage, or nil.
    fileprivate func withOptionalBufferPointer<R>(_ body: (UnsafePointer<CChar>?) -> R) -> R {
        switch self {
        case .some(let array): return array.withUnsafeBufferPointer { body($0.baseAddress) }
        case .none: return body(nil)
        }
    }
}

extension WhisperSpeechSegments.Params {
    fileprivate init(_ params: whisper_vad_params) {
        self.init(
            threshold: params.threshold, minSpeechDurationMs: Int(params.min_speech_duration_ms),
            minSilenceDurationMs: Int(params.min_silence_duration_ms), maxSpeechDurationS: params.max_speech_duration_s,
            speechPadMs: Int(params.speech_pad_ms))
    }
}
