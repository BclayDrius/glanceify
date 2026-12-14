import CoreAudio
import AVFoundation
import Foundation

nonisolated struct JarvisSpeechSentence: Identifiable, Equatable, Sendable {
    var id: Int
    var text: String
    var words: [String]
    var wordRanges: [NSRange]
}

private final class JarvisSpeechDelegate: NSObject, AVSpeechSynthesizerDelegate {
    private let lock = NSLock()
    nonisolated(unsafe) private var pendingUtterances: Set<ObjectIdentifier> = []
    nonisolated(unsafe) private var utteranceIndexMap: [ObjectIdentifier: Int] = [:]
    nonisolated(unsafe) private var sentenceWordRanges: [[NSRange]] = []
    nonisolated(unsafe) private var sentenceWords: [[String]] = []

    private let onSpeakingChange: @Sendable @MainActor (Bool) -> Void
    private let onProgress: @Sendable @MainActor (_ sentenceIndex: Int, _ wordIndex: Int, _ word: String) -> Void
    private let onFinish: @Sendable @MainActor () -> Void

    init(
        onSpeakingChange: @escaping @Sendable @MainActor (Bool) -> Void,
        onProgress: @escaping @Sendable @MainActor (_ sentenceIndex: Int, _ wordIndex: Int, _ word: String) -> Void,
        onFinish: @escaping @Sendable @MainActor () -> Void
    ) {
        self.onSpeakingChange = onSpeakingChange
        self.onProgress = onProgress
        self.onFinish = onFinish
        super.init()
    }

    func track(utterances: [AVSpeechUtterance], sentences: [JarvisSpeechSentence]) {
        lock.lock()
        pendingUtterances = Set(utterances.map { ObjectIdentifier($0) })
        utteranceIndexMap.removeAll()
        for (idx, u) in utterances.enumerated() {
            utteranceIndexMap[ObjectIdentifier(u)] = idx
        }
        sentenceWordRanges = sentences.map { $0.wordRanges }
        sentenceWords = sentences.map { $0.words }
        lock.unlock()
    }

    func clear() {
        lock.lock()
        pendingUtterances.removeAll()
        utteranceIndexMap.removeAll()
        sentenceWordRanges.removeAll()
        sentenceWords.removeAll()
        lock.unlock()
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        lock.lock()
        let idx = utteranceIndexMap[ObjectIdentifier(utterance)] ?? 0
        lock.unlock()
        let onProgress = self.onProgress
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                onProgress(idx, 0, "")
            }
        }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        willSpeakRangeOfSpeechString characterRange: NSRange,
        utterance: AVSpeechUtterance
    ) {
        lock.lock()
        let sIdx = utteranceIndexMap[ObjectIdentifier(utterance)] ?? 0
        var wIdx = 0
        var wordText = ""
        if sIdx < sentenceWordRanges.count {
            let ranges = sentenceWordRanges[sIdx]
            let words = sentenceWords[sIdx]
            if let match = ranges.firstIndex(where: {
                $0.location == characterRange.location || NSIntersectionRange($0, characterRange).length > 0
            }) {
                wIdx = match
                if match < words.count {
                    wordText = words[match]
                }
            }
        }
        lock.unlock()

        let onProgress = self.onProgress
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                onProgress(sIdx, wIdx, wordText)
            }
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        handleCompletion(of: utterance)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        handleCompletion(of: utterance)
    }

    nonisolated private func handleCompletion(of utterance: AVSpeechUtterance) {
        lock.lock()
        let existed = pendingUtterances.remove(ObjectIdentifier(utterance)) != nil
        let finishedAll = existed && pendingUtterances.isEmpty
        lock.unlock()
        guard finishedAll else { return }
        let onSpeakingChange = self.onSpeakingChange
        let onFinish = self.onFinish
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                onSpeakingChange(false)
                onFinish()
            }
        }
    }
}

/// British English text-to-speech playback for the Clock Jarvis morning briefing and priority reminders.
final class JarvisSpeaker {
    private let synthesizer = AVSpeechSynthesizer()
    private var speechDelegate: JarvisSpeechDelegate?
    private let onSpeakingChange: @Sendable @MainActor (Bool) -> Void
    private let onProgress: @Sendable @MainActor (_ sentenceIndex: Int, _ wordIndex: Int, _ word: String) -> Void
    private let onFinish: @Sendable @MainActor () -> Void
    private(set) var currentSentences: [JarvisSpeechSentence] = []
    /// Plays the voice with echo cancellation and hears "thank you" / "shut up" over it.
    private let voiceEngine = JarvisVoiceEngine()

    init(
        onSpeakingChange: @escaping @Sendable @MainActor (Bool) -> Void,
        onProgress: @escaping @Sendable @MainActor (_ sentenceIndex: Int, _ wordIndex: Int, _ word: String) -> Void = { _, _, _ in },
        onFinish: @escaping @Sendable @MainActor () -> Void = {},
        onVoiceCommand: @escaping (JarvisVoiceCommand) -> Void = { _ in },
        onListenState: @escaping (JarvisListenState) -> Void = { _ in }
    ) {
        self.onSpeakingChange = onSpeakingChange
        self.onProgress = onProgress
        self.onFinish = onFinish
        voiceEngine.onProgress = { sentence, word, text in onProgress(sentence, word, text) }
        voiceEngine.onFinished = {
            onSpeakingChange(false)
            onFinish()
        }
        voiceEngine.onInterrupted = { onSpeakingChange(false) }
        voiceEngine.onCommand = onVoiceCommand
        voiceEngine.onListenState = onListenState
        let delegate = JarvisSpeechDelegate(
            onSpeakingChange: onSpeakingChange,
            onProgress: onProgress,
            onFinish: onFinish
        )
        self.speechDelegate = delegate
        synthesizer.delegate = delegate
    }

