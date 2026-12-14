import Foundation

nonisolated struct SnapshotTodo: Sendable {
    var index: Int
    var id: String
    var title: String
    var notes: String
    var isAI: Bool
    var isPriority: Bool
    var isReviewed: Bool
    var ageHours: Int
    var sightings: Int
}

nonisolated struct AIModelResponse: Decodable, Sendable {
    struct TodoOut: Decodable, Sendable {
        var title: String?
        var reason: String?
        var is_priority: Bool?
    }
    struct TodoMergeOut: Decodable, Sendable {
        var keep_index: Int?
        var remove_indices: [Int]?
        var combined_title: String?
        var combined_notes: String?
        var is_priority: Bool?
    }
    struct EventOut: Decodable, Sendable {
        var title: String?
        var start_iso: String?
        var duration_minutes: Int?
        var source: String?
        var reason: String?
        var high_confidence: Bool?
        var is_priority: Bool?
    }
    struct ReplyDraftOut: Decodable, Sendable {
        var to: String?
        var channel: String?
        var about: String?
        var draft: String?
    }
    var reply_drafts: [ReplyDraftOut]?
    var current_focus: String?
    var morning_summary: String?
    var day_structure: [String]?
    var jarvis_speech_en: String?
    var todos: [TodoOut]?
    var completed_todo_indices: [Int]?
    var remove_todo_indices: [Int]?
    var prioritize_todo_indices: [Int]?
    var merged_todos: [TodoMergeOut]?
    var calendar_events: [EventOut]?
    var night_note: String?
}

