import AVFoundation
import Foundation
import Speech

@objc(VoiceInputTests)
final class VoiceInputTests: NSObject {
    @objc static func convertFixture() throws {
        if #available(macOS 26, *) {
            for noise in ["", "   ", ", , , ,", "…", "״ ‘ ʼ ʹ", "🔊", "\u{200f}—\u{0301}"] {
                guard !MWVoiceHasWords(noise) else { throw LocalSpeechError.failed }
            }
            for words in ["א", "שלום!", "نعم", "I", "好", "42", "٣", "שלום, hello."] {
                guard MWVoiceHasWords(words) else { throw LocalSpeechError.failed }
            }
            func resolved(_ hint: String, _ fallback: String, _ installed: [String], _ supported: [String],
                          _ preferences: [String] = []) -> String? {
                LocalSpeech.contextLocale(Locale(identifier: hint), fallback: Locale(identifier: fallback),
                    preferences: preferences, installed: installed.map { Locale(identifier: $0) },
                    supported: supported.map { Locale(identifier: $0) })?.identifier(.bcp47)
            }
            guard resolved("he", "en-US", ["en-US", "he-IL"], ["en-US", "he-IL"]) == "he-IL",
                  resolved("he", "en-US", ["en-US"], ["he-IL"], ["he-US"]) == "he-IL",
                  resolved("he", "en-US", ["en-US"], ["en-US"]) == nil,
                  resolved("en", "en-GB", ["en-US", "en-GB"], []) == "en-GB",
                  resolved("fr", "en-US", ["fr-FR", "fr-CA"], [], ["fr-CA"]) == "fr-CA",
                  resolved("fr", "fr-FR", ["fr-CA"], ["fr-FR"]) == "fr-CA",
                  resolved("zh-Hant", "en-US", ["zh-Hans-CN"], ["zh-TW"]) == "zh-TW",
                  resolved("zh-Hant", "en-US", ["zh-Hans-CN"], []) == nil
            else { throw LocalSpeechError.failed }
            print("PASS context speech language, supported assets, regional preferences and script matching")
            let choices = LocalSpeech.alternatives(to: Locale(identifier: "en-US"),
                preferences: ["en-US","en-GB","he-US","he-IL","fr-FR","ru-RU","zh-Hant"],
                installed: ["en-GB","he-IL","fr-CA","fr-FR","ru-RU","zh-Hans"].map { Locale(identifier: $0) })
            guard choices.map({ $0.identifier(.bcp47) }) == ["he-IL","fr-FR"] else { throw LocalSpeechError.failed }
            print("PASS Unicode transcript filtering and installed language selection, including he-US to he-IL")
            func probe(_ text: String, _ score: Double?) -> LocalSpeech.Transcript {
                var value = AttributedString(text)
                value.transcriptionConfidence = score
                var result = LocalSpeech.Transcript()
                result.append(value)
                return result
            }
            let english = probe("Near auto and your child auto", 0.55)
            let hebrew = probe("היום ניפגש בערב", 0.93)
            let close = probe("We should meet tonight", 0.85)
            let weak = probe("היום ניפגש בערב", 0.48)
            let unscored = probe("No confidence", nil)
            guard LocalSpeech.bestProbe([english, hebrew], hasContext: false) == 1,
                  LocalSpeech.bestProbe([english, nil, hebrew], hasContext: true) == 2,
                  LocalSpeech.bestProbe([hebrew, close], hasContext: true) == 0,
                  LocalSpeech.bestProbe([weak, close], hasContext: true) == 1,
                  LocalSpeech.bestProbe([weak, probe("We should meet tonight", 0.71)], hasContext: true) == 0,
                  LocalSpeech.bestProbe([weak, probe("Hi", 0.99)], hasContext: true) == 0,
                  LocalSpeech.bestProbe([unscored, hebrew], hasContext: true) == 0,
                  LocalSpeech.bestProbe([nil, unscored], hasContext: true) == nil,
                  LocalSpeech.bestProbe([nil, hebrew], hasContext: false) == 1,
                  LocalSpeech.bestProbe([nil, nil], hasContext: false) == nil
            else { throw LocalSpeechError.failed }
            let en = Locale(identifier: "en-US"), he = Locale(identifier: "he-IL")
            let confident = VoiceLanguageScores(whisper: ["he":0.94, "en":0.06], hint: en, fallback: en)
            let uncertain = VoiceLanguageScores(whisper: ["en":0.59, "he":0.41], hint: he, fallback: en)
            let noHint = VoiceLanguageScores(whisper: ["en":0.52, "he":0.48], hint: nil, fallback: en)
            let noise = VoiceLanguageScores(whisper: ["fr":0.11, "de":0.10], hint: he, fallback: en)
            guard confident.ranked.first == "he",
                  confident.score("he") > confident.score("en", apple: 1),
                  uncertain.ranked.first == "he", uncertain.locale(for: "he") == he,
                  LocalSpeech.weightedProbe([weak, close], locales: [he, en], scores: uncertain) == 1,
                  LocalSpeech.weightedProbe([hebrew, english], locales: [he, en], scores: uncertain) == 0,
                  LocalSpeech.weightedProbe([english, hebrew], locales: [en, he], scores: noHint) == 1,
                  noise.ranked.isEmpty
            else { throw LocalSpeechError.failed }
            print("PASS strong Whisper, nearby Hebrew context, competing Apple scores and diffuse audio")
            var weighted = probe("שלום", 0.9)
            var tail = AttributedString(" לך")
            tail.transcriptionConfidence = 0.3
            weighted.append(tail)
            weighted.append(AttributedString(" ..."))
            guard let score = weighted.confidence, abs(score - 0.7) < 0.0001 else { throw LocalSpeechError.failed }
            print("PASS speech confidence weighting, audio language comparison and inconclusive evidence")
            // An odd length catches dropped tails and converter resets between chunks.
            let frames = 111_117
            let pcm = (0..<frames).map { Float(sin(Double($0) * .pi / 80)) * 0.3 }
            let data = pcm.withUnsafeBytes { Data($0) }
            for rate in [16_000.0, 24_000.0, 48_000.0] {
                let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 1, interleaved: true)!
                let source = try VoiceInput(data, format: format)
                var count = 0
                while let chunk = try source.nextBuffer() {
                    guard chunk.format == format && chunk.frameLength > 0 else { throw LocalSpeechError.audio }
                    let n = Int(chunk.frameLength)
                    count += n
                    guard n <= Int(rate / 2), count <= frames + 1 else { throw LocalSpeechError.audio }
                    let wave = UnsafeBufferPointer(start: chunk.int16ChannelData![0], count: n)
                    guard wave.max()! > 8000, wave.min()! < -8000 else { throw LocalSpeechError.audio }
                }
                guard abs(Double(count) - Double(frames) * rate / 48_000) <= 1 else { throw LocalSpeechError.audio }
            }
            // Above-Nyquist energy must not fold back into the speech band.
            let tone = (0..<48_000).map { Float(sin(Double($0) * .pi / 2)) }
            let floatFormat = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
            let filtered = try VoiceInput(tone.withUnsafeBytes { Data($0) }, format: floatFormat)
            guard let first = try filtered.nextBuffer(), first.frameLength == 8_000,
                  let channel = first.floatChannelData?[0] else { throw LocalSpeechError.audio }
            for index in 50..<8_000 where abs(channel[index]) > 0.001 { throw LocalSpeechError.audio }
            print("PASS local speech PCM conversion, signal, anti-alias filtering, duration and final partial chunk")
        }
    }
}
