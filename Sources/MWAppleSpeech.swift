import AVFoundation
import Accelerate
import Foundation
import Speech

// No microphone, cloud recognition, or export files. Decode the exact same
// in-memory snapshot the session read while the message was visible.
enum LocalSpeechError: String, Error {
    case oldSystem = "Apple transcription requires macOS 26 or later."
    case unavailable = "Apple Speech is unavailable on this Mac. Try again later."
    case unsupported = "Apple Speech doesn’t support this language on this Mac. Try another language from the message menu."
    case missing = "Apple speech model missing. Allow downloads in Automatic Transcription."
    case installation = "Couldn’t install the Apple speech model. Check your connection and storage."
    case audio = "Couldn’t decode this voice note."
    case whisperModel = "Couldn’t load the Whisper model. Choose Automatic in transcription settings."
    case whisperEmpty = "Whisper recognized no words. Try another language from the message menu."
    case whisperFailed = "Whisper couldn’t transcribe this recording."
    case empty = "Apple recognized no words. Try another language from the message menu."
    case failed = "Apple Speech couldn’t transcribe this recording."
}

func decodeVoice(_ audio: Data) throws -> Data {
    // The synthetic demo doesn't link the WhatsApp engine.
    typealias Decode = @convention(c) (UnsafePointer<UInt8>?, Int, UnsafeMutablePointer<Int>) -> UnsafeMutablePointer<Float>?
    typealias Release = @convention(c) (UnsafeMutablePointer<Float>, Int) -> Void
    let symbols = UnsafeMutableRawPointer(bitPattern: -2) // Darwin RTLD_DEFAULT
    guard let read = dlsym(symbols, "mw_decode_voice_bytes"),
          let free = dlsym(symbols, "mw_free_voice") else { throw LocalSpeechError.audio }
    let decode = unsafeBitCast(read, to: Decode.self)
    let release = unsafeBitCast(free, to: Release.self)
    var count = 0
    let frames = audio.withUnsafeBytes { decode($0.bindMemory(to: UInt8.self).baseAddress, $0.count, &count) }
    guard let frames else { throw LocalSpeechError.audio }
    guard count > 0, count <= 48_000 * 3600 else {
        release(frames, count)
        throw LocalSpeechError.audio
    }
    return Data(bytesNoCopy: frames, count: count * MemoryLayout<Float>.stride,
                deallocator: .custom { pointer, size in
                    release(pointer.assumingMemoryBound(to: Float.self), size / MemoryLayout<Float>.stride)
                })
}

final class VoiceInput: @unchecked Sendable {
    // The analyzer pulls one half-second buffer at a time. The Opus
    // decoder returns mono Float32 at 48 kHz. Choose a compatible speech
    // format with an integer rate ratio, then filter before decimating.
    private let samples: Data
    private let format: AVAudioFormat
    private let factor: Int
    private let kernel: [Float]
    private var offset = 0

    static func supports(_ format: AVAudioFormat) -> Bool {
        format.channelCount == 1 && [.pcmFormatFloat32, .pcmFormatInt16].contains(format.commonFormat)
            && (8_000...48_000).contains(format.sampleRate)
            && 48_000.0.truncatingRemainder(dividingBy: format.sampleRate) == 0
    }

    init(_ samples: Data, format: AVAudioFormat) throws {
        guard !samples.isEmpty, samples.count.isMultiple(of: MemoryLayout<Float>.stride),
              Self.supports(format) else { throw LocalSpeechError.audio }
        self.samples = samples
        self.format = format
        let ratio = Int(48_000 / format.sampleRate)
        factor = ratio
        if ratio == 1 { kernel = [1]; return }
        // Windowed sinc with unity gain and a transition band below Nyquist.
        let half = 16 * ratio
        let cutoff = 0.45 / Double(ratio)
        let taps = (-half...half).map { i -> Double in
            let angle = Double.pi * Double(i)
            let window = 0.5 + 0.5 * cos(angle / Double(half))
            return i == 0 ? 2 * cutoff : window * sin(2 * cutoff * angle) / angle
        }
        let gain = taps.reduce(0, +)
        kernel = taps.map { Float($0 / gain) }
    }

