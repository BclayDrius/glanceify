import Foundation
import Translation

/// Translates lyric lines to English with the system's on-device translation, for tracks whose
/// video does not come with English captions. Nothing leaves the Mac.
nonisolated enum LyricsTranslator {
    enum Outcome: Sendable {
        case translated([String])
        /// The language pair is supported but its model is not downloaded yet.
        case needsDownload
        case unavailable
    }

    /// Translates `texts`, starting with the line at `startIndex` (the one being sung) and going
    /// on from there. `onProgress` gets every few finished lines as original-to-English pairs, so
    /// the first translations show within a second or two instead of after the whole song.
    static func translate(
        _ texts: [String],
        from sourceLanguage: String,
        to targetLanguage: String = "en",
        startIndex: Int = 0,
        onProgress: (@Sendable ([String: String]) async -> Void)? = nil
    ) async -> Outcome {
        guard !texts.isEmpty else { return .translated([]) }
        let source = Locale.Language(identifier: sourceLanguage)
        let target = Locale.Language(identifier: targetLanguage)

        // Note: a binary that records an older SDK than the system (see scripts/build-app.sh)
        // gets "supported" and `notInstalled` here even with the model on disk.
        let status = await LanguageAvailability().status(from: source, to: target)
        switch status {
        case .installed:
            break
        case .supported:
            Diagnostics.log("lyrics translation: \(sourceLanguage)→\(targetLanguage) model not downloaded")
            return .needsDownload
        default:
            return .unavailable
        }

        // Choruses repeat: translate each distinct line once, the upcoming ones first.
        let start = min(max(startIndex, 0), texts.count - 1)
        var order: [String] = []
        var seen: Set<String> = []
        for text in texts[start...] + texts[..<start] where !text.isEmpty && seen.insert(text).inserted {
            order.append(text)
        }
        guard !order.isEmpty else { return .translated(texts.map { _ in "" }) }

        let session = TranslationSession(installedSource: source, target: target)
        let requests = order.enumerated().map {
            TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset))
        }
        var translated: [String: String] = [:]
        var pending: [String: String] = [:]
        do {
            for try await response in session.translate(batch: requests) {
                guard let id = response.clientIdentifier.flatMap(Int.init), order.indices.contains(id) else { continue }
                let text = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
                translated[order[id]] = text
                pending[order[id]] = text
                if pending.count >= 4, let onProgress {
                    await onProgress(pending)
                    pending.removeAll()
                }
            }
            if !pending.isEmpty, let onProgress { await onProgress(pending) }
            return .translated(texts.map { translated[$0] ?? "" })
        } catch {
            Diagnostics.log("lyrics translation failed: \((error as NSError).domain) \((error as NSError).code)")
            return translated.isEmpty ? .unavailable : .translated(texts.map { translated[$0] ?? "" })
        }
    }
}
