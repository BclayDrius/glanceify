import AVFoundation
import Speech

/// What was said to Jarvis while (or right after) it talked.
nonisolated enum JarvisVoiceCommand: Equatable, Sendable {
    /// "Thank you", "thanks", "gracias": answer briefly.
    case thanks
    /// "Shut up", "stop", "quiet", "cállate": stay quiet and go back to the clock.
    case silence
    /// Someone started talking over Jarvis without a known command: it just stops.
    case interrupted
}

/// Whether Jarvis is listening, shown in its card.
nonisolated enum JarvisListenState: Equatable, Sendable {
    case off
    case listening
    case heard
}

/// Microphone and speech-recognition permission for the listening part.
enum JarvisPermissions {
    /// macOS kills a process that asks without a usage text in its Info.plist (the test
    /// runner, a bare binary), so nothing is asked there.
    static let declared =
        Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil
        && Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil

    static var granted: Bool {
        declared
            && SFSpeechRecognizer.authorizationStatus() == .authorized
            && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    static var denied: Bool {
        declared && (SFSpeechRecognizer.authorizationStatus() == .denied
            || SFSpeechRecognizer.authorizationStatus() == .restricted
            || AVCaptureDevice.authorizationStatus(for: .audio) == .denied
            || AVCaptureDevice.authorizationStatus(for: .audio) == .restricted)
    }

    /// Asks once for whatever is still undecided (at launch, so the first briefing can listen).
    static func requestIfNeeded() {
        guard declared, AppState.shared.config.general.jarvisListens else { return }
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            SFSpeechRecognizer.requestAuthorization(Self.logSpeechAnswer)
        }
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio, completionHandler: Self.logMicAnswer)
        }
    }

    nonisolated private static func logSpeechAnswer(_ status: SFSpeechRecognizerAuthorizationStatus) {
        Diagnostics.log("jarvis listen: speech permission \(status.rawValue)")
    }

    nonisolated private static func logMicAnswer(_ granted: Bool) {
        Diagnostics.log("jarvis listen: microphone permission \(granted)")
    }
}

/// Jarvis's voice and ears in one audio engine.
///
/// The speech is rendered to audio buffers and played through an `AVAudioEngine` whose input
/// runs the system's voice processing (the echo canceller FaceTime uses). Because the engine
/// plays Jarvis itself, the canceller knows exactly what to remove: the microphone hears the
/// room, not Jarvis. As soon as the on-device recogniser hears words that are not Jarvis's,
/// playback stops on the spot; the next couple of seconds decide what was meant.
///
/// The engine, microphone and recogniser exist only while Jarvis talks (plus a short grace
/// period for a "thank you" after the last word) and are torn down right after.
final class JarvisVoiceEngine {
    var onProgress: ((_ sentence: Int, _ word: Int, _ text: String) -> Void)?
    /// Every word was played.
    var onFinished: (() -> Void)?
    /// Playback was cut because someone spoke.
    var onInterrupted: (() -> Void)?
    var onCommand: ((JarvisVoiceCommand) -> Void)?
    var onListenState: ((JarvisListenState) -> Void)?

    private struct WordMark {
        let frame: AVAudioFramePosition
        let sentence: Int
        let word: Int
    }