    /// `listen`: hear spoken commands while this plays (off for short replies).
    func speak(_ rawText: String, listen: Bool = true) {
        voiceEngine.stop()
        speechDelegate?.clear()
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            currentSentences = []
            return
        }

        let voice = Self.selectJarvisUKVoice()
        var rawSentences: [String] = []
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .bySentences) { sub, _, _, _ in
            if let s = sub?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                rawSentences.append(s)
            }
        }
        if rawSentences.isEmpty {
            rawSentences = [text]
        }

        var parsedSentences: [JarvisSpeechSentence] = []
        for (sIdx, sentence) in rawSentences.enumerated() {
            let ns = sentence as NSString
            var words: [String] = []
            var ranges: [NSRange] = []
            ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .byWords) { word, range, _, _ in
                if let w = word {
                    words.append(w)
                    ranges.append(range)
                }
            }
            if words.isEmpty {
                words = [sentence]
                ranges = [NSRange(location: 0, length: ns.length)]
            }
            parsedSentences.append(JarvisSpeechSentence(
                id: sIdx,
                text: sentence,
                words: words,
                wordRanges: ranges
            ))
        }
        currentSentences = parsedSentences

        // On a call Jarvis stays out of it: speaking would duck the other voices.
        if CallDetector.isOnCall {
            Diagnostics.log("jarvis: on a call, staying quiet")
            onSpeakingChange(false)
            return
        }

        voiceEngine.onUnavailable = { [weak self] in
            self?.speakWithSystem(parsedSentences, voice: voice)
        }
        voiceEngine.speak(parsedSentences, voice: voice, listen: listen)
        onSpeakingChange(true)
    }

    /// Fallback when the audio engine cannot run: plain system speech, without listening.
    private func speakWithSystem(_ parsedSentences: [JarvisSpeechSentence], voice: AVSpeechSynthesisVoice?) {
        let utterances: [AVSpeechUtterance] = parsedSentences.enumerated().map { idx, sentence in
            let u = AVSpeechUtterance(string: sentence.text)
            u.voice = voice
            u.pitchMultiplier = 1.0
            u.rate = AVSpeechUtteranceDefaultSpeechRate
            u.volume = 0.96
            u.postUtteranceDelay = idx < parsedSentences.count - 1 ? 0.12 : 0.05
            return u
        }

        speechDelegate?.track(utterances: utterances, sentences: parsedSentences)
        for utterance in utterances {
            synthesizer.speak(utterance)
        }
    }

    func stop() {
        voiceEngine.stop()
        speechDelegate?.clear()
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        onSpeakingChange(false)
    }

    private static func selectJarvisUKVoice() -> AVSpeechSynthesisVoice? {
        if let enhanced = AVSpeechSynthesisVoice(identifier: "com.apple.voice.enhanced.en-GB.Daniel") {
            return enhanced
        }
        let daniels = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.name.localizedCaseInsensitiveContains("Daniel") && $0.language.lowercased().hasPrefix("en") }
            .sorted { $0.quality.rawValue > $1.quality.rawValue }
        if let best = daniels.first {
            return best
        }
        return AVSpeechSynthesisVoice(identifier: "com.apple.voice.compact.en-GB.Daniel")
            ?? AVSpeechSynthesisVoice(language: "en-GB")
    }
}

/// A call is any other app recording from the microphone (Discord, Zoom, Meet in a browser…).
nonisolated enum CallDetector {
    static var isOnCall: Bool {
        var list = address(kAudioHardwarePropertyProcessObjectList)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &list, 0, nil, &size) == noErr else { return false }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &list, 0, nil, &size, &processes) == noErr else { return false }
        return processes.contains { process in
            var running: UInt32 = 0
            var runningSize = UInt32(MemoryLayout<UInt32>.size)
            var input = address(kAudioProcessPropertyIsRunningInput)
            guard AudioObjectGetPropertyData(process, &input, 0, nil, &runningSize, &running) == noErr, running != 0 else { return false }
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            var pidAddress = address(kAudioProcessPropertyPID)
            _ = AudioObjectGetPropertyData(process, &pidAddress, 0, nil, &pidSize, &pid)
            var bundle: Unmanaged<CFString>?
            var bundleSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            var bundleAddress = address(kAudioProcessPropertyBundleID)
            _ = AudioObjectGetPropertyData(process, &bundleAddress, 0, nil, &bundleSize, &bundle)
            return isCallProcess(pid: pid, bundleID: bundle?.takeRetainedValue() as String? ?? "")
        }
    }

    /// Our own microphone and the system's always-on listeners (Siri) are not a call.
    static func isCallProcess(pid: pid_t, bundleID: String) -> Bool {
        let system = ["com.apple.CoreSpeech", "com.apple.corespeechd", "com.apple.assistantd", "com.apple.SiriNCService"]
        return pid != getpid() && !system.contains(bundleID)
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
}