    func nextBuffer() throws -> AVAudioPCMBuffer? {
        try Task.checkCancellation()
        let stride = MemoryLayout<Float>.stride
        let total = samples.count / stride
        guard offset < total else { return nil }
        let frames = min(Int(format.sampleRate / 2), (total - offset + factor - 1) / factor)
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))
        else { throw LocalSpeechError.audio }
        output.frameLength = AVAudioFrameCount(frames)
        // Center each filter window on its input frame. Re-read the margins
        // at chunk boundaries and zero-pad only the two ends of the note.
        let start = offset - kernel.count / 2
        let low = max(0, start)
        var input = [Float](repeating: 0, count: (frames - 1) * factor + kernel.count)
        let high = min(total, start + input.count)
        input.withUnsafeMutableBytes { dest in
            samples.withUnsafeBytes { source in
                dest.baseAddress!.advanced(by: (low - start) * stride).copyMemory(
                    from: source.baseAddress!.advanced(by: low * stride), byteCount: (high - low) * stride)
            }
        }
        var mono = [Float](repeating: 0, count: frames)
        vDSP_desamp(input, factor, kernel, &mono, vDSP_Length(frames), vDSP_Length(kernel.count))
        if let channel = output.floatChannelData?[0] {
            channel.update(from: mono, count: frames)
        } else if let channel = output.int16ChannelData?[0] {
            for i in 0..<frames { channel[i] = Int16(max(-1, min(1, mono[i])) * 32_767) }
        } else { throw LocalSpeechError.audio }
        offset += frames * factor
        return output
    }
}

// Combine independent evidence, keyed by spoken language. Locale variants
// like he-US and he-IL share a score, but the chosen recognizer retains its
// regional settings. Apple confidence is a tie-breaker, not a probability.
struct VoiceLanguageScores {
    let whisper: [String: Double]
    let hint: Locale?
    let fallback: Locale

    static func code(_ locale: Locale) -> String {
        locale.language.languageCode?.identifier ?? ""
    }

    func score(_ language: String, apple: Double = 0) -> Double {
        let acoustic = whisper[language, default: 0]
        let context = hint.map(Self.code) == language ? 0.17 : 0
        let prior = Self.code(fallback) == language ? 0.03 : 0
        return 0.60 * acoustic + 0.20 * apple + context + prior
    }

    // Ignore a diffuse guess on noise or very short audio. Otherwise consider
    // all Whisper languages, including ones absent from the Mac's preferences.
    var ranked: [String] {
        guard (whisper.values.max() ?? 0) >= 0.20 else { return [] }
        return whisper.keys.sorted {
            let lhs = score($0), rhs = score($1)
            return lhs == rhs ? $0 < $1 : lhs > rhs
        }
    }

    func locale(for code: String) -> Locale {
        if let hint, Self.code(hint) == code { return hint }
        if Self.code(fallback) == code { return fallback }
        return Locale(identifier: code)
    }
}

// Local language identification always uses the shipped multilingual model.
// A custom transcription model can be fine-tuned to always predict one language.
enum VoiceWhisper {
    static func pcm(_ samples: Data, detectOnly: Bool) throws -> Data {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)
        else { throw LocalSpeechError.audio }
        let data = detectOnly ? samples.prefix(30 * 48_000 * MemoryLayout<Float>.stride) : samples
        let input = try VoiceInput(data, format: format)
        var pcm = Data(capacity: data.count / 3 + MemoryLayout<Float>.stride)
        while let buffer = try input.nextBuffer() {
            guard let channel = buffer.floatChannelData?[0] else { throw LocalSpeechError.audio }
            pcm.append(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        }
        return pcm
    }

    static func languageProbabilities(_ model: MWWhisper, pcm: Data) async throws -> [String: Double] {
        try Task.checkCancellation()
        let probabilities = await withTaskCancellationHandler {
            model.probabilities(pcm)?.mapValues { $0.doubleValue } ?? [:]
        } onCancel: { model.cancel() }
        try Task.checkCancellation()
        return probabilities
    }