    private let synthesizer = AVSpeechSynthesizer()
    private let playFormat = AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 1)!
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var generation = 0
    private var sentences: [JarvisSpeechSentence] = []
    private var voice: AVSpeechSynthesisVoice?
    private var nextSentence = 0
    private var scheduledFrames: AVAudioFramePosition = 0
    private var pendingPlayback = 0
    private var synthesisDone = false
    private var playbackDone = false
    private var marks: [WordMark] = []
    private var lastMark = -1
    private var progressTimer: Timer?

    private var listening = false
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let level = InputLevel()
    private var vocabulary: Set<String> = []
    private var bargedIn = false
    private var closeWork: DispatchWorkItem?
    /// Voice-activity tracking: the room's background level while Jarvis talks (residual
    /// echo, ducked music), and when a louder sound — probably you — started.
    private var noiseFloor: Float = 0.004
    private var loudTicks = 0
    private var suspectedAt: Date?
    private var hissTicks = 0
    /// Background level measured only while nobody was talking; never raised by a false alarm.
    private var quietFloor: Float = 0.004
    private var onsetLoudTicks = 0
    /// Jarvis paused because someone seems to be talking, waiting for words to confirm it.
    private var pausedAt: Date?
    private var onsetTrace: [String] = []
    /// Loud ticks (50 ms each) within one detection that mean someone is talking.
    private static let sustainedTicks = 9
    /// How long a detection waits for the voice to be confirmed.
    private static let onsetHold: TimeInterval = 2.5
    /// Zero-crossing rate above which a loud sound is a hiss ("shhh") rather than voiced speech.
    private static let hissCrossings: Float = 0.09
    private var speakStartedAt = Date()
    private var playbackStartedAt = Date.distantFuture
    /// The echo canceller needs a moment to learn the room; meanwhile only the background
    /// level is measured.
    private static let warmUp: TimeInterval = 1.5

    /// Input level (RMS after echo cancellation) above which the room counts as someone talking.
    private static let speechLevel: Float = 0.012
    /// How long to wait for a command after being interrupted, or after the last word.
    private static let commandWindow: TimeInterval = 3.5

    /// The audio engine could not run; the caller should speak some other way.
    var onUnavailable: (() -> Void)?

    private var active = false
    /// Sentences rendered before the engine was ready.
    private var queued: [AVAudioPCMBuffer] = []
    /// Switching echo cancellation on blocks for a second or two, so the engine is built and
    /// torn down here, never on the main thread.
    nonisolated private static let setupQueue = DispatchQueue(label: "app.glanceify.Glanceify.jarvis-voice", qos: .userInitiated)

    var isActive: Bool { active }

    /// Starts speaking at once: the first sentence renders while the engine starts.
    func speak(_ sentences: [JarvisSpeechSentence], voice: AVSpeechSynthesisVoice?, listen: Bool) {
        stop()
        guard !sentences.isEmpty else { return }
        generation += 1
        let generation = generation
        active = true
        self.sentences = sentences
        self.voice = voice
        nextSentence = 0
        scheduledFrames = 0
        pendingPlayback = 0
        synthesisDone = false
        playbackDone = false
        marks = []
        lastMark = -1
        bargedIn = false
        queued = []
        noiseFloor = 0.004
        playbackStartedAt = .distantFuture
        loudTicks = 0
        hissTicks = 0
        quietFloor = 0.004
        onsetLoudTicks = 0
        onsetTrace = []
        pausedAt = nil
        suspectedAt = nil
        speakStartedAt = Date()
        vocabulary = Set(sentences.flatMap { Self.normalize($0.text).split(separator: " ").map(String.init) })

        var request: SFSpeechAudioBufferRecognitionRequest?
        if listen && JarvisPermissions.granted && AppState.shared.config.general.jarvisListens {
            if recognizer == nil { recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-GB")) }
            if let recognizer, recognizer.isAvailable {
                let made = SFSpeechAudioBufferRecognitionRequest()
                made.shouldReportPartialResults = true
                made.taskHint = .confirmation
                made.contextualStrings = JarvisCommandMatcher.contextualStrings
                // Nothing said near the Mac leaves it.
                if recognizer.supportsOnDeviceRecognition { made.requiresOnDeviceRecognition = true }
                request = made
            }
        }
        self.request = request

        let playFormat = playFormat
        let level = level
        nonisolated(unsafe) let sendableRequest = request
        Self.setupQueue.async {
            let built = Self.buildEngine(playFormat: playFormat, request: sendableRequest, level: level)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self else {
                        Self.shutDown(built)
                        return
                    }
                    self.engineReady(built, generation: generation)
                }
            }
        }
        renderNext()
    }

    /// Stops everything at once (the Silenciar button, a new briefing).
    func stop() {
        guard active else { return }
        generation += 1
        teardown()
    }

    private func engineReady(_ built: BuiltEngine, generation: Int) {
        guard generation == self.generation, active else {
            Self.shutDown(built)
            return
        }
        guard let engine = built.engine, let player = built.player else {
            Diagnostics.log("jarvis voice: engine did not start (\(built.errorCode))")
            active = false
            cancelRecognition()
            onUnavailable?()
            return
        }
        self.engine = engine
        self.player = player
        listening = built.listening
        Diagnostics.voice("start: \(sentences.count) sentences, engine ready in \(Int(Date().timeIntervalSince(speakStartedAt) * 1000)) ms, listening \(built.listening)")
        if listening, let recognizer, let request {
            task = recognizer.recognitionTask(with: request, resultHandler: Self.resultHandler { [weak self] hypotheses, done in
                self?.heard(hypotheses, done: done)
            })
            onListenState?(.listening)
            Diagnostics.log("jarvis listen: on")
        } else {
            cancelRecognition()
        }
        player.play()
        playbackStartedAt = Date()
        let waiting = queued
        queued = []
        waiting.forEach(schedule)
        startProgressTimer()
        checkPlaybackFinished()
    }

    private func schedule(_ audio: AVAudioPCMBuffer) {
        guard let player else { return }
        pendingPlayback += 1
        let generation = generation
        player.scheduleBuffer(audio, completionCallbackType: .dataPlayedBack, completionHandler: Self.playedSink { [weak self] in
            self?.bufferPlayed(generation: generation)
        })
    }

    // MARK: Playback

    private func renderNext() {
        guard nextSentence < sentences.count else {
            synthesisDone = true
            checkPlaybackFinished()
            return
        }
        let index = nextSentence
        nextSentence += 1
        let utterance = AVSpeechUtterance(string: sentences[index].text)
        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        utterance.pitchMultiplier = 1.0
        utterance.volume = 0.96
        let rendered = RenderedSentence()
        let generation = generation
        synthesizer.write(
            utterance,
            toBufferCallback: Self.bufferSink(rendered) { [weak self] in
                self?.sentenceRendered(rendered, index: index, generation: generation)
            },
            toMarkerCallback: Self.markerSink(rendered)
        )
    }

    private func sentenceRendered(_ rendered: RenderedSentence, index: Int, generation: Int) {
        guard generation == self.generation, active, !bargedIn else { return }
        let (buffers, markers) = rendered.take()
        let gap = index < sentences.count - 1 ? 0.12 : 0.05
        guard let audio = Self.join(buffers, into: playFormat, trailingSilence: gap) else {
            renderNext()
            return
        }

        // Word positions on the playback timeline, from the synthesiser's own markers.
        let sentence = sentences[index]
        marks.append(WordMark(frame: scheduledFrames, sentence: index, word: 0))
        for marker in markers {
            guard let word = sentence.wordRanges.firstIndex(where: {
                $0.location == marker.range.location || NSIntersectionRange($0, marker.range).length > 0
            }) else { continue }
            marks.append(WordMark(frame: scheduledFrames + marker.frame, sentence: index, word: word))
        }
        scheduledFrames += AVAudioFramePosition(audio.frameLength)
        if player == nil {
            queued.append(audio)
        } else {
            schedule(audio)
        }
        renderNext()
    }

    private func bufferPlayed(generation: Int) {
        guard generation == self.generation else { return }
        pendingPlayback -= 1
        checkPlaybackFinished()
    }

    private func checkPlaybackFinished() {
        guard synthesisDone, player != nil, queued.isEmpty, pendingPlayback <= 0, !playbackDone, !bargedIn else { return }
        playbackDone = true
        progressTimer?.invalidate()
        progressTimer = nil
        onFinished?()
        if listening {
            // A "thank you" usually comes right after the last word.
            scheduleClose(after: Self.commandWindow, command: nil, reason: "grace period after last word")
        } else {
            teardown()
        }
    }

    private func startProgressTimer() {
        let timer = Timer(timeInterval: 1.0 / 20.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickProgress() }
        }
        RunLoop.main.add(timer, forMode: .common)
        progressTimer = timer
    }

    private func tickProgress() {
        watchVoice()
        guard let player, let nodeTime = player.lastRenderTime,
              let time = player.playerTime(forNodeTime: nodeTime) else { return }
        var index = lastMark
        while index + 1 < marks.count, marks[index + 1].frame <= time.sampleTime { index += 1 }
        guard index != lastMark, index >= 0 else { return }
        lastMark = index
        let mark = marks[index]
        let words = sentences[mark.sentence].words
        onProgress?(mark.sentence, mark.word, mark.word < words.count ? words[mark.word] : "")
    }

    // MARK: Listening

    /// Voice-activity detection on the microphone level, 20 times a second while Jarvis
    /// talks. A sound clearly louder than the room turns Jarvis down at once (so you are
    /// never talked over); the recogniser then confirms it was words and Jarvis stops, or
    /// after a moment the volume comes back.
    private func watchVoice() {
        guard listening, !bargedIn, !playbackDone else { return }
        let envelope = level.peak
        let crossings = level.zeroCrossingRate
        if let pausedAt {
            if Date().timeIntervalSince(pausedAt) > Self.onsetHold { resume(envelope: envelope) }
            return
        }
        if Date().timeIntervalSince(playbackStartedAt) < Self.warmUp {
            noiseFloor = noiseFloor * 0.85 + envelope * 0.15
            quietFloor = noiseFloor
            return
        }
        let threshold = max(Self.speechLevel * 1.6, noiseFloor * 3.5)
        let loud = envelope > threshold
        if loud {
            loudTicks += 1
            hissTicks = crossings >= Self.hissCrossings ? hissTicks + 1 : 0
        } else {
            loudTicks = 0
            hissTicks = 0
            noiseFloor = noiseFloor * 0.95 + envelope * 0.05
            if suspectedAt == nil { quietFloor = quietFloor * 0.95 + envelope * 0.05 }
        }

        if let since = suspectedAt {
            if loud { onsetLoudTicks += 1 }
            // Trace of every detection, to tune the thresholds from real use.
            onsetTrace.append(String(format: "%.3f/%.2f%@", envelope, crossings, loud ? "" : "·"))
            // A sustained loud hiss is someone shushing: the recogniser rarely writes "shh".
            if hissTicks >= 9 {
                Diagnostics.voice("command: silence — hiss \(hissTicks * 50) ms; trace \(onsetTrace.joined(separator: " "))")
                Diagnostics.log("jarvis heard: silence (shh)")
                interrupt(reason: "shushed")
                scheduleClose(after: 0, command: .silence, reason: "shushed")
                return
            }
            // Someone has been talking for half a second: Jarvis pauses at once. The
            // recogniser, about two seconds behind, then confirms it was words (Jarvis stops
            // for good) or not (it carries on from where it was).
            if onsetLoudTicks >= Self.sustainedTicks {
                Diagnostics.voice("pause: voice for \(onsetLoudTicks * 50) ms; trace \(onsetTrace.joined(separator: " "))")
                suspectedAt = nil
                pausedAt = Date()
                player?.pause()
                onListenState?(.heard)
                return
            }
            if Date().timeIntervalSince(since) > Self.onsetHold {
                // Too short to be talking (a knock, a louder bit of music): back to normal.
                // The quiet floor is kept, so a real voice later still stands out.
                suspectedAt = nil
                player?.volume = 1
                noiseFloor = max(noiseFloor, min(envelope * 0.6, quietFloor * 6))
                Diagnostics.voice(String(format: "false alarm: %d loud ticks, volume back, floor %.4f (quiet %.4f); trace %@",
                                         onsetLoudTicks, noiseFloor, quietFloor, onsetTrace.joined(separator: " ")))
            }
        } else if loudTicks >= 3 {
            suspectedAt = Date()
            onsetLoudTicks = loudTicks
            onsetTrace = []
            player?.volume = 0.4
            Diagnostics.voice(String(format: "onset: level %.3f > %.3f (floor %.4f, quiet %.4f, crossings %.2f), Jarvis turned down",
                                     envelope, threshold, noiseFloor, quietFloor, crossings))
        }
    }

    /// Nothing understood while paused: it was not someone talking to Jarvis.
    private func resume(envelope: Float) {
        pausedAt = nil
        loudTicks = 0
        onsetLoudTicks = 0
        noiseFloor = max(noiseFloor, min(envelope * 0.6, quietFloor * 6))
        player?.volume = 1
        player?.play()
        onListenState?(.listening)
        Diagnostics.voice(String(format: "resume: no words in %.1f s, carrying on (floor %.4f)", Self.onsetHold, noiseFloor))
    }

    private func heard(_ hypotheses: [String], done: Bool) {
        guard listening, engine != nil else { return }
        defer {
            // The recogniser gave up after the last word: nothing more to wait for.
            if done, playbackDone, !bargedIn { scheduleClose(after: 0, command: nil, reason: "recogniser finished") }
        }
        guard let best = hypotheses.first, !best.isEmpty else { return }
        let phase = bargedIn ? "after-stop" : (playbackDone ? "after-end" : (pausedAt != nil ? "paused" : "speaking"))
        Diagnostics.voice(String(format: "heard [%@] «%@»%@ level %.3f floor %.4f%@", phase, String(best.suffix(90)),
                                 hypotheses.count > 1 ? " alts: " + hypotheses.dropFirst().prefix(3).map { "«\($0.suffix(40))»" }.joined(separator: " ") : "",
                                 level.peak, noiseFloor, done ? " final" : ""))

        // While Jarvis is audible, a command it is saying itself (echo that slipped through)
        // does not count.
        let echo = playbackDone || bargedIn ? "" : currentlySpoken()
        if let match = JarvisCommandMatcher.match(hypotheses, echo: echo) {
            Diagnostics.voice("command: \(match.command) — «\(match.heard)» ≈ «\(match.phrase)» (\(match.distance) letters off)")
            Diagnostics.log("jarvis heard: \(match.command)")
            interrupt(reason: "command")
            scheduleClose(after: 0, command: match.command, reason: "command \(match.command)")
            return
        }
        if !echo.isEmpty, let leaked = JarvisCommandMatcher.match(hypotheses) {
            Diagnostics.voice("ignored: «\(leaked.phrase)» is what Jarvis is saying")
        }
        guard !bargedIn, !playbackDone else { return }

        // Talking over Jarvis without a command: words Jarvis is not saying. One is enough
        // once the level said someone is talking; otherwise two (a lone word is too often a
        // misheard bit of music or of Jarvis).
        let words = JarvisCommandMatcher.normalize(best).suffix(6)
        let novel = words.filter { $0.count > 1 && !vocabulary.contains($0) }
        // Loud compared with the room when nobody talks (not with a floor a false alarm raised).
        let loud = level.peak >= max(Self.speechLevel * 2.5, quietFloor * 4)
        // While paused Jarvis is silent, so any words at all are the room talking.
        if pausedAt != nil || (suspectedAt != nil && !novel.isEmpty) || (!novel.isEmpty && loud) || (novel.count >= 2 && level.peak >= Self.speechLevel) {
            Diagnostics.voice("barge-in: «\(words.joined(separator: " "))» \(pausedAt != nil ? "while paused" : (suspectedAt != nil ? "after onset" : "loud enough"))")
            Diagnostics.log("jarvis heard: you")
            interrupt(reason: "you talked")
            scheduleClose(after: Self.commandWindow, command: .interrupted, reason: "no command after interruption")
        } else if !novel.isEmpty {
            Diagnostics.voice("not yet: «\(novel.joined(separator: " "))» onset \(suspectedAt != nil) loud \(loud)")
        }
    }

    /// The sentence being played and the one before it, normalised.
    private func currentlySpoken() -> String {
        let current = lastMark >= 0 ? marks[lastMark].sentence : 0
        return sentences[max(0, current - 1)...min(current, sentences.count - 1)]
            .map { Self.normalize($0.text) }
            .joined(separator: " ")
    }

    /// Cuts the voice immediately; the microphone keeps listening for a command.
    private func interrupt(reason: String) {
        guard !bargedIn, !playbackDone else { return }
        Diagnostics.voice("stop voice: \(reason)")
        bargedIn = true
        pausedAt = nil
        player?.stop()
        synthesizer.stopSpeaking(at: .immediate)
        progressTimer?.invalidate()
        progressTimer = nil
        onListenState?(.heard)
        onInterrupted?()
    }

    private func scheduleClose(after delay: TimeInterval, command: JarvisVoiceCommand?, reason: String) {
        closeWork?.cancel()
        let generation = generation
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation else { return }
                Diagnostics.voice("close: \(reason)")
                self.generation += 1
                self.teardown()
                if let command { self.onCommand?(command) }
            }
        }
        closeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func teardown() {
        closeWork?.cancel()
        closeWork = nil
        progressTimer?.invalidate()
        progressTimer = nil
        synthesizer.stopSpeaking(at: .immediate)
        player?.stop()
        let built = BuiltEngine(engine: engine, player: player, listening: listening)
        engine = nil
        player = nil
        queued = []
        active = false
        cancelRecognition()
        if listening {
            listening = false
            onListenState?(.off)
        }
        Self.shutDown(built)
    }

    /// Builds and starts the engine (on `setupQueue`). Voice processing is only switched on
    /// when there is a request to feed, i.e. when listening is allowed.
    nonisolated private static func buildEngine(
        playFormat: AVAudioFormat,
        request: SFSpeechAudioBufferRecognitionRequest?,
        level: InputLevel
    ) -> BuiltEngine {
        let engine = AVAudioEngine()
        // The output side must exist before voice processing is switched on, or the engine
        // fails to initialise (-10875).
        _ = engine.mainMixerNode
        var listening = false
        if let request {
            do {
                try engine.inputNode.setVoiceProcessingEnabled(true)
                // Music from other apps is turned down while Jarvis talks (as Siri does): the echo
                // canceller only removes Jarvis's own voice, and song lyrics would otherwise
                // drown what you say or be taken for you talking.
                engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration =
                    AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .max)
                let format = engine.inputNode.outputFormat(forBus: 0)
                if format.sampleRate > 0, format.channelCount > 0,
                   let mono = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1) {
                    engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format,
                                                block: tap(feeding: request, mono: mono, level: level))
                    listening = true
                }
            } catch {
                Diagnostics.log("jarvis listen: no echo cancellation (\((error as NSError).code))")
            }
        }
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: playFormat)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            if listening { engine.inputNode.removeTap(onBus: 0) }
            let failed = BuiltEngine(engine: nil, player: nil, listening: false)
            failed.errorCode = (error as NSError).code
            return failed
        }
        return BuiltEngine(engine: engine, player: player, listening: listening)
    }

    /// Stops an engine off the main thread (stopping voice processing also blocks).
    nonisolated private static func shutDown(_ built: BuiltEngine) {
        guard let engine = built.engine else { return }
        let listening = built.listening
        nonisolated(unsafe) let unsafeEngine = engine
        setupQueue.async {
            if listening { unsafeEngine.inputNode.removeTap(onBus: 0) }
            unsafeEngine.stop()
        }
    }

    private func cancelRecognition() {
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
    }

    // MARK: Helpers

    static func normalize(_ text: String) -> String {
        let lowered = text.lowercased()
        let kept = lowered.unicodeScalars.map { CharacterSet.letters.contains($0) || $0 == "'" ? Character($0) : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    /// One buffer per sentence, in the playback format, with a pause at the end.
    private static func join(_ buffers: [AVAudioPCMBuffer], into format: AVAudioFormat, trailingSilence: TimeInterval) -> AVAudioPCMBuffer? {
        let converted: [AVAudioPCMBuffer] = buffers.compactMap { buffer in
            buffer.format == format ? buffer : convert(buffer, to: format)
        }
        let silence = AVAudioFrameCount(trailingSilence * format.sampleRate)
        let total = converted.reduce(AVAudioFrameCount(0)) { $0 + $1.frameLength } + silence
        guard total > silence, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: total),
              let dst = out.floatChannelData?[0] else { return nil }
        var cursor = 0
        for buffer in converted {
            guard let src = buffer.floatChannelData?[0] else { continue }
            let count = Int(buffer.frameLength)
            dst.advanced(by: cursor).update(from: src, count: count)
            cursor += count
        }
        dst.advanced(by: cursor).update(repeating: 0, count: Int(total) - cursor)
        out.frameLength = total
        return out
    }

    private static func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let converter = AVAudioConverter(from: buffer.format, to: format) else { return nil }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        nonisolated(unsafe) var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed {
                status.pointee = .endOfStream
                return nil
            }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil ? out : nil
    }

    // Callbacks below run on audio and synthesis threads, so they are built outside the
    // main actor and hand results back to it.

    nonisolated private static func bufferSink(
        _ rendered: RenderedSentence,
        done: @escaping @MainActor () -> Void
    ) -> AVSpeechSynthesizer.BufferCallback {
        { buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            if pcm.frameLength == 0 {
                DispatchQueue.main.async { MainActor.assumeIsolated { done() } }
            } else {
                rendered.append(pcm)
            }
        }
    }

    nonisolated private static func markerSink(_ rendered: RenderedSentence) -> AVSpeechSynthesizer.MarkerCallback {
        { markers in
            for marker in markers where marker.mark == .word {
                rendered.mark(marker.textRange, byteOffset: marker.byteSampleOffset)
            }
        }
    }

    nonisolated private static func playedSink(
        _ played: @escaping @MainActor () -> Void
    ) -> @Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void {
        { _ in DispatchQueue.main.async { MainActor.assumeIsolated { played() } } }
    }

    /// With voice processing on, the input has several channels; the first one is the
    /// cleaned-up voice, and it is the only one passed on.
    nonisolated private static func tap(
        feeding request: SFSpeechAudioBufferRecognitionRequest,
        mono: AVAudioFormat,
        level: InputLevel
    ) -> AVAudioNodeTapBlock {
        nonisolated(unsafe) let request = request
        return { buffer, _ in
            let frames = Int(buffer.frameLength)
            guard frames > 0, let samples = buffer.floatChannelData?[0],
                  let out = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength),
                  let dst = out.floatChannelData?[0] else { return }
            var sum: Float = 0
            var crossings = 0
            for i in 0..<frames {
                sum += samples[i] * samples[i]
                if i > 0, (samples[i] >= 0) != (samples[i - 1] >= 0) { crossings += 1 }
            }
            level.update(sqrt(sum / Float(frames)), zeroCrossingRate: Float(crossings) / Float(frames))
            dst.update(from: samples, count: frames)
            out.frameLength = buffer.frameLength
            request.append(out)
        }
    }

    nonisolated private static func resultHandler(
        _ deliver: @escaping @MainActor ([String], Bool) -> Void
    ) -> (SFSpeechRecognitionResult?, (any Error)?) -> Void {
        { result, error in
            // Best guess first, then the alternatives the recogniser also considered.
            let hypotheses = result.map { r in
                [r.bestTranscription.formattedString]
                    + r.transcriptions.map(\.formattedString).filter { $0 != r.bestTranscription.formattedString }
            } ?? []
            let done = (result?.isFinal ?? false) || error != nil
            DispatchQueue.main.async { MainActor.assumeIsolated { deliver(hypotheses, done) } }
        }
    }
}

