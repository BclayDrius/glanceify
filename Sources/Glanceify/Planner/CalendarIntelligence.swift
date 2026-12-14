import Foundation

nonisolated struct ParsedCalendarMetadata: Equatable, Sendable {
    var displayTitle: String
    var displayNotes: String
    var isAISuggestion: Bool
    var isAIAdded: Bool
    var isPriority: Bool
    var source: String?
}

/// Metadata tagging, smart adaptive EKAlarm calculation, and semantic event deduplication
/// for calendar events and AI calendar suggestions.
nonisolated enum CalendarIntelligence {
    private static let urgentCues = [
        "urgente", "critico", "fecha limite", "deadline", "vence", "vencimiento",
        "pago", "factura", "impuesto", "medico", "emergencia", "bloqueado",
        "importante", "prioritario"
    ]

    private static let deadlineCues = [
        "fecha limite", "deadline", "entrega", "vence", "vencimiento", "cierre",
        "pago", "factura", "impuesto", "declaracion", "limite"
    ]

    private static let inPersonOrTravelCues = [
        "cita", "medico", "doctor", "clinica", "hospital", "veterinaria",
        "aeropuerto", "vuelo", "viaje", "presencial", "oficina", "visita",
        "recojo", "recoger"
    ]

    private static let meetingCues = [
        "reunion", "llamada", "call", "meet", "zoom", "presentacion",
        "demo", "entrevista", "cliente", "propuesta"
    ]

    private static let genericCalendarWords: Set<String> = [
        "reunion", "cita", "propuesta", "llamada", "evento", "revision",
        "recordatorio", "fecha", "limite", "presentacion", "sesion", "hora",
        "hoy", "manana", "doctor", "web", "chatbot", "caso", "dia"
    ]

    static func parseEventMetadata(title: String, notes: String?) -> ParsedCalendarMetadata {
        var cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var titleIsSuggestion = false
        var titleIsAI = false
        var titleIsPriority = false

        var changed = true
        while changed {
            changed = false
            let lower = cleanTitle.lowercased()
            let suggestionPrefixes = ["[sugerencia ia]", "[sugerencia]", "[ia?]", "sugerencia ia:"]
            for p in suggestionPrefixes where lower.hasPrefix(p) {
                titleIsSuggestion = true
                titleIsAI = true
                cleanTitle = String(cleanTitle.dropFirst(p.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
                break
            }
            if changed { continue }

            let aiPrefixes = ["[ia]", "ia:"]
            for p in aiPrefixes where lower.hasPrefix(p) {
                titleIsAI = true
                cleanTitle = String(cleanTitle.dropFirst(p.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
                break
            }
            if changed { continue }

            let prioPrefixes = ["[prioritario]", "[priority]", "prioritario:", "priority:"]
            for p in prioPrefixes where lower.hasPrefix(p) {
                titleIsPriority = true
                cleanTitle = String(cleanTitle.dropFirst(p.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
                break
            }
        }

        let rawNotes = (notes ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var cleanNotes = rawNotes
        var notesIsSuggestion = false
        var notesIsAI = false
        var notesIsPriority = false
        var extractedSource: String?

        if !rawNotes.isEmpty {
            // Check modern bracket header at start: "[IA · Sugerencia · Prioritario · Fuente: mensajes]\n..."
            if rawNotes.hasPrefix("["), let closeIdx = rawNotes.firstIndex(of: "]") {
                let headerContent = String(rawNotes[rawNotes.index(after: rawNotes.startIndex)..<closeIdx])
                let parts = headerContent.components(separatedBy: "·").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                let lowerParts = parts.map { $0.lowercased() }
                let hasKnownTag = lowerParts.contains { part in
                    part == "ia" || part == "sugerencia" || part == "prioritario" || part == "priority" || part.hasPrefix("fuente:")
                }
                if hasKnownTag {
                    for (idx, part) in parts.enumerated() {
                        let lp = lowerParts[idx]
                        if lp == "ia" {
                            notesIsAI = true
                        } else if lp == "sugerencia" {
                            notesIsSuggestion = true
                            notesIsAI = true
                        } else if lp == "prioritario" || lp == "priority" {
                            notesIsPriority = true
                        } else if lp.hasPrefix("fuente:") {
                            let src = String(part.dropFirst("fuente:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                            if !src.isEmpty { extractedSource = src }
                        }
                    }
                    let afterBracket = rawNotes[rawNotes.index(after: closeIdx)...]
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    cleanNotes = afterBracket.hasPrefix("—") || afterBracket.hasPrefix("-")
                        ? String(afterBracket.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                        : afterBracket
                }
            } else {
                // Check legacy prefixes: "Agregado automáticamente por IA (source): reason" or "Sugerido por IA (source): reason"
                let legacyMarkers = ["agregado automáticamente por ia", "agregado automaticamente por ia", "sugerido por ia"]
                let lowerNotes = rawNotes.lowercased()
                for marker in legacyMarkers where lowerNotes.hasPrefix(marker) {
                    notesIsAI = true
                    if marker.hasPrefix("sugerido") {
                        notesIsSuggestion = true
                    }
                    var remainder = String(rawNotes.dropFirst(marker.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if remainder.hasPrefix("("), let closeParen = remainder.firstIndex(of: ")") {
                        let src = String(remainder[remainder.index(after: remainder.startIndex)..<closeParen])
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if !src.isEmpty { extractedSource = src }
                        remainder = String(remainder[remainder.index(after: closeParen)...])
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    if remainder.hasPrefix(":") {
                        remainder = String(remainder.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    cleanNotes = remainder
                    break
                }
            }
        }

        let finalSuggestion = titleIsSuggestion || notesIsSuggestion
        let finalAI = finalSuggestion || titleIsAI || notesIsAI
        let finalPriority = titleIsPriority || notesIsPriority

        return ParsedCalendarMetadata(
            displayTitle: cleanTitle.isEmpty ? title : cleanTitle,
            displayNotes: cleanNotes,
            isAISuggestion: finalSuggestion,
            isAIAdded: finalAI,
            isPriority: finalPriority,
            source: extractedSource
        )
    }

    static func encodeTitle(_ cleanTitle: String, isAISuggestion: Bool) -> String {
        let stripped = parseEventMetadata(title: cleanTitle, notes: nil).displayTitle
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else { return "" }
        return isAISuggestion ? "[Sugerencia IA] \(stripped)" : stripped
    }

    static func encodeNotes(
        _ cleanNotes: String?,
        isAIAdded: Bool,
        isAISuggestion: Bool,
        isPriority: Bool,
        source: String? = nil
    ) -> String? {
        let parsedNotes = parseEventMetadata(title: "", notes: cleanNotes)
        let body = parsedNotes.displayNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveAI = isAIAdded || isAISuggestion
        let resolvedSource = (source ?? parsedNotes.source)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "]", with: "")
            .replacingOccurrences(of: "·", with: "-")

        var tags: [String] = []
        if effectiveAI { tags.append("IA") }
        if isAISuggestion { tags.append("Sugerencia") }
        if isPriority { tags.append("Prioritario") }
        if effectiveAI, let src = resolvedSource, !src.isEmpty {
            tags.append("Fuente: \(src)")
        }

        if tags.isEmpty {
            return body.isEmpty ? nil : body
        }
        let header = "[\(tags.joined(separator: " · "))]"
        return body.isEmpty ? header : "\(header)\n\(body)"
    }

    static func resolvePriority(explicit: Bool?, title: String, reason: String?) -> Bool {
        if explicit == true { return true }
        if parseEventMetadata(title: title, notes: reason).isPriority { return true }
        let norm = TodoCurator.normalizeKey("\(title) \(reason ?? "")")
        return urgentCues.contains { norm.contains($0) }
    }

    static func smartAlarmMinutes(
        start: Date,
        end: Date,
        isAllDay: Bool,
        title: String,
        notes: String?,
        isPriority: Bool,
        isAISuggestion: Bool,
        now: Date = Date()
    ) -> [Int] {
        let leadMinutes = Int(floor(start.timeIntervalSince(now) / 60.0))
        guard leadMinutes > 0 else { return [] }

        let maxCount = isPriority ? 3 : 2
        if isAllDay {
            let candidates = isPriority ? [2880, 1440, 900] : [1440, 900]
            var valid = candidates.filter { $0 < leadMinutes }
            if valid.isEmpty {
                if let fallback = [900, 120, 60, 15, 0].first(where: { $0 < leadMinutes }) {
                    valid = [fallback]
                }
            }
            return Array(Set(valid)).sorted(by: >).prefix(maxCount).map { $0 }
        }

        let norm = TodoCurator.normalizeKey("\(parseEventMetadata(title: title, notes: notes).displayTitle) \(notes ?? "")")
        let isDeadline = deadlineCues.contains { norm.contains($0) }
        let isInPersonOrTravel = inPersonOrTravelCues.contains { norm.contains($0) }
        let isMeeting = meetingCues.contains { norm.contains($0) }
        let durationMinutes = max(15, Int(end.timeIntervalSince(start) / 60.0))

        let candidates: [Int]
        if isPriority {
            if leadMinutes > 360 {
                if isDeadline {
                    candidates = [2880, 1440, 180, 30]
                } else if isInPersonOrTravel {
                    candidates = [1440, 120, 30]
                } else if isAISuggestion {
                    candidates = [1440, 120, 15]
                } else {
                    candidates = [1440, 60, 15]
                }
            } else if leadMinutes > 60 {
                candidates = [120, 60, 15, 5]
            } else {
                candidates = [30, 15, 5, 0]
            }
        } else {
            if leadMinutes > 360 {
                if isDeadline {
                    candidates = [1440, 120]
                } else if isAISuggestion {
                    candidates = leadMinutes > 1500 ? [1440, 60] : [120, 30]
                } else if isInPersonOrTravel {
                    candidates = [120, 30]
                } else if isMeeting || durationMinutes >= 60 {
                    candidates = [60, 15]
                } else {
                    candidates = [30, 10]
                }
            } else if leadMinutes > 60 {
                candidates = (isInPersonOrTravel || isAISuggestion) ? [120, 30] : [60, 15]
            } else {
                candidates = [15, 10, 5, 0]
            }
        }

        let strictlyBefore = Array(Set(candidates.filter { $0 > 0 && $0 < leadMinutes })).sorted(by: >)
        if !strictlyBefore.isEmpty {
            return Array(strictlyBefore.prefix(maxCount))
        }

        // Event is imminent (<= smallest positive candidate): pick the best fitting short offset or 0 at start.
        if let fallback = [30, 15, 10, 5, 0].first(where: { $0 < leadMinutes }) {
            return [fallback]
        }
        return [0]
    }

    static func formatAlarmOffset(_ minutes: Int, compact: Bool = false) -> String {
        if minutes <= 0 {
            return compact ? "0m" : locOffMain("At start", "Al inicio")
        }
        if minutes < 60 {
            return compact ? "\(minutes)m" : locOffMain("\(minutes) min before", "\(minutes) min antes")
        }
        if minutes < 1440 {
            let hours = minutes / 60
            let rem = minutes % 60
            if rem == 0 {
                return compact ? "\(hours)h" : locOffMain("\(hours) h before", "\(hours) h antes")
            }
            return compact ? "\(hours)h\(rem)m" : locOffMain("\(hours) h \(rem) min before", "\(hours) h \(rem) min antes")
        }
        let days = minutes / 1440
        let remHours = (minutes % 1440) / 60
        if remHours == 0 {
            if compact { return "\(days)d" }
            return days == 1 ? locOffMain("1 day before", "1 día antes") : locOffMain("\(days) days before", "\(days) días antes")
        }
        return compact ? "\(days)d\(remHours)h" : locOffMain("\(days) d \(remHours) h before", "\(days) d \(remHours) h antes")
    }

    static func alarmSummary(_ minutes: [Int], compact: Bool = true) -> String {
        let sorted = Array(Set(minutes)).sorted(by: >)
        guard !sorted.isEmpty else { return "" }
        return sorted.map { formatAlarmOffset($0, compact: compact) }.joined(separator: " · ")
    }

    static func smartAlarmDescription(
        title: String,
        notes: String?,
        isAllDay: Bool,
        isPriority: Bool,
        isAISuggestion: Bool,
        count: Int
    ) -> String {
        let norm = TodoCurator.normalizeKey("\(parseEventMetadata(title: title, notes: notes).displayTitle) \(notes ?? "")")
        let kindLabel: String
        if isAllDay {
            kindLabel = locOffMain("all day", "todo el día")
        } else if deadlineCues.contains(where: { norm.contains($0) }) {
            kindLabel = locOffMain("deadline", "fecha límite")
        } else if inPersonOrTravelCues.contains(where: { norm.contains($0) }) {
            kindLabel = locOffMain("appointment", "cita")
        } else if meetingCues.contains(where: { norm.contains($0) }) {
            kindLabel = locOffMain("meeting", "reunión")
        } else {
            kindLabel = isAISuggestion ? locOffMain("suggestion", "sugerencia") : locOffMain("event", "evento")
        }

        let levelLabel = isPriority
            ? locOffMain("priority", "prioritario")
            : (isAISuggestion ? locOffMain("normal suggestion", "sugerencia normal") : locOffMain("normal", "normal"))
        let avisos = count == 1 ? locOffMain("1 alert", "1 aviso") : locOffMain("\(count) alerts", "\(count) avisos")
        return locOffMain("Adapted: \(levelLabel) · \(kindLabel) · \(avisos)", "Adaptado: \(levelLabel) · \(kindLabel) · \(avisos)")
    }

    static func distinctiveTokens(in title: String) -> Set<String> {
        let clean = parseEventMetadata(title: title, notes: nil).displayTitle
        let tokens = TodoCurator.significantTokens(clean)
        return Set(tokens.filter { $0.count >= 4 && !genericCalendarWords.contains($0) })
    }

    static func areEventsMatching(
        titleA: String,
        startA: Date,
        notesA: String?,
        isAIA: Bool,
        titleB: String,
        startB: Date,
        notesB: String?,
        isAIB: Bool
    ) -> Bool {
        let cleanA = parseEventMetadata(title: titleA, notes: notesA).displayTitle
        let cleanB = parseEventMetadata(title: titleB, notes: notesB).displayTitle
        let delta = abs(startA.timeIntervalSince(startB))

        if delta <= 10_800 && TodoCurator.areTodosSimilar(titleA: cleanA, notesA: notesA, titleB: cleanB, notesB: notesB) {
            return true
        }

        if delta <= 1_800 && (isAIA || isAIB) {
            let distinctA = distinctiveTokens(in: cleanA)
            let distinctB = distinctiveTokens(in: cleanB)
            if !distinctA.isEmpty && !distinctA.isDisjoint(with: distinctB) {
                return true
            }
        }
        return false
    }

    static func matchesDismissedSignature(
        title: String,
        start: Date,
        dismissedTitle: String,
        dismissedStart: Date
    ) -> Bool {
        let cleanA = parseEventMetadata(title: title, notes: nil).displayTitle
        let cleanB = parseEventMetadata(title: dismissedTitle, notes: nil).displayTitle
        let delta = abs(start.timeIntervalSince(dismissedStart))
        let sameDay = ClockModel.calendar.isDate(start, inSameDayAs: dismissedStart)
        guard delta <= 6 * 3600 || sameDay else { return false }

        if TodoCurator.areTodosSimilar(titleA: cleanA, titleB: cleanB) {
            return true
        }
        if sameDay || delta <= 3600 {
            let distinctA = distinctiveTokens(in: cleanA)
            let distinctB = distinctiveTokens(in: cleanB)
            if !distinctA.isEmpty && !distinctA.isDisjoint(with: distinctB) {
                return true
            }
        }
        return false
    }
}