    static func transcript(_ model: MWWhisper, pcm: Data, locale: Locale) async throws -> String {
        try Task.checkCancellation()
        let result = await withTaskCancellationHandler {
            model.transcribe(pcm, language: VoiceLanguageScores.code(locale))
        } onCancel: { model.cancel() }
        try Task.checkCancellation()
        guard let result else { throw LocalSpeechError.whisperFailed }
        guard MWVoiceHasWords(result) else { throw LocalSpeechError.whisperEmpty }
        return result
    }
}

@available(macOS 26, *)
enum LocalSpeech {
    private static func supportedLocales() async -> [Locale] {
        var values = await DictationTranscriber.supportedLocales
        if SpeechTranscriber.isAvailable { values += await SpeechTranscriber.supportedLocales }
        return values
    }

    private static func installedLocales() async -> [Locale] {
        var values = await DictationTranscriber.installedLocales
        if SpeechTranscriber.isAvailable { values += await SpeechTranscriber.installedLocales }
        return values
    }

    static func locales() async -> [String] {
        let supported = await supportedLocales()
        return Array(Set(supported.map { $0.identifier(.bcp47) })).sorted()
    }

    private static func sameLanguage(_ candidate: Locale, _ target: Locale) -> Bool {
        target.language.languageCode != nil && candidate.language.languageCode == target.language.languageCode
            && candidate.language.script == target.language.script
    }

    // Chat text usually identifies a language or script, not a regional
    // dialect. Prefer installed assets, then the user's matching region.
    static func contextLocale(_ hint: Locale, fallback: Locale, preferences: [String],
                              installed: [Locale], supported: [Locale]) -> Locale? {
        let likely = Locale(identifier: hint.language.maximalIdentifier)
        let preferred = [hint, fallback] + preferences.map { Locale(identifier: $0) } + [likely]
        for group in [installed, supported] {
            let matches = group.filter { sameLanguage($0, hint) }
            guard !matches.isEmpty else { continue }
            for locale in preferred where sameLanguage(locale, hint) {
                if let region = locale.region, let match = matches.first(where: { $0.region == region }) {
                    return match
                }
            }
            return matches.min { $0.identifier < $1.identifier }
        }
        return nil
    }

    static func contextLocale(_ hint: Locale, fallback: Locale, installed: [Locale]) async throws -> Locale {
        let supported = await supportedLocales()
        guard let locale = contextLocale(hint, fallback: fallback, preferences: Locale.preferredLanguages,
                                         installed: installed, supported: supported) else {
            throw supported.isEmpty && installed.isEmpty ? LocalSpeechError.unavailable : LocalSpeechError.unsupported
        }
        return locale
    }

    static func modules(locale: Locale, allowDownload: Bool) async throws -> [any SpeechModule] {
        var candidates: [any SpeechModule] = []
        if SpeechTranscriber.isAvailable, let speech = await SpeechTranscriber.supportedLocale(equivalentTo: locale),
           sameLanguage(speech, locale) {
            var preset = SpeechTranscriber.Preset.transcription
            preset.attributeOptions.insert(.transcriptionConfidence)
            candidates.append(SpeechTranscriber(locale: speech, preset: preset))
        }
        if let dictation = await DictationTranscriber.supportedLocale(equivalentTo: locale),
           sameLanguage(dictation, locale) {
            var preset = DictationTranscriber.Preset.longDictation
            preset.attributeOptions.insert(.transcriptionConfidence)
            candidates.append(DictationTranscriber(locale: dictation, preset: preset))
        }
        // Prefer already-installed models. Never install another language
        // or release a language reserved by a different user setting.
        var installed: [any SpeechModule] = []
        var downloadable: (any SpeechModule)?
        for candidate in candidates {
            try Task.checkCancellation()
            let status = await AssetInventory.status(forModules: [candidate])
            if status == .installed { installed.append(candidate); continue }
            if status != .unsupported && downloadable == nil { downloadable = candidate }
        }
        if !installed.isEmpty { return installed }
        guard let choice = downloadable else {
            if candidates.isEmpty, await locales().isEmpty { throw LocalSpeechError.unavailable }
            throw LocalSpeechError.unsupported
        }
        guard allowDownload else { throw LocalSpeechError.missing }
        try Task.checkCancellation()
        do {
            let request = try await AssetInventory.assetInstallationRequest(supporting: [choice])
            try Task.checkCancellation()
            try await request?.downloadAndInstall()
            guard await AssetInventory.status(forModules: [choice]) == .installed else {
                throw LocalSpeechError.installation
            }
            return [choice]
        } catch {
            try Task.checkCancellation()
            throw LocalSpeechError.installation
        }
    }