/// Tag parsing, similarity deduplication, Git-based completion checks, and conservative
/// priority escalation rules for Apple Reminders.
nonisolated enum TodoCurator {
    static let normalEscalationAgeSeconds: TimeInterval = 48 * 3600
    static let imminentDueWindowSeconds: TimeInterval = 24 * 3600
    static let minEscalationSightings = 3

    private static let urgentCues = [
        "urgente", "critico", "factura", "pago", "cobro", "impuesto",
        "vence", "deadline", "entrega", "bloqueado", "produccion", "seguridad", "cliente"
    ]

    @MainActor
    @discardableResult
    static func curateAndReconcileTodos(
        parsed: AIModelResponse?,
        snapshotTodos: [SnapshotTodo],
        gitRepos: [String],
        now: Date,
        incrementSightings: Bool,
        sightingCounts: inout [String: Int]
    ) -> String {
        guard PlannerStore.shared.reminderAccess == .granted else {
            return loc("No access to Reminders", "Sin acceso a Recordatorios")
        }

        let idByIndex = Dictionary(uniqueKeysWithValues: snapshotTodos.map { ($0.index, $0.id) })
        var removedIDs = Set<String>()
        var completedCount = 0
        var mergedCount = 0
        var prioritizedCount = 0
        var removedCount = 0

        // 1. Apply AI curation decisions mapped safely via snapshot index -> reminder ID.
        if let parsed {
            for idx in parsed.completed_todo_indices ?? [] {
                guard let id = idByIndex[idx],
                      !removedIDs.contains(id),
                      PlannerStore.shared.todos.contains(where: { $0.id == id }) else { continue }
                PlannerStore.shared.complete(id)
                removedIDs.insert(id)
                sightingCounts.removeValue(forKey: id)
                completedCount += 1
            }

            for idx in parsed.remove_todo_indices ?? [] {
                guard let id = idByIndex[idx],
                      !removedIDs.contains(id),
                      let todo = PlannerStore.shared.todos.first(where: { $0.id == id }),
                      isIATagged(todo.title) else { continue }
                PlannerStore.shared.delete(id)
                removedIDs.insert(id)
                sightingCounts.removeValue(forKey: id)
                removedCount += 1
            }

            for merge in parsed.merged_todos ?? [] {
                guard let keepIdx = merge.keep_index,
                      let keepID = idByIndex[keepIdx],
                      !removedIDs.contains(keepID),
                      let keepTodo = PlannerStore.shared.todos.first(where: { $0.id == keepID }) else { continue }

                let dupTodos = (merge.remove_indices ?? [])
                    .compactMap { idByIndex[$0] }
                    .filter { $0 != keepID && !removedIDs.contains($0) }
                    .compactMap { rid in PlannerStore.shared.todos.first(where: { $0.id == rid }) }
                guard !dupTodos.isEmpty else { continue }

                let keepAsAI = isIATagged(keepTodo.title) && dupTodos.allSatisfy { isIATagged($0.title) }
                let rawCombined = merge.combined_title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let baseTitle = cleanTodoTitle(rawCombined.isEmpty ? keepTodo.title : rawCombined)
                let finalTitle = keepAsAI ? "[IA] \(baseTitle)" : baseTitle
                let combinedNotes = combineNotes([merge.combined_notes, keepTodo.notes] + dupTodos.map(\.notes))
                let combinedPriority = (merge.is_priority == true) || keepTodo.isPriority || dupTodos.contains(where: \.isPriority)
                let combinedDue = keepTodo.due ?? dupTodos.compactMap(\.due).min()
                let wasReviewed = keepTodo.isReviewed || dupTodos.contains(where: \.isReviewed)

                PlannerStore.shared.updateTodo(
                    id: keepID,
                    title: finalTitle,
                    notes: combinedNotes,
                    due: combinedDue,
                    isPriority: combinedPriority,
                    markAsReviewed: wasReviewed
                )
                for dup in dupTodos {
                    PlannerStore.shared.delete(dup.id)
                    removedIDs.insert(dup.id)
                    sightingCounts.removeValue(forKey: dup.id)
                    mergedCount += 1
                }
            }

            var aiPrioritizedThisScan = 0
            for idx in parsed.prioritize_todo_indices ?? [] {
                guard aiPrioritizedThisScan < 2 else { break }
                guard let id = idByIndex[idx],
                      !removedIDs.contains(id),
                      let todo = PlannerStore.shared.todos.first(where: { $0.id == id }),
                      !todo.isReviewed,
                      !todo.isPriority else { continue }
                let hasImminentDue = todo.due.map { $0 <= now.addingTimeInterval(imminentDueWindowSeconds) } ?? false
                let ageSeconds = todo.createdAt.map { now.timeIntervalSince($0) } ?? 0
                guard hasImminentDue || (ageSeconds >= 24 * 3600 && matchesUrgentCue(todo)) else { continue }
                PlannerStore.shared.setPriority(id, isPriority: true)
                prioritizedCount += 1
                aiPrioritizedThisScan += 1
            }
        }

        // 2. Deterministic Git fulfillment check: auto-complete todos already fulfilled in local repos.
        if !gitRepos.isEmpty {
            for todo in PlannerStore.shared.todos {
                let isAI = isIATagged(todo.title)
                guard isAI || isCommitOrPushIntent(title: todo.title) else { continue }
                if isTodoFulfilledByGitRepos(title: todo.title, notes: todo.notes, gitRepos: gitRepos) {
                    PlannerStore.shared.complete(todo.id)
                    sightingCounts.removeValue(forKey: todo.id)
                    completedCount += 1
                }
            }
        }

        // 3. Deterministic duplicate & similar todo consolidation.
        let activeSnapshot = PlannerStore.shared.todos
        var visited = Set<String>()
        for i in 0..<activeSnapshot.count {
            let anchor = activeSnapshot[i]
            guard !visited.contains(anchor.id) else { continue }
            visited.insert(anchor.id)

            var cluster: [TodoItem] = [anchor]
            for j in (i + 1)..<activeSnapshot.count {
                let candidate = activeSnapshot[j]
                guard !visited.contains(candidate.id) else { continue }
                if areTodosSimilar(titleA: anchor.title, notesA: anchor.notes, titleB: candidate.title, notesB: candidate.notes) {
                    cluster.append(candidate)
                    visited.insert(candidate.id)
                }
            }

            guard cluster.count > 1 else { continue }
            let sortedCluster = cluster.sorted { lhs, rhs in
                let lhsUser = !isIATagged(lhs.title)
                let rhsUser = !isIATagged(rhs.title)
                if lhsUser != rhsUser { return lhsUser }
                if lhs.isPriority != rhs.isPriority { return lhs.isPriority }
                if lhs.isReviewed != rhs.isReviewed { return lhs.isReviewed }
                if (lhs.due != nil) != (rhs.due != nil) { return lhs.due != nil }
                return (lhs.createdAt ?? .distantFuture) < (rhs.createdAt ?? .distantFuture)
            }
            let keep = sortedCluster[0]
            let duplicates = Array(sortedCluster.dropFirst())
            let combinedNotes = combineNotes([keep.notes] + duplicates.map(\.notes))
            let combinedPriority = sortedCluster.contains(where: \.isPriority)
            let combinedDue = keep.due ?? duplicates.compactMap(\.due).min()
            let wasReviewed = sortedCluster.contains(where: \.isReviewed)

            PlannerStore.shared.updateTodo(
                id: keep.id,
                title: keep.title,
                notes: combinedNotes,
                due: combinedDue,
                isPriority: combinedPriority,
                markAsReviewed: wasReviewed
            )
            for dup in duplicates {
                PlannerStore.shared.delete(dup.id)
                sightingCounts.removeValue(forKey: dup.id)
                mergedCount += 1
            }
        }

        // 4. Track hourly sightings, escalate only imminent/urgent unattended todos, and prune accumulated [IA] clutter.
        let currentActive = PlannerStore.shared.todos
        var nextSightings: [String: Int] = [:]
        for todo in currentActive where !todo.isReviewed {
            let prev = sightingCounts[todo.id] ?? 0
            let next = incrementSightings ? (prev + 1) : prev
            if next > 0 {
                nextSightings[todo.id] = next
            }
        }
        sightingCounts = nextSightings

        for todo in currentActive where !todo.isReviewed && !todo.isPriority {
            let sightings = nextSightings[todo.id] ?? 0
            if shouldEscalateToPriority(todo, now: now, sightings: sightings) {
                PlannerStore.shared.setPriority(todo.id, isPriority: true)
                prioritizedCount += 1
            }
        }

        // Prune stale non-priority [IA] items that accumulate (>= 3 sightings without priority, or > 5 active non-priority [IA]).
        let afterEscalation = PlannerStore.shared.todos
        let aiNonPriority = afterEscalation.filter { isIATagged($0.title) && !$0.isPriority }
        var prunedIDs = Set<String>()

        for todo in aiNonPriority where (nextSightings[todo.id] ?? 0) >= 3 {
            PlannerStore.shared.delete(todo.id)
            prunedIDs.insert(todo.id)
            sightingCounts.removeValue(forKey: todo.id)
            removedCount += 1
        }

        let remainingAI = aiNonPriority.filter { !prunedIDs.contains($0.id) }
        if remainingAI.count > 5 {
            let sortedOldestFirst = remainingAI.sorted { lhs, rhs in
                let sL = nextSightings[lhs.id] ?? 0
                let sR = nextSightings[rhs.id] ?? 0
                if sL != sR { return sL > sR }
                return (lhs.createdAt ?? .distantPast) < (rhs.createdAt ?? .distantPast)
            }
            for todo in sortedOldestFirst.prefix(remainingAI.count - 5) {
                PlannerStore.shared.delete(todo.id)
                sightingCounts.removeValue(forKey: todo.id)
                removedCount += 1
            }
        }

        var summaryParts: [String] = []
        if completedCount > 0 { summaryParts.append(loc("\(completedCount) done", "\(completedCount) cumplido\(completedCount == 1 ? "" : "s")")) }
        if mergedCount > 0 { summaryParts.append(loc("\(mergedCount) merged", "\(mergedCount) combinado\(mergedCount == 1 ? "" : "s")")) }
        if prioritizedCount > 0 { summaryParts.append(loc("\(prioritizedCount) prioritized", "\(prioritizedCount) priorizado\(prioritizedCount == 1 ? "" : "s")")) }
        if removedCount > 0 { summaryParts.append(loc("\(removedCount) cleared", "\(removedCount) depurado\(removedCount == 1 ? "" : "s")")) }
        let summary = summaryParts.isEmpty
            ? loc("List reviewed: no duplicates or backlog", "Lista revisada: sin duplicados ni acumulados")
            : summaryParts.joined(separator: " · ")
        if !summaryParts.isEmpty {
            Diagnostics.log("ai-agent todos curation: \(summary)")
        }
        return summary
    }

    static func matchesUrgentCue(_ todo: TodoItem) -> Bool {
        let haystack = normalizeKey("\(cleanTodoTitle(todo.title)) \(todo.notes ?? "")")
        return urgentCues.contains { haystack.contains($0) }
    }

    /// Only escalates unattended reminders that are overdue / due within 24 hours, or match
    /// explicit urgent keywords after remaining unattended for 48+ hours across 3+ scans.
    static func shouldEscalateToPriority(_ todo: TodoItem, now: Date, sightings: Int) -> Bool {
        guard !todo.isReviewed, !todo.isPriority, !todo.isCompleted else { return false }
        if let due = todo.due {
            return due <= now.addingTimeInterval(imminentDueWindowSeconds)
        }
        guard matchesUrgentCue(todo),
              let createdAt = todo.createdAt else {
            return false
        }
        let ageSeconds = now.timeIntervalSince(createdAt)
        return ageSeconds >= normalEscalationAgeSeconds && sightings >= minEscalationSightings
    }

    static func stripIATag(_ title: String) -> String {
        var s = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var changed = true
        while changed {
            changed = false
            let lower = s.lowercased()
            for prefix in ["[ia]", "ia:"] where lower.hasPrefix(prefix) {
                s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
                break
            }
        }
        return s
    }

    static func isIATagged(_ title: String) -> Bool {
        let lower = stripPriorityPrefixesOnly(title).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("[ia]") || lower.hasPrefix("ia:")
    }

    static func isPriorityTagged(_ title: String) -> Bool {
        let lower = stripIATag(title).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("[prioritario]") || lower.hasPrefix("prioritario:")
            || lower.hasPrefix("[priority]") || lower.hasPrefix("priority:")
    }

    static func stripPriorityTag(_ title: String) -> String {
        let hadIA = isIATagged(title)
        let clean = cleanTodoTitle(title)
        guard !clean.isEmpty else { return "" }
        return hadIA ? "[IA] \(clean)" : clean
    }

    static func cleanTodoTitle(_ title: String) -> String {
        var s = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var changed = true
        while changed {
            changed = false
            let afterIA = stripIATag(s)
            if afterIA != s {
                s = afterIA
                changed = true
            }
            let afterPriority = stripPriorityPrefixesOnly(s)
            if afterPriority != s {
                s = afterPriority
                changed = true
            }
        }
        return s
    }

    private static func stripPriorityPrefixesOnly(_ title: String) -> String {
        var s = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var changed = true
        while changed {
            changed = false
            let lower = s.lowercased()
            for prefix in ["[prioritario]", "prioritario:", "[priority]", "priority:"] where lower.hasPrefix(prefix) {
                s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
                break
            }
        }
        return s
    }

    static func significantTokens(_ text: String) -> Set<String> {
        let stopwords: Set<String> = [
            "el", "la", "los", "las", "un", "una", "unos", "unas", "de", "del", "al", "a",
            "en", "con", "por", "para", "y", "o", "u", "que", "se", "su", "sus", "mi", "mis",
            "tu", "tus", "es", "son", "esta", "este", "esto", "ese", "esa", "hay", "hacer",
            "revisar", "pendiente", "pendientes", "tarea", "tareas", "ia", "prioritario",
            "the", "and", "for", "with", "to", "of", "in", "on", "is", "are", "from", "by", "at"
        ]
        let tokens = normalizeKey(cleanTodoTitle(text))
            .split(separator: " ")
            .map(String.init)
            .filter { $0.count > 1 && !stopwords.contains($0) }
        return Set(tokens)
    }

    static func areTodosSimilar(
        titleA: String,
        notesA: String? = nil,
        titleB: String,
        notesB: String? = nil
    ) -> Bool {
        let keyA = normalizeKey(cleanTodoTitle(titleA))
        let keyB = normalizeKey(cleanTodoTitle(titleB))
        guard !keyA.isEmpty, !keyB.isEmpty else { return false }
        if keyA == keyB { return true }
        if (keyA.contains(keyB) || keyB.contains(keyA)) && min(keyA.count, keyB.count) >= 10 {
            return true
        }
        let tokensA = significantTokens(titleA)
        let tokensB = significantTokens(titleB)
        guard !tokensA.isEmpty, !tokensB.isEmpty else { return false }
        let overlap = tokensA.intersection(tokensB).count
        guard overlap >= 2 else { return false }
        let overlapCoeff = Double(overlap) / Double(min(tokensA.count, tokensB.count))
        let jaccard = Double(overlap) / Double(tokensA.union(tokensB).count)
        return overlapCoeff >= 0.5 || jaccard >= 0.45
    }

    static func isCommitOrPushIntent(title: String) -> Bool {
        let norm = normalizeKey(cleanTodoTitle(title))
        let cues = ["commit", "commitear", "push", "subir cambios", "cambios sin commit", "guardar cambios", "git status", "working tree"]
        return cues.contains { norm.contains($0) }
    }

    static func isTodoFulfilledByGitRepos(title: String, notes: String? = nil, gitRepos: [String]) -> Bool {
        guard !gitRepos.isEmpty else { return false }
        let cleanedTitle = cleanTodoTitle(title)
        let fullText = "\(cleanedTitle) \(notes ?? "")"
        let fullNorm = normalizeKey(fullText)
        let titleTokens = significantTokens(cleanedTitle)
        let fullTokens = significantTokens(fullText)
        let commitIntent = isCommitOrPushIntent(title: cleanedTitle)

        for repoLine in gitRepos {
            guard let bracketRange = repoLine.range(of: " [") else { continue }
            let repoNameRaw = String(repoLine[..<bracketRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let repoNorm = normalizeKey(repoNameRaw)
            let repoTokens = significantTokens(repoNameRaw)
            guard !repoNorm.isEmpty else { continue }

            let mentionsRepo = fullNorm.contains(repoNorm)
                || (!repoTokens.isEmpty && repoTokens.isSubset(of: fullTokens))
            guard mentionsRepo else { continue }

            let afterBracket = String(repoLine[bracketRange.upperBound...])
            let isClean = afterBracket.contains("]: limpio")

            if commitIntent && isClean {
                return true
            }

            if let commitsMarker = afterBracket.range(of: "últimos commits: ") ?? afterBracket.range(of: "último: ") {
                let commitsPart = String(afterBracket[commitsMarker.upperBound...])
                let commitTokens = significantTokens(commitsPart)
                let nonRepoTitleTokens = titleTokens
                    .subtracting(repoTokens)
                    .subtracting(["commit", "push", "git", "cambios", "repositorio", "repo"])
                if nonRepoTitleTokens.count >= 2 {
                    let matched = nonRepoTitleTokens.intersection(commitTokens).count
                    if matched >= 2 && (Double(matched) / Double(nonRepoTitleTokens.count) >= 0.5 || matched >= 3) {
                        return true
                    }
                }
            }
        }
        return false
    }

    static func combineNotes(_ rawNotes: [String?]) -> String? {
        var unique: [String] = []
        var seenKeys = Set<String>()
        let genericNote = "sugerido automaticamente por ia"
        for raw in rawNotes {
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { continue }
            for segment in trimmed.components(separatedBy: " · ") {
                let part = segment.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !part.isEmpty else { continue }
                let key = normalizeKey(part)
                guard !key.isEmpty, !seenKeys.contains(key) else { continue }
                seenKeys.insert(key)
                unique.append(part)
            }
        }
        if unique.count > 1 {
            unique.removeAll { normalizeKey($0) == genericNote }
        }
        return unique.isEmpty ? nil : unique.joined(separator: " · ")
    }

    static func normalizeKey(_ text: String) -> String {
        text.lowercased()
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: ClockModel.locale)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