/// Audio and word markers of one sentence, filled from the synthesiser's thread.
nonisolated final class RenderedSentence: @unchecked Sendable {
    private let lock = NSLock()
    private var buffers: [AVAudioPCMBuffer] = []
    private var markers: [(range: NSRange, frame: AVAudioFramePosition)] = []
    private var bytesPerFrame: Int = 4

    func append(_ buffer: AVAudioPCMBuffer) {
        // The synthesiser may reuse its buffer; keep a copy.
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return }
        copy.frameLength = buffer.frameLength
        let channels = Int(buffer.format.channelCount)
        if let src = buffer.floatChannelData, let dst = copy.floatChannelData {
            for c in 0..<channels { dst[c].update(from: src[c], count: Int(buffer.frameLength)) }
        } else if let src = buffer.int16ChannelData, let dst = copy.int16ChannelData {
            for c in 0..<channels { dst[c].update(from: src[c], count: Int(buffer.frameLength)) }
        }
        lock.lock()
        bytesPerFrame = max(1, Int(buffer.format.streamDescription.pointee.mBytesPerFrame))
        buffers.append(copy)
        lock.unlock()
    }

    func mark(_ range: NSRange, byteOffset: Int) {
        lock.lock()
        markers.append((range, AVAudioFramePosition(byteOffset / bytesPerFrame)))
        lock.unlock()
    }

    func take() -> ([AVAudioPCMBuffer], [(range: NSRange, frame: AVAudioFramePosition)]) {
        lock.lock()
        defer { lock.unlock() }
        return (buffers, markers)
    }
}

/// Recent loudness of the microphone, written on the audio thread.
nonisolated final class InputLevel: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Float = 0
    private var crossings: Float = 0

    func update(_ rms: Float, zeroCrossingRate: Float) {
        lock.lock()
        // Fast attack, slow release: a word stays "loud" for a moment after it ends.
        value = max(rms, value * 0.92)
        crossings = crossings * 0.6 + zeroCrossingRate * 0.4
        lock.unlock()
    }

    /// How often the signal crosses zero (0...1): high for hissing ("shhh"), low for vowels.
    var zeroCrossingRate: Float {
        lock.lock()
        defer { lock.unlock() }
        return crossings
    }

    var peak: Float {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// An engine handed from the setup queue to the main thread.
nonisolated final class BuiltEngine: @unchecked Sendable {
    let engine: AVAudioEngine?
    let player: AVAudioPlayerNode?
    let listening: Bool
    var errorCode = 0

    init(engine: AVAudioEngine?, player: AVAudioPlayerNode?, listening: Bool) {
        self.engine = engine
        self.player = player
        self.listening = listening
    }
}