    // A preferred language may carry the Mac's region (e.g. he-US), while
    // the only available speech model for that language is regional (he-IL).
    static func alternatives(to primary: Locale, preferences: [String], installed: [Locale]) -> [Locale] {
        var used = Set([primary.language.languageCode])
        var matches: [Locale] = []
        for identifier in preferences {
            let preferred = Locale(identifier: identifier)
            guard let code = preferred.language.languageCode, used.insert(code).inserted else { continue }
            let matching = installed.filter { sameLanguage($0, preferred) }
            if let choice = matching.first(where: { $0.region == preferred.region }) ?? matching.first {
                matches.append(choice)
                if matches.count == 2 { break }
            }
        }
        return matches
    }

    // Apple reports confidence on attributed ranges. Weight by recognized
    // letters so punctuation, whitespace and how the model splits runs don't
    // skew the comparison. Missing confidence is not a score of zero.
    struct Transcript {
        var text = ""
        var language = ""
        private var letters = 0
        private var scored = 0
        private var total = 0.0

        mutating func append(_ value: AttributedString) {
            text += String(value.characters)
            for run in value.runs {
                let count = value[run.range].characters.reduce(0) { $0 + ($1.isLetter ? 1 : 0) }
                letters += count
                if let confidence = run.transcriptionConfidence, (0...1).contains(confidence) {
                    total += confidence * Double(count)
                    scored += count
                }
            }
        }

        var confidence: Double? {
            guard scored > 0, scored * 2 >= letters else { return nil }
            return total / Double(scored)
        }

        func enoughSpeech(hasContext: Bool) -> Bool {
            guard scored >= (hasContext ? 8 : 4) else { return false }
            // Longer unsegmented text can be speech in scripts without spaces.
            return scored >= 10 || text.split(whereSeparator: { !$0.isLetter }).count >= 2
        }
    }

    // The first probe is the chat hint or configured default. Speech-model
    // scores are a heuristic, not language probabilities. Require both enough
    // speech and a clear lead before replacing a plausible transcript.
    static func bestProbe(_ probes: [Transcript?], hasContext: Bool) -> Int? {
        guard !probes.isEmpty else { return nil }
        let primary = probes[0]
        var winner: Int? = primary == nil ? nil : 0
        if primary != nil && primary?.confidence == nil { return 0 }
        let minimum = max(hasContext ? 0.78 : 0.60,
                          (primary?.confidence ?? 0) + (hasContext ? 0.18 : 0.10))
        var best = -1.0
        for i in probes.indices.dropFirst() {
            guard let other = probes[i] else { continue }
            if primary == nil && !hasContext && winner == nil { winner = i }
            guard other.enoughSpeech(hasContext: hasContext),
                  let score = other.confidence, score >= minimum, score > best else { continue }
            winner = i
            best = score
        }
        return winner
    }

    static func weightedProbe(_ probes: [Transcript?], locales: [Locale],
                              scores: VoiceLanguageScores) -> Int? {
        var best: Int?
        var highest = -1.0
        for i in probes.indices {
            let confidence = probes[i].flatMap { $0.enoughSpeech(hasContext: false) ? $0.confidence : nil }
            let score = scores.score(VoiceLanguageScores.code(locales[i]), apple: confidence ?? 0)
            if score > highest { best = i; highest = score }
        }
        return best
    }

    static func run(_ samples: Data, target: inout Locale, scores: VoiceLanguageScores,
                    allowDownload: Bool, tryOtherLanguages: Bool) async throws -> Transcript {
        let fallback = scores.fallback
        let ranked = scores.ranked
        let hasContext = scores.hint != nil || !ranked.isEmpty
        var others: [Locale] = []
        if tryOtherLanguages {
            let installed = await installedLocales()
            try Task.checkCancellation()
            if hasContext {
                target = try await contextLocale(target, fallback: fallback, installed: installed)
            } else if let local = contextLocale(target, fallback: fallback, preferences: Locale.preferredLanguages,
                                                installed: installed, supported: []) {
                target = local
            }
            // Even perfect Apple confidence adds at most 0.20. Skip extra
            // recognizers when no other language could change the decision.
            let candidates = ranked.dropFirst().prefix(while: { scores.score(ranked[0]) - scores.score($0) <= 0.20 })
            let preferences = ranked.isEmpty ? [fallback.identifier] + Locale.preferredLanguages :
                candidates.map { scores.locale(for: $0).identifier }
            others = alternatives(to: target, preferences: preferences, installed: installed)
        }
        try Task.checkCancellation()
        let initial: [any SpeechModule]
        do {
            initial = try await modules(locale: target, allowDownload: allowDownload)
        } catch let problem as LocalSpeechError {
            try Task.checkCancellation()
            // A missing chat language needs a targeted error. With no hint
            // we can still use an installed preferred language instead.
            guard !hasContext, !others.isEmpty, problem == .missing || problem == .unsupported else { throw problem }
            target = others.removeFirst()
            initial = try await modules(locale: target, allowDownload: false)
        }

        // Compare the same first 15 seconds sequentially, at most three
        // languages. Manual choices and single-language Macs do one pass.
        let sample = others.isEmpty ? samples : samples.prefix(15 * 48_000 * MemoryLayout<Float>.stride)
        let first = try await recognize(sample, using: initial)
        var probes = [first]
        for other in others {
            try Task.checkCancellation()
            do {
                let models = try await modules(locale: other, allowDownload: false)
                probes.append(try await recognize(sample, using: models))
            } catch {
                try Task.checkCancellation()
                probes.append(nil) // A failed comparison cannot spoil the primary transcript.
            }
        }
        try Task.checkCancellation()
        let choice = ranked.isEmpty ? bestProbe(probes, hasContext: hasContext) :
            weightedProbe(probes, locales: [target] + others, scores: scores)
        if let choice, choice > 0 { target = others[choice - 1] }
        if sample.count == samples.count {
            guard let choice, let result = probes[choice] else { throw LocalSpeechError.empty }
            return result
        }
        // A silent prefix is inconclusive. Use the primary language for the
        // complete note. Each SpeechAnalyzer gets fresh module instances.
        let models = try await modules(locale: target, allowDownload: false)
        guard let result = try await recognize(samples, using: models) else { throw LocalSpeechError.empty }
        return result
    }

    private static func recognize(_ samples: Data, using models: [any SpeechModule]) async throws -> Transcript? {
        for model in models {
            try Task.checkCancellation()
            var result: Transcript
            let language: Locale?
            if let speech = model as? SpeechTranscriber {
                result = try await analyze(samples, with: speech) { $0.text }
                language = speech.selectedLocales.first
            } else if let dictation = model as? DictationTranscriber {
                result = try await analyze(samples, with: dictation) { $0.text }
                language = dictation.selectedLocales.first
            } else { continue }
            if MWVoiceHasWords(result.text) {
                result.language = language?.identifier(.bcp47) ?? ""
                return result
            }
        }
        return nil
    }

    private static func analyze<M: SpeechModule>(_ samples: Data, with module: M,
                                                 text: @escaping (M.Result) -> AttributedString) async throws -> Transcript {
        var preferred = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module])
        if preferred.map(VoiceInput.supports) != true {
            preferred = await module.availableCompatibleAudioFormats.first(where: VoiceInput.supports)
        }
        guard let format = preferred else { throw LocalSpeechError.unsupported }
        let input = try VoiceInput(samples, format: format)
        let stream = AsyncThrowingStream<AnalyzerInput, Error>(unfolding: {
            try input.nextBuffer().map { AnalyzerInput(buffer: $0) }
        })
        let analyzer = SpeechAnalyzer(modules: [module])
        let results = module.results
        return try await withTaskCancellationHandler {
            async let transcript: Transcript = {
                var output = Transcript()
                for try await result in results where result.isFinal {
                    try Task.checkCancellation()
                    output.append(text(result))
                }
                output.text = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
                return output
            }()
            do {
                try Task.checkCancellation()
                _ = try await analyzer.analyzeSequence(stream)
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                return try await transcript
            } catch {
                await analyzer.cancelAndFinishNow()
                throw error
            }
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }
}

@objc(MWAppleSpeech)
@MainActor final class MWAppleSpeech: NSObject {
    private var work: Task<Void, Never>?

    @objc(locales:)
    static func locales(_ completion: @escaping ([String]) -> Void) {
        Task {
            if #available(macOS 26, *) { completion(await LocalSpeech.locales()) }
            else { completion([]) }
        }
    }

    @objc(transcribe:locale:contextLanguage:useWhisper:modelPath:allowDownload:tryOtherLanguages:completion:)
    static func transcribe(_ audio: Data, locale: String, contextLanguage: String?, useWhisper: Bool,
                           modelPath: String?, allowDownload: Bool,
                           tryOtherLanguages: Bool, completion: @escaping (String?, String?, String?) -> Void) -> MWAppleSpeech {
        let job = MWAppleSpeech()
        job.work = Task.detached(priority: .utility) {
            let result: (String?, String?, String?)
            let hint = tryOtherLanguages ? contextLanguage : nil
            var target = Locale(identifier: hint ?? locale)
            do {
                try Task.checkCancellation()
                let samples = try decodeVoice(audio)
                try Task.checkCancellation()
                let pcm = (tryOtherLanguages || useWhisper) ? try VoiceWhisper.pcm(samples, detectOnly: !useWhisper) : Data()
                let bundledPath = MWWhisperResolvedModel(nil)
                var engine: MWWhisper?
                var probabilities: [String: Double] = [:]
                if tryOtherLanguages, let bundledPath, let detector = MWWhisper(model: bundledPath) {
                    probabilities = try await VoiceWhisper.languageProbabilities(detector, pcm: pcm)
                    if useWhisper && (modelPath == nil || modelPath == bundledPath) { engine = detector }
                }
                try Task.checkCancellation()
                let scores = VoiceLanguageScores(whisper: probabilities, hint: hint.map(Locale.init(identifier:)),
                                                fallback: Locale(identifier: locale))
                if let winner = scores.ranked.first { target = scores.locale(for: winner) }
                if useWhisper {
                    if engine == nil, let path = MWWhisperResolvedModel(modelPath) { engine = MWWhisper(model: path) }
                    guard let engine else { throw LocalSpeechError.whisperModel }
                    let words = try await VoiceWhisper.transcript(engine, pcm: pcm, locale: target)
                    result = (words, nil, target.identifier(.bcp47))
                } else {
                    guard #available(macOS 26, *) else { throw LocalSpeechError.oldSystem }
                    let recognized = try await LocalSpeech.run(samples, target: &target, scores: scores,
                        allowDownload: allowDownload, tryOtherLanguages: tryOtherLanguages)
                    result = (recognized.text, nil, recognized.language.isEmpty ? target.identifier(.bcp47) : recognized.language)
                }
            } catch {
                let failure = (error as? LocalSpeechError) ?? (useWhisper ? .whisperFailed : .failed)
                result = (nil, failure.rawValue, target.identifier(.bcp47))
            }
            await MainActor.run {
                if !Task.isCancelled { completion(result.0, result.1, result.2) }
            }
        }
        return job
    }

    @objc func cancel() { work?.cancel() }
    deinit { work?.cancel() }
}
