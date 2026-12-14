import AppKit
import EventKit

nonisolated struct AgendaEvent: Identifiable, Equatable, Sendable {
    var id: String
    /// Raw `EKEvent.eventIdentifier` used to look up and edit the event in EventKit.
    var rawIdentifier: String = ""
    var title: String
    var start: Date
    var end: Date
    var isAllDay: Bool
    var calendarColor: RGBA
    var isToday: Bool = false
    var isTomorrow: Bool
    var calendarTitle: String = ""
    var notes: String? = nil
    var isAISuggestion: Bool = false
    var isAIAdded: Bool = false
    var isPriority: Bool = false
    var alarmMinutesBefore: [Int] = []

    var displayTitle: String {
        CalendarIntelligence.parseEventMetadata(title: title, notes: notes).displayTitle
    }

    var displayNotes: String {
        CalendarIntelligence.parseEventMetadata(title: title, notes: notes).displayNotes
    }
}

nonisolated struct TodoItem: Identifiable, Equatable, Sendable {
    var id: String
    var title: String
    var due: Date?
    var notes: String? = nil
    var isCompleted: Bool = false
    var completionDate: Date? = nil
    var isPriority: Bool = false
    var createdAt: Date? = nil
    var isReviewed: Bool = false
}

nonisolated enum AccessState: Equatable, Sendable {
    case unknown, granted, notDetermined, denied
}

private nonisolated struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
}

/// Calendar events and Apple Reminders through EventKit. Reminders are the to-do store so
/// items can also be added from the iPhone.
@Observable
final class PlannerStore {
    static let shared = PlannerStore()

    static let todosDidUpdateNotification = Notification.Name("gfy.plannerTodosDidUpdate")
    static let eventsDidUpdateNotification = Notification.Name("gfy.plannerEventsDidUpdate")
    nonisolated static let upcomingWindowDays = 30
    private(set) var eventAccess = AccessState.unknown
    private(set) var reminderAccess = AccessState.unknown
    private(set) var events: [AgendaEvent] = []
    private(set) var todos: [TodoItem] = []
    private(set) var completedTodos: [TodoItem] = []
    private(set) var todoListName = ""
    private(set) var lastError: String?
    /// Bumped whenever events are added/updated/deleted so expanded Calendar views refresh immediately.
    private(set) var calendarRevision = 0

    @ObservationIgnored private static let orderDefaultsKey = "Glanceify.todoOrder"
    @ObservationIgnored private static let reviewedDefaultsKey = "Glanceify.todoReviewedIDs"
    @ObservationIgnored private let store = EKEventStore()
    @ObservationIgnored private let ekQueue = DispatchQueue(label: "app.glanceify.Glanceify.eventkit", qos: .userInitiated)
    @ObservationIgnored private var lastLocalMutationAt: Date = .distantPast
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var pending: DispatchWorkItem?
    @ObservationIgnored private var minuteTimer: Timer?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var isActive = true
    @ObservationIgnored private var hasLoadedEventsOnce = false
    @ObservationIgnored private var hasLoadedTodosOnce = false

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        if Demo.isOn {
            eventAccess = .granted
            reminderAccess = .granted
            events = DemoData.events
            todos = DemoData.todos
            completedTodos = DemoData.completedTodos
            todoListName = loc("Reminders", "Recordatorios")
            hasLoadedEventsOnce = true
            hasLoadedTodosOnce = true
            return
        }
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { _ in
            MainActor.assumeIsolated { PlannerStore.shared.scheduleRefresh() }
        }
        scheduleMinuteTimer()
        refresh()
        // First run: ask once for each store the enabled widgets need.
        let enabled = AppState.shared.config.widgets.enabled
        if enabled.contains(WidgetKind.calendar.rawValue), eventAccess == .notDetermined { requestAccess(for: .event) }
        if enabled.contains(WidgetKind.todos.rawValue), reminderAccess == .notDetermined { requestAccess(for: .reminder) }
    }

    func setActive(_ active: Bool) {
        if Demo.isOn { isActive = active; return }
        guard isActive != active else { return }
        isActive = active
        if active {
            if started {
                refreshEvents()
                scheduleMinuteTimer()
            }
        } else {
            minuteTimer?.invalidate()
            minuteTimer = nil
        }
    }

    private func scheduleMinuteTimer() {
        minuteTimer?.invalidate()
        minuteTimer = nil
        guard isActive else { return }
        // Past events drop off and "tomorrow" rolls over without any store change.
        let timer = Timer(timeInterval: 60, repeats: true) { _ in
            MainActor.assumeIsolated { PlannerStore.shared.refreshEvents() }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        minuteTimer = timer
    }

    private static func state(_ status: EKAuthorizationStatus) -> AccessState {
        switch status {
        case .fullAccess: return .granted
        case .notDetermined: return .notDetermined
        default: return .denied
        }
    }

    func refresh() {
        if Demo.isOn { return }
        eventAccess = Self.state(EKEventStore.authorizationStatus(for: .event))
        reminderAccess = Self.state(EKEventStore.authorizationStatus(for: .reminder))
        refreshEvents()
        refreshTodos()
    }

    private func scheduleRefresh() {
        pending?.cancel()
        let sinceMutation = Date().timeIntervalSince(lastLocalMutationAt)
        let delay: TimeInterval = sinceMutation < 1.5 ? 1.6 : 0.45
        let work = DispatchWorkItem { MainActor.assumeIsolated { PlannerStore.shared.refresh() } }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Asks for access the first time; once denied, only System Settings can change it.
    func requestAccess(for type: EKEntityType) {
        let status = EKEventStore.authorizationStatus(for: type)
        if status == .notDetermined {
            Self.requestAccessOffMain(storeBox: UncheckedBox(value: store), type: type) {
                MainActor.assumeIsolated { PlannerStore.shared.refresh() }
            }
        } else {
            let pane = type == .event ? "Privacy_Calendars" : "Privacy_Reminders"
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    nonisolated private static func requestAccessOffMain(
        storeBox: UncheckedBox<EKEventStore>,
        type: EKEntityType,
        completion: @escaping @Sendable () -> Void
    ) {
        let done: @Sendable (Bool, Error?) -> Void = { _, _ in
            DispatchQueue.main.async { completion() }
        }
        if type == .event {
            storeBox.value.requestFullAccessToEvents(completion: done)
        } else {
            storeBox.value.requestFullAccessToReminders(completion: done)
        }
    }

    // MARK: Events

    var calendarNames: [String] {
        guard eventAccess == .granted else { return [] }
        return store.calendars(for: .event).map(\.title).sorted()
    }

    var aiSuggestionEvents: [AgendaEvent] {
        events.filter(\.isAISuggestion)
    }

    var priorityEvents: [AgendaEvent] {
        events.filter(\.isPriority)
    }

    var confirmedEvents: [AgendaEvent] {
        events.filter { !$0.isAISuggestion }
    }

    private func refreshEvents() {
        if Demo.isOn { return }
        guard eventAccess == .granted else {
            if !events.isEmpty { events = [] }
            return
        }
        let chosenCalendars = AppState.shared.config.widgets.calendar.calendars
        let box = UncheckedBox(value: store)
        ekQueue.async {
            let fetched = Self.fetchUpcomingEvents(store: box.value, chosenCalendarTitles: chosenCalendars)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let changed = PlannerStore.shared.events != fetched
                    if changed {
                        PlannerStore.shared.events = fetched
                    }
                    let firstLoad = !PlannerStore.shared.hasLoadedEventsOnce
                    PlannerStore.shared.hasLoadedEventsOnce = true
                    PlannerStore.shared.calendarRevision &+= 1
                    if changed || firstLoad {
                        NotificationCenter.default.post(name: PlannerStore.eventsDidUpdateNotification, object: nil)
                    }
                }
            }
        }
    }

    nonisolated private static func fetchUpcomingEvents(store: EKEventStore, chosenCalendarTitles: [String]) -> [AgendaEvent] {
        let calendar = ClockModel.calendar
        let now = Date()
        let startOfToday = calendar.startOfDay(for: now)
        guard let startOfTomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday),
              let endOfTomorrow = calendar.date(byAdding: .day, value: 2, to: startOfToday),
              let endOfWindow = calendar.date(byAdding: .day, value: upcomingWindowDays, to: startOfToday) else { return [] }
        let all = store.calendars(for: .event)
        let chosen = chosenCalendarTitles.isEmpty ? all : all.filter { chosenCalendarTitles.contains($0.title) }
        guard !chosen.isEmpty else { return [] }
        let predicate = store.predicateForEvents(withStart: startOfToday, end: endOfWindow, calendars: chosen)
        return store.events(matching: predicate)
            .filter { $0.endDate > now && $0.status != .canceled }
            .sorted { lhs, rhs in
                let dayA = calendar.startOfDay(for: lhs.startDate)
                let dayB = calendar.startOfDay(for: rhs.startDate)
                if dayA != dayB { return dayA < dayB }
                return (lhs.isAllDay ? 1 : 0, lhs.startDate) < (rhs.isAllDay ? 1 : 0, rhs.startDate)
            }
            .map { Self.agendaEvent(from: $0, startOfToday: startOfToday, startOfTomorrow: startOfTomorrow, endOfTomorrow: endOfTomorrow) }
    }

    /// Queries all matching events across any interval asynchronously on `ekQueue`.
    func fetchEvents(forInterval interval: DateInterval, completion: @escaping @MainActor @Sendable ([AgendaEvent]) -> Void) {
        guard eventAccess == .granted else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { completion([]) }
            }
            return
        }
        let chosenCalendars = AppState.shared.config.widgets.calendar.calendars
        let box = UncheckedBox(value: store)
        ekQueue.async {
            let result = Self.queryEvents(in: box.value, interval: interval, chosenCalendarTitles: chosenCalendars)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { completion(result) }
            }
        }
    }

    nonisolated private static func queryEvents(
        in store: EKEventStore,
        interval: DateInterval,
        chosenCalendarTitles: [String]
    ) -> [AgendaEvent] {
        let all = store.calendars(for: .event)
        let chosen = chosenCalendarTitles.isEmpty ? all : all.filter { chosenCalendarTitles.contains($0.title) }
        guard !chosen.isEmpty else { return [] }
        let cal = ClockModel.calendar
        let startOfToday = cal.startOfDay(for: Date())
        let startOfTomorrow = cal.date(byAdding: .day, value: 1, to: startOfToday) ?? .distantFuture
        let endOfTomorrow = cal.date(byAdding: .day, value: 2, to: startOfToday) ?? .distantFuture
        let predicate = store.predicateForEvents(withStart: interval.start, end: interval.end, calendars: chosen)
        return store.events(matching: predicate)
            .filter { $0.status != .canceled }
            .sorted { lhs, rhs in
                let dayA = cal.startOfDay(for: lhs.startDate)
                let dayB = cal.startOfDay(for: rhs.startDate)
                if dayA != dayB { return dayA < dayB }
                return (lhs.isAllDay ? 1 : 0, lhs.startDate) < (rhs.isAllDay ? 1 : 0, rhs.startDate)
            }
            .map { Self.agendaEvent(from: $0, startOfToday: startOfToday, startOfTomorrow: startOfTomorrow, endOfTomorrow: endOfTomorrow) }
    }

    nonisolated private static func agendaEvent(
        from event: EKEvent,
        startOfToday: Date,
        startOfTomorrow: Date,
        endOfTomorrow: Date
    ) -> AgendaEvent {
        let rawID = event.eventIdentifier ?? UUID().uuidString
        let rawTitle = event.title ?? locOffMain("Untitled", "Sin título")
        let meta = CalendarIntelligence.parseEventMetadata(title: rawTitle, notes: event.notes)
        let alarmMinutes: [Int] = (event.alarms ?? []).compactMap { alarm -> Int? in
            let mins: Int
            if let absDate = alarm.absoluteDate {
                mins = Int(round(event.startDate.timeIntervalSince(absDate) / 60.0))
            } else {
                mins = Int(round(-alarm.relativeOffset / 60.0))
            }
            return mins >= 0 ? mins : nil
        }
        let sortedAlarms = Array(Set(alarmMinutes)).sorted(by: >)
        return AgendaEvent(
            id: rawID + "|\(event.startDate.timeIntervalSince1970)",
            rawIdentifier: rawID,
            title: rawTitle,
            start: event.startDate,
            end: event.endDate,
            isAllDay: event.isAllDay,
            calendarColor: rgba(event.calendar.cgColor),
            isToday: event.endDate > startOfToday && event.startDate < startOfTomorrow,
            isTomorrow: event.startDate >= startOfTomorrow && event.startDate < endOfTomorrow,
            calendarTitle: event.calendar.title,
            notes: event.notes,
            isAISuggestion: meta.isAISuggestion,
            isAIAdded: meta.isAIAdded,
            isPriority: meta.isPriority,
            alarmMinutesBefore: sortedAlarms
        )
    }

    nonisolated private static func rgba(_ color: CGColor?) -> RGBA {
        guard let color, let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let converted = color.converted(to: srgb, intent: .defaultIntent, options: nil),
              let parts = converted.components, parts.count >= 3 else { return RGBA(hex: 0xA196F5) }
        return RGBA(r: Double(parts[0]), g: Double(parts[1]), b: Double(parts[2]))
    }

    // MARK: Reminders

    var reminderListNames: [String] {
        guard reminderAccess == .granted else { return [] }
        return store.calendars(for: .reminder).map(\.title).sorted()
    }

    var priorityTodos: [TodoItem] {
        todos.filter(\.isPriority)
    }

    var regularTodos: [TodoItem] {
        todos.filter { !$0.isPriority }
    }

    private func targetList() -> EKCalendar? {
        let wanted = AppState.shared.config.widgets.todos.list
        if !wanted.isEmpty, let match = store.calendars(for: .reminder).first(where: { $0.title == wanted }) { return match }
        return store.defaultCalendarForNewReminders()
    }

    private func notifyTodosChanged(userMutated: Bool) {
        NotificationCenter.default.post(
            name: Self.todosDidUpdateNotification,
            object: nil,
            userInfo: ["userMutated": userMutated]
        )
    }

    private func refreshTodos() {
        if Demo.isOn { return }
        guard reminderAccess == .granted, let list = targetList() else {
            if !todos.isEmpty { todos = [] }
            if !completedTodos.isEmpty { completedTodos = [] }
            return
        }
        if todoListName != list.title { todoListName = list.title }
        Self.fetchPendingTodos(storeBox: UncheckedBox(value: store), listIdentifier: list.calendarIdentifier) { pendingSorted, completedRecent in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let reviewedSet = Set(PlannerStore.shared.loadReviewedIDs())
                    let withReviewed = pendingSorted.map { item -> TodoItem in
                        var copy = item
                        copy.isReviewed = reviewedSet.contains(item.id)
                        return copy
                    }
                    let ordered = PlannerStore.shared.applyCustomOrder(withReviewed)
                    let activeChanged = PlannerStore.shared.todos != ordered
                    let completedChanged = PlannerStore.shared.completedTodos != completedRecent
                    if activeChanged {
                        PlannerStore.shared.todos = ordered
                    }
                    if completedChanged {
                        PlannerStore.shared.completedTodos = completedRecent
                    }
                    let firstLoad = !PlannerStore.shared.hasLoadedTodosOnce
                    PlannerStore.shared.hasLoadedTodosOnce = true
                    if activeChanged || completedChanged || firstLoad {
                        PlannerStore.shared.notifyTodosChanged(userMutated: false)
                    }
                }
            }
        }
    }

    private func loadCustomOrder() -> [String] {
        UserDefaults.standard.stringArray(forKey: Self.orderDefaultsKey) ?? []
    }

    private func saveCustomOrder(_ ids: [String]) {
        UserDefaults.standard.set(ids, forKey: Self.orderDefaultsKey)
    }

    private func loadReviewedIDs() -> [String] {
        UserDefaults.standard.stringArray(forKey: Self.reviewedDefaultsKey) ?? []
    }

    private func saveReviewedIDs(_ ids: [String]) {
        let capped = ids.count > 300 ? Array(ids.suffix(300)) : ids
        UserDefaults.standard.set(capped, forKey: Self.reviewedDefaultsKey)
    }

    private func applyCustomOrder(_ items: [TodoItem]) -> [TodoItem] {
        let order = loadCustomOrder()
        guard !order.isEmpty else {
            return items.filter(\.isPriority) + items.filter { !$0.isPriority }
        }
        var rank: [String: Int] = [:]
        for (idx, id) in order.enumerated() {
            rank[id] = idx
        }
        return items.sorted { lhs, rhs in
            if lhs.isPriority != rhs.isPriority {
                return lhs.isPriority && !rhs.isPriority
            }
            switch (rank[lhs.id], rank[rhs.id]) {
            case let (a?, b?): return a < b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return false
            }
        }
    }

    nonisolated private static func fetchPendingTodos(
        storeBox: UncheckedBox<EKEventStore>,
        listIdentifier: String,
        completion: @escaping @Sendable ([TodoItem], [TodoItem]) -> Void
    ) {
        let store = storeBox.value
        guard let list = store.calendar(withIdentifier: listIdentifier) else {
            completion([], [])
            return
        }
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: [list])
        store.fetchReminders(matching: predicate) { reminders in
            let calendar = ClockModel.calendar
            let items = (reminders ?? []).map { reminder -> (TodoItem, Int, Date) in
                let due = reminder.dueDateComponents.flatMap { calendar.date(from: $0) }
                let title = reminder.title ?? ""
                let isPriority = (1...4).contains(reminder.priority) || AIAgentStore.isPriorityTagged(title)
                let item = TodoItem(
                    id: reminder.calendarItemIdentifier,
                    title: title,
                    due: due,
                    notes: reminder.notes,
                    isCompleted: reminder.isCompleted,
                    completionDate: reminder.completionDate,
                    isPriority: isPriority,
                    createdAt: reminder.creationDate,
                    isReviewed: false
                )
                return (item, reminder.priority == 0 ? 10 : reminder.priority, reminder.creationDate ?? .distantPast)
            }
            // Priority first, then due (soonest), then EventKit priority, then oldest first.
            let sorted = items.sorted { lhs, rhs in
                if lhs.0.isPriority != rhs.0.isPriority {
                    return lhs.0.isPriority && !rhs.0.isPriority
                }
                switch (lhs.0.due, rhs.0.due) {
                case let (a?, b?) where a != b: return a < b
                case (_?, nil): return true
                case (nil, _?): return false
                default: return (lhs.1, lhs.2) < (rhs.1, rhs.2)
                }
            }.map(\.0)

            let recentStart = calendar.date(byAdding: .day, value: -2, to: Date())
            let completedPred = store.predicateForCompletedReminders(withCompletionDateStarting: recentStart, ending: Date(), calendars: [list])
            store.fetchReminders(matching: completedPred) { completed in
                let done = (completed ?? [])
                    .sorted { ($0.completionDate ?? .distantPast) > ($1.completionDate ?? .distantPast) }
                    .prefix(20)
                    .map { reminder in
                        let due = reminder.dueDateComponents.flatMap { calendar.date(from: $0) }
                        let title = reminder.title ?? ""
                        let isPriority = (1...4).contains(reminder.priority) || AIAgentStore.isPriorityTagged(title)
                        return TodoItem(
                            id: reminder.calendarItemIdentifier,
                            title: title,
                            due: due,
                            notes: reminder.notes,
                            isCompleted: true,
                            completionDate: reminder.completionDate,
                            isPriority: isPriority,
                            createdAt: reminder.creationDate,
                            isReviewed: true
                        )
                    }
                completion(sorted, done)
            }
        }
    }

    nonisolated private static func findEvent(in store: EKEventStore, id: String) -> EKEvent? {
        let raw = id.split(separator: "|", maxSplits: 1).first.map(String.init) ?? id
        return store.event(withIdentifier: raw) ?? store.calendarItem(withIdentifier: raw) as? EKEvent
    }

    @discardableResult
    func addTodo(_ title: String, notes: String? = nil, due: Date? = nil, isPriority: Bool = false) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, reminderAccess == .granted, let list = targetList() else { return false }
        let cleanNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalNotes = (cleanNotes?.isEmpty == false) ? cleanNotes : nil
        let effectivePriority = isPriority || AIAgentStore.isPriorityTagged(trimmed)
        let storedTitle = AIAgentStore.stripPriorityTag(trimmed)
        guard !storedTitle.isEmpty else { return false }
        let tempID = "pending|\(UUID().uuidString)"
        let now = Date()
        let optimistic = TodoItem(
            id: tempID,
            title: storedTitle,
            due: due,
            notes: finalNotes,
            isCompleted: false,
            completionDate: nil,
            isPriority: effectivePriority,
            createdAt: now,
            isReviewed: false
        )
        if effectivePriority {
            todos.insert(optimistic, at: 0)
        } else {
            let insertIndex = todos.firstIndex(where: { !$0.isPriority }) ?? todos.count
            todos.insert(optimistic, at: insertIndex)
        }
        lastLocalMutationAt = now
        notifyTodosChanged(userMutated: true)

        let listID = list.calendarIdentifier
        let box = UncheckedBox(value: store)
        ekQueue.async {
            guard let targetCal = box.value.calendar(withIdentifier: listID) else { return }
            let reminder = EKReminder(eventStore: box.value)
            reminder.title = storedTitle
            reminder.notes = finalNotes
            reminder.priority = effectivePriority ? 1 : 0
            if let due {
                reminder.dueDateComponents = ClockModel.calendar.dateComponents([.year, .month, .day, .hour, .minute], from: due)
            }
            reminder.calendar = targetCal
            do {
                try box.value.save(reminder, commit: true)
                let realID = reminder.calendarItemIdentifier
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        PlannerStore.shared.lastError = nil
                        if let idx = PlannerStore.shared.todos.firstIndex(where: { $0.id == tempID }) {
                            PlannerStore.shared.todos[idx].id = realID
                            if PlannerStore.shared.todos[idx].isReviewed {
                                PlannerStore.shared.markReviewed(realID)
                            }
                        } else {
                            PlannerStore.shared.refreshTodos()
                        }
                    }
                }
            } catch {
                Diagnostics.log("reminders add error \((error as NSError).domain) \((error as NSError).code)")
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        PlannerStore.shared.lastError = loc("Reminders rejected the change.", "Recordatorios no aceptó el cambio.")
                        PlannerStore.shared.todos.removeAll { $0.id == tempID }
                    }
                }
            }
        }
        return true
    }

    @discardableResult
    func updateTodo(
        id: String,
        title: String,
        notes: String?,
        due: Date?,
        isPriority: Bool? = nil,
        markAsReviewed: Bool = true
    ) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let cleanedTitle = AIAgentStore.stripPriorityTag(trimmed)
        let finalTitle = cleanedTitle.isEmpty ? trimmed : cleanedTitle
        let cleanNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalNotes = (cleanNotes?.isEmpty == false) ? cleanNotes : nil
        let tagPriority = AIAgentStore.isPriorityTagged(trimmed)
        var resolvedPriority: Bool? = isPriority ?? (tagPriority ? true : nil)

        if let idx = todos.firstIndex(where: { $0.id == id }) {
            todos[idx].title = finalTitle
            todos[idx].notes = finalNotes
            todos[idx].due = due
            if let p = resolvedPriority {
                todos[idx].isPriority = p
            } else {
                resolvedPriority = todos[idx].isPriority
            }
            if markAsReviewed {
                todos[idx].isReviewed = true
            }
            todos = todos.filter(\.isPriority) + todos.filter { !$0.isPriority }
        } else if let idx = completedTodos.firstIndex(where: { $0.id == id }) {
            completedTodos[idx].title = finalTitle
            completedTodos[idx].notes = finalNotes
            completedTodos[idx].due = due
            if let p = resolvedPriority {
                completedTodos[idx].isPriority = p
            } else {
                resolvedPriority = completedTodos[idx].isPriority
            }
        }
        if markAsReviewed {
            markReviewed(id)
        }
        saveCustomOrder(todos.map(\.id))
        lastLocalMutationAt = Date()
        notifyTodosChanged(userMutated: true)

        let box = UncheckedBox(value: store)
        let priorityToSave = resolvedPriority
        ekQueue.async {
            guard let reminder = box.value.calendarItem(withIdentifier: id) as? EKReminder else { return }
            reminder.title = finalTitle
            reminder.notes = finalNotes
            if let p = priorityToSave {
                reminder.priority = p ? 1 : 0
            }
            if let due {
                reminder.dueDateComponents = ClockModel.calendar.dateComponents([.year, .month, .day, .hour, .minute], from: due)
            } else {
                reminder.dueDateComponents = nil
            }
            do {
                try box.value.save(reminder, commit: true)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { PlannerStore.shared.lastError = nil }
                }
            } catch {
                Diagnostics.log("reminders update error \((error as NSError).domain) \((error as NSError).code)")
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        PlannerStore.shared.lastError = loc("Reminders rejected the change.", "Recordatorios no aceptó el cambio.")
                        PlannerStore.shared.refreshTodos()
                    }
                }
            }
        }
        return true
    }

    func markReviewed(_ id: String) {
        var ids = loadReviewedIDs()
        if !ids.contains(id) {
            ids.append(id)
            saveReviewedIDs(ids)
        }
        if let idx = todos.firstIndex(where: { $0.id == id }), !todos[idx].isReviewed {
            todos[idx].isReviewed = true
        }
    }

    func setPriority(_ id: String, isPriority: Bool) {
        var nextTitle: String?
        if let idx = todos.firstIndex(where: { $0.id == id }) {
            let cleaned = AIAgentStore.stripPriorityTag(todos[idx].title)
            if !cleaned.isEmpty {
                todos[idx].title = cleaned
                nextTitle = cleaned
            }
            todos[idx].isPriority = isPriority
            todos = todos.filter(\.isPriority) + todos.filter { !$0.isPriority }
        } else if let idx = completedTodos.firstIndex(where: { $0.id == id }) {
            let cleaned = AIAgentStore.stripPriorityTag(completedTodos[idx].title)
            if !cleaned.isEmpty {
                completedTodos[idx].title = cleaned
                nextTitle = cleaned
            }
            completedTodos[idx].isPriority = isPriority
        } else {
            return
        }
        saveCustomOrder(todos.map(\.id))
        lastLocalMutationAt = Date()
        notifyTodosChanged(userMutated: true)

        let box = UncheckedBox(value: store)
        let titleToSave = nextTitle
        ekQueue.async {
            guard let reminder = box.value.calendarItem(withIdentifier: id) as? EKReminder else { return }
            reminder.priority = isPriority ? 1 : 0
            if let titleToSave {
                reminder.title = titleToSave
            }
            do {
                try box.value.save(reminder, commit: true)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { PlannerStore.shared.lastError = nil }
                }
            } catch {
                Diagnostics.log("reminders priority error \((error as NSError).domain) \((error as NSError).code)")
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        PlannerStore.shared.lastError = loc("Reminders rejected the change.", "Recordatorios no aceptó el cambio.")
                        PlannerStore.shared.refreshTodos()
                    }
                }
            }
        }
    }

    func clearAllPriorities() {
        let targetIDs = todos.filter(\.isPriority).map(\.id)
        guard !targetIDs.isEmpty else { return }
        var reviewed = Set(loadReviewedIDs())
        var cleanedTitleByID: [String: String] = [:]
        for idx in todos.indices where todos[idx].isPriority {
            let id = todos[idx].id
            todos[idx].isPriority = false
            todos[idx].isReviewed = true
            reviewed.insert(id)
            let cleaned = AIAgentStore.stripPriorityTag(todos[idx].title)
            if !cleaned.isEmpty, cleaned != todos[idx].title {
                todos[idx].title = cleaned
                cleanedTitleByID[id] = cleaned
            }
        }
        saveReviewedIDs(Array(reviewed))
        saveCustomOrder(todos.map(\.id))
        lastLocalMutationAt = Date()
        notifyTodosChanged(userMutated: true)

        guard reminderAccess == .granted else { return }
        let box = UncheckedBox(value: store)
        let titlesSnapshot = cleanedTitleByID
        ekQueue.async {
            var anyChanged = false
            for id in targetIDs {
                guard let reminder = box.value.calendarItem(withIdentifier: id) as? EKReminder else { continue }
                var itemChanged = false
                if reminder.priority != 0 {
                    reminder.priority = 0
                    itemChanged = true
                }
                if let nextTitle = titlesSnapshot[id], reminder.title != nextTitle {
                    reminder.title = nextTitle
                    itemChanged = true
                }
                if itemChanged {
                    try? box.value.save(reminder, commit: false)
                    anyChanged = true
                }
            }
            if anyChanged {
                do {
                    try box.value.commit()
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { PlannerStore.shared.lastError = nil }
                    }
                } catch {
                    Diagnostics.log("reminders clearAllPriorities error \((error as NSError).domain) \((error as NSError).code)")
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            PlannerStore.shared.lastError = loc("Reminders rejected the change.", "Recordatorios no aceptó el cambio.")
                            PlannerStore.shared.refreshTodos()
                        }
                    }
                }
            }
        }
    }

    func updateTodoDue(id: String, due: Date?) {
        var matched = false
        if let idx = todos.firstIndex(where: { $0.id == id }) {
            todos[idx].due = due
            matched = true
        } else if let idx = completedTodos.firstIndex(where: { $0.id == id }) {
            completedTodos[idx].due = due
            matched = true
        }
        lastLocalMutationAt = Date()
        if matched {
            notifyTodosChanged(userMutated: true)
        }

        let box = UncheckedBox(value: store)
        ekQueue.async {
            guard let reminder = box.value.calendarItem(withIdentifier: id) as? EKReminder else { return }
            if let due {
                reminder.dueDateComponents = ClockModel.calendar.dateComponents([.year, .month, .day, .hour, .minute], from: due)
            } else {
                reminder.dueDateComponents = nil
            }
            do {
                try box.value.save(reminder, commit: true)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { PlannerStore.shared.lastError = nil }
                }
            } catch {
                Diagnostics.log("reminders due error \((error as NSError).domain) \((error as NSError).code)")
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        PlannerStore.shared.lastError = loc("Reminders rejected the change.", "Recordatorios no aceptó el cambio.")
                        PlannerStore.shared.refreshTodos()
                    }
                }
            }
        }
    }

    func toggleComplete(_ id: String) {
        let targetCompleted: Bool
        if let idx = todos.firstIndex(where: { $0.id == id }) {
            var done = todos.remove(at: idx)
            done.isCompleted = true
            done.completionDate = Date()
            completedTodos.insert(done, at: 0)
            targetCompleted = true
        } else if let idx = completedTodos.firstIndex(where: { $0.id == id }) {
            var pending = completedTodos.remove(at: idx)
            pending.isCompleted = false
            pending.completionDate = nil
            if pending.isPriority {
                todos.insert(pending, at: 0)
            } else {
                let insertIdx = todos.firstIndex(where: { !$0.isPriority }) ?? todos.count
                todos.insert(pending, at: insertIdx)
            }
            targetCompleted = false
        } else {
            return
        }
        lastLocalMutationAt = Date()
        notifyTodosChanged(userMutated: true)

        let box = UncheckedBox(value: store)
        ekQueue.async {
            guard let reminder = box.value.calendarItem(withIdentifier: id) as? EKReminder else { return }
            reminder.isCompleted = targetCompleted
            do {
                try box.value.save(reminder, commit: true)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { PlannerStore.shared.lastError = nil }
                }
            } catch {
                Diagnostics.log("reminders toggle error \((error as NSError).domain) \((error as NSError).code)")
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        PlannerStore.shared.lastError = loc("Reminders rejected the change.", "Recordatorios no aceptó el cambio.")
                        PlannerStore.shared.refreshTodos()
                    }
                }
            }
        }
    }

    func reorderTodo(draggingID: String, targetID: String) {
        guard draggingID != targetID,
              let fromIndex = todos.firstIndex(where: { $0.id == draggingID }),
              let toIndex = todos.firstIndex(where: { $0.id == targetID }) else { return }
        var copy = todos
        let moved = copy.remove(at: fromIndex)
        copy.insert(moved, at: toIndex)
        let ordered = copy.filter(\.isPriority) + copy.filter { !$0.isPriority }
        todos = ordered
        saveCustomOrder(ordered.map(\.id))
    }

    func moveTodoToTop(_ id: String) {
        guard let idx = todos.firstIndex(where: { $0.id == id }), idx > 0 else { return }
        var copy = todos
        let moved = copy.remove(at: idx)
        let target = moved.isPriority ? 0 : (copy.firstIndex(where: { !$0.isPriority }) ?? copy.count)
        copy.insert(moved, at: target)
        todos = copy
        saveCustomOrder(copy.map(\.id))
    }

    /// Moves a to-do one step up (`direction < 0`) or down (`direction > 0`).
    func moveTodo(id: String, direction: Int) {
        guard let idx = todos.firstIndex(where: { $0.id == id }) else { return }
        let target = idx + (direction < 0 ? -1 : 1)
        guard target >= 0, target < todos.count, todos[idx].isPriority == todos[target].isPriority else { return }
        var copy = todos
        let moved = copy.remove(at: idx)
        copy.insert(moved, at: target)
        todos = copy
        saveCustomOrder(copy.map(\.id))
    }

    @discardableResult
    func addEvent(
        title: String,
        start: Date,
        end: Date,
        notes: String? = nil,
        isAIAdded: Bool = false,
        isAISuggestion: Bool = false,
        isPriority: Bool = false,
        source: String? = nil,
        useSmartReminders: Bool = true,
        customAlarmMinutes: [Int]? = nil
    ) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, eventAccess == .granted else { return false }

        let parsedInput = CalendarIntelligence.parseEventMetadata(title: trimmed, notes: notes)
        let cleanTitle = parsedInput.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return false }
        let cleanNotes = parsedInput.displayNotes.trimmingCharacters(in: .whitespacesAndNewlines)

        let finalAISuggestion = isAISuggestion || parsedInput.isAISuggestion
        let finalAIAdded = isAIAdded || finalAISuggestion || parsedInput.isAIAdded
        let finalPriority = isPriority || parsedInput.isPriority
        let finalSource = source ?? parsedInput.source

        let storedTitle = CalendarIntelligence.encodeTitle(cleanTitle, isAISuggestion: finalAISuggestion)
        let storedNotes = CalendarIntelligence.encodeNotes(
            cleanNotes.isEmpty ? nil : cleanNotes,
            isAIAdded: finalAIAdded,
            isAISuggestion: finalAISuggestion,
            isPriority: finalPriority,
            source: finalSource
        )

        let now = Date()
        let actualEnd = end > start ? end : start.addingTimeInterval(3600)
        let alarmMinutes: [Int]
        if let customAlarmMinutes {
            alarmMinutes = Array(Set(customAlarmMinutes.filter { $0 >= 0 })).sorted(by: >)
        } else if useSmartReminders {
            alarmMinutes = CalendarIntelligence.smartAlarmMinutes(
                start: start,
                end: actualEnd,
                isAllDay: false,
                title: cleanTitle,
                notes: cleanNotes,
                isPriority: finalPriority,
                isAISuggestion: finalAISuggestion,
                now: now
            )
        } else {
            alarmMinutes = []
        }

        let chosenCalendars = AppState.shared.config.widgets.calendar.calendars
        let cal = ClockModel.calendar
        let startOfToday = cal.startOfDay(for: now)
        let startOfTomorrow = cal.date(byAdding: .day, value: 1, to: startOfToday) ?? .distantFuture
        let endOfTomorrow = cal.date(byAdding: .day, value: 2, to: startOfToday) ?? .distantFuture
        let endOfWindow = cal.date(byAdding: .day, value: Self.upcomingWindowDays, to: startOfToday) ?? .distantFuture
        let tempID = "pending|\(UUID().uuidString)"
        if actualEnd > now && start < endOfWindow {
            let optimistic = AgendaEvent(
                id: tempID,
                rawIdentifier: tempID,
                title: storedTitle,
                start: start,
                end: actualEnd,
                isAllDay: false,
                calendarColor: AppState.shared.palette.accent,
                isToday: actualEnd > startOfToday && start < startOfTomorrow,
                isTomorrow: start >= startOfTomorrow && start < endOfTomorrow,
                calendarTitle: chosenCalendars.first ?? "",
                notes: storedNotes,
                isAISuggestion: finalAISuggestion,
                isAIAdded: finalAIAdded,
                isPriority: finalPriority,
                alarmMinutesBefore: alarmMinutes
            )
            events.append(optimistic)
            Self.sortEventsChronologically(&events)
        }
        lastLocalMutationAt = now
        notifyTodosChanged(userMutated: true)
        calendarRevision &+= 1

        let box = UncheckedBox(value: store)
        ekQueue.async {
            let writable = box.value.calendars(for: .event).filter { $0.allowsContentModifications }
            let defaultCal = box.value.defaultCalendarForNewEvents
            let targetCal: EKCalendar?
            if !chosenCalendars.isEmpty {
                targetCal = writable.first(where: { chosenCalendars.contains($0.title) })
                    ?? (defaultCal?.allowsContentModifications == true ? defaultCal : writable.first)
            } else {
                targetCal = (defaultCal?.allowsContentModifications == true ? defaultCal : nil)
                    ?? writable.first
            }
            guard let targetCal else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        PlannerStore.shared.events.removeAll { $0.id == tempID }
                        PlannerStore.shared.lastError = loc("No writable calendar available.", "No hay calendario escribible disponible.")
                        PlannerStore.shared.calendarRevision &+= 1
                    }
                }
                return
            }

            let event = EKEvent(eventStore: box.value)
            event.title = storedTitle
            event.startDate = start
            event.endDate = actualEnd
            event.notes = storedNotes
            event.calendar = targetCal
            Self.applyAlarms(alarmMinutes, to: event)
            if finalAISuggestion && targetCal.supportedEventAvailabilities.contains(.free) {
                event.availability = .free
            }
            do {
                try box.value.save(event, span: .thisEvent, commit: true)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        PlannerStore.shared.lastError = nil
                        PlannerStore.shared.refreshEvents()
                    }
                }
            } catch {
                Diagnostics.log("calendar save error \((error as NSError).domain) \((error as NSError).code)")
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        PlannerStore.shared.events.removeAll { $0.id == tempID }
                        PlannerStore.shared.lastError = loc("Calendar rejected the event.", "Calendario no aceptó el evento.")
                        PlannerStore.shared.calendarRevision &+= 1
                    }
                }
            }
        }
        return true
    }

    @discardableResult
    func updateEvent(
        id: String,
        title: String,
        start: Date,
        end: Date,
        notes: String?,
        isPriority: Bool? = nil,
        isAISuggestion: Bool? = nil,
        isAIAdded: Bool? = nil,
        useSmartReminders: Bool = true
    ) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, eventAccess == .granted else { return false }
        let actualEnd = end > start ? end : start.addingTimeInterval(1800)
        let rawTarget = id.split(separator: "|", maxSplits: 1).first.map(String.init) ?? id
        let existing = events.first(where: { $0.id == id || $0.rawIdentifier == rawTarget })

        let parsedInput = CalendarIntelligence.parseEventMetadata(title: trimmed, notes: notes)
        let cleanTitle = parsedInput.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return false }
        let cleanNotes = parsedInput.displayNotes.trimmingCharacters(in: .whitespacesAndNewlines)

        let existingMeta = existing.map { CalendarIntelligence.parseEventMetadata(title: $0.title, notes: $0.notes) }
        let resolvedSuggestion = isAISuggestion ?? existing?.isAISuggestion ?? parsedInput.isAISuggestion
        let resolvedAIAdded = isAIAdded ?? existing?.isAIAdded ?? (resolvedSuggestion || parsedInput.isAIAdded)
        let resolvedPriority = isPriority ?? existing?.isPriority ?? parsedInput.isPriority
        let resolvedSource = parsedInput.source ?? existingMeta?.source

        let storedTitle = CalendarIntelligence.encodeTitle(cleanTitle, isAISuggestion: resolvedSuggestion)
        let storedNotes = CalendarIntelligence.encodeNotes(
            cleanNotes.isEmpty ? nil : cleanNotes,
            isAIAdded: resolvedAIAdded,
            isAISuggestion: resolvedSuggestion,
            isPriority: resolvedPriority,
            source: resolvedSource
        )
        let alarms = useSmartReminders
            ? CalendarIntelligence.smartAlarmMinutes(
                start: start,
                end: actualEnd,
                isAllDay: existing?.isAllDay ?? false,
                title: cleanTitle,
                notes: cleanNotes,
                isPriority: resolvedPriority,
                isAISuggestion: resolvedSuggestion
            )
            : []

        if let idx = events.firstIndex(where: { $0.id == id || $0.rawIdentifier == rawTarget }) {
            events[idx].title = storedTitle
            events[idx].start = start
            events[idx].end = actualEnd
            events[idx].notes = storedNotes
            events[idx].isAISuggestion = resolvedSuggestion
            events[idx].isAIAdded = resolvedAIAdded
            events[idx].isPriority = resolvedPriority
            events[idx].alarmMinutesBefore = alarms
            updateOptimisticDayFlags(at: idx)
            Self.sortEventsChronologically(&events)
        }
        lastLocalMutationAt = Date()
        calendarRevision &+= 1

        mutateEvent(id: id, failureMessage: loc("Calendar rejected the change.", "Calendario no aceptó el cambio.")) { event in
            let currentMeta = CalendarIntelligence.parseEventMetadata(title: event.title ?? "", notes: event.notes)
            let finalSuggestion = isAISuggestion ?? (currentMeta.isAISuggestion || parsedInput.isAISuggestion)
            let finalAIAdded = isAIAdded ?? (finalSuggestion || currentMeta.isAIAdded || parsedInput.isAIAdded)
            let finalPriority = isPriority ?? (parsedInput.isPriority || currentMeta.isPriority)
            let finalSource = parsedInput.source ?? currentMeta.source

            let finalTitle = CalendarIntelligence.encodeTitle(cleanTitle, isAISuggestion: finalSuggestion)
            let finalNotes = CalendarIntelligence.encodeNotes(
                cleanNotes.isEmpty ? nil : cleanNotes,
                isAIAdded: finalAIAdded,
                isAISuggestion: finalSuggestion,
                isPriority: finalPriority,
                source: finalSource
            )
            let computedAlarms = useSmartReminders
                ? CalendarIntelligence.smartAlarmMinutes(
                    start: start,
                    end: actualEnd,
                    isAllDay: event.isAllDay,
                    title: cleanTitle,
                    notes: cleanNotes,
                    isPriority: finalPriority,
                    isAISuggestion: finalSuggestion
                )
                : []

            event.title = finalTitle
            event.startDate = start
            event.endDate = actualEnd
            event.notes = finalNotes
            Self.applyAlarms(computedAlarms, to: event)
            if finalSuggestion && event.calendar.supportedEventAvailabilities.contains(.free) {
                event.availability = .free
            } else if !finalSuggestion && finalAIAdded && event.calendar.supportedEventAvailabilities.contains(.busy) {
                event.availability = .busy
            }
            return true
        }
        return true
    }

    @discardableResult
    func approveSuggestionEvent(id: String) -> Bool {
        guard eventAccess == .granted else { return false }
        let rawTarget = id.split(separator: "|", maxSplits: 1).first.map(String.init) ?? id
        if let idx = events.firstIndex(where: { $0.id == id || $0.rawIdentifier == rawTarget }) {
            let ev = events[idx]
            let meta = CalendarIntelligence.parseEventMetadata(title: ev.title, notes: ev.notes)
            let cleanTitle = meta.displayTitle
            let cleanNotes = meta.displayNotes
            let alarms = CalendarIntelligence.smartAlarmMinutes(
                start: ev.start,
                end: ev.end,
                isAllDay: ev.isAllDay,
                title: cleanTitle,
                notes: cleanNotes,
                isPriority: ev.isPriority,
                isAISuggestion: false
            )
            events[idx].title = CalendarIntelligence.encodeTitle(cleanTitle, isAISuggestion: false)
            events[idx].notes = CalendarIntelligence.encodeNotes(
                cleanNotes.isEmpty ? nil : cleanNotes,
                isAIAdded: true,
                isAISuggestion: false,
                isPriority: ev.isPriority,
                source: meta.source
            )
            events[idx].isAISuggestion = false
            events[idx].isAIAdded = true
            events[idx].alarmMinutesBefore = alarms
        }
        lastLocalMutationAt = Date()
        calendarRevision &+= 1

        mutateEvent(id: id, failureMessage: loc("Couldn't approve the suggestion.", "No se pudo aprobar la sugerencia.")) { event in
            let meta = CalendarIntelligence.parseEventMetadata(title: event.title ?? "", notes: event.notes)
            let alarms = CalendarIntelligence.smartAlarmMinutes(
                start: event.startDate,
                end: event.endDate,
                isAllDay: event.isAllDay,
                title: meta.displayTitle,
                notes: meta.displayNotes,
                isPriority: meta.isPriority,
                isAISuggestion: false
            )
            event.title = CalendarIntelligence.encodeTitle(meta.displayTitle, isAISuggestion: false)
            event.notes = CalendarIntelligence.encodeNotes(
                meta.displayNotes.isEmpty ? nil : meta.displayNotes,
                isAIAdded: true,
                isAISuggestion: false,
                isPriority: meta.isPriority,
                source: meta.source
            )
            Self.applyAlarms(alarms, to: event)
            if event.calendar.supportedEventAvailabilities.contains(.busy) {
                event.availability = .busy
            }
            return true
        }
        return true
    }

    @discardableResult
    func setEventPriority(id: String, isPriority: Bool) -> Bool {
        guard eventAccess == .granted else { return false }
        let rawTarget = id.split(separator: "|", maxSplits: 1).first.map(String.init) ?? id
        if let idx = events.firstIndex(where: { $0.id == id || $0.rawIdentifier == rawTarget }) {
            let ev = events[idx]
            let meta = CalendarIntelligence.parseEventMetadata(title: ev.title, notes: ev.notes)
            let alarms = CalendarIntelligence.smartAlarmMinutes(
                start: ev.start,
                end: ev.end,
                isAllDay: ev.isAllDay,
                title: meta.displayTitle,
                notes: meta.displayNotes,
                isPriority: isPriority,
                isAISuggestion: ev.isAISuggestion
            )
            events[idx].notes = CalendarIntelligence.encodeNotes(
                meta.displayNotes.isEmpty ? nil : meta.displayNotes,
                isAIAdded: ev.isAIAdded,
                isAISuggestion: ev.isAISuggestion,
                isPriority: isPriority,
                source: meta.source
            )
            events[idx].isPriority = isPriority
            events[idx].alarmMinutesBefore = alarms
        }
        lastLocalMutationAt = Date()
        calendarRevision &+= 1

        mutateEvent(id: id, failureMessage: loc("Calendar couldn't update priority.", "Calendario no pudo actualizar la prioridad.")) { event in
            let meta = CalendarIntelligence.parseEventMetadata(title: event.title ?? "", notes: event.notes)
            let alarms = CalendarIntelligence.smartAlarmMinutes(
                start: event.startDate,
                end: event.endDate,
                isAllDay: event.isAllDay,
                title: meta.displayTitle,
                notes: meta.displayNotes,
                isPriority: isPriority,
                isAISuggestion: meta.isAISuggestion
            )
            event.title = CalendarIntelligence.encodeTitle(meta.displayTitle, isAISuggestion: meta.isAISuggestion)
            event.notes = CalendarIntelligence.encodeNotes(
                meta.displayNotes.isEmpty ? nil : meta.displayNotes,
                isAIAdded: meta.isAIAdded,
                isAISuggestion: meta.isAISuggestion,
                isPriority: isPriority,
                source: meta.source
            )
            Self.applyAlarms(alarms, to: event)
            return true
        }
        return true
    }

    @discardableResult
    func applySmartAlarms(id: String) -> Bool {
        guard eventAccess == .granted else { return false }
        let rawTarget = id.split(separator: "|", maxSplits: 1).first.map(String.init) ?? id
        if let idx = events.firstIndex(where: { $0.id == id || $0.rawIdentifier == rawTarget }) {
            let ev = events[idx]
            let alarms = CalendarIntelligence.smartAlarmMinutes(
                start: ev.start,
                end: ev.end,
                isAllDay: ev.isAllDay,
                title: ev.displayTitle,
                notes: ev.displayNotes,
                isPriority: ev.isPriority,
                isAISuggestion: ev.isAISuggestion
            )
            guard !alarms.isEmpty else { return false }
            events[idx].alarmMinutesBefore = alarms
        }
        lastLocalMutationAt = Date()
        calendarRevision &+= 1

        mutateEvent(id: id, failureMessage: loc("Calendar couldn't set reminders.", "Calendario no pudo ajustar recordatorios.")) { event in
            let meta = CalendarIntelligence.parseEventMetadata(title: event.title ?? "", notes: event.notes)
            let alarms = CalendarIntelligence.smartAlarmMinutes(
                start: event.startDate,
                end: event.endDate,
                isAllDay: event.isAllDay,
                title: meta.displayTitle,
                notes: meta.displayNotes,
                isPriority: meta.isPriority,
                isAISuggestion: meta.isAISuggestion
            )
            guard !alarms.isEmpty else { return false }
            Self.applyAlarms(alarms, to: event)
            return true
        }
        return true
    }

    @discardableResult
    func shiftEvent(id: String, byMinutes minutes: Int) -> Bool {
        guard eventAccess == .granted else { return false }
        let delta = TimeInterval(minutes * 60)
        let rawTarget = id.split(separator: "|", maxSplits: 1).first.map(String.init) ?? id
        if let idx = events.firstIndex(where: { $0.id == id || $0.rawIdentifier == rawTarget }) {
            let nextStart = events[idx].start.addingTimeInterval(delta)
            let nextEnd = events[idx].end.addingTimeInterval(delta)
            events[idx].start = nextStart
            events[idx].end = nextEnd
            if events[idx].isAIAdded || !events[idx].alarmMinutesBefore.isEmpty {
                events[idx].alarmMinutesBefore = CalendarIntelligence.smartAlarmMinutes(
                    start: nextStart,
                    end: nextEnd,
                    isAllDay: events[idx].isAllDay,
                    title: events[idx].displayTitle,
                    notes: events[idx].displayNotes,
                    isPriority: events[idx].isPriority,
                    isAISuggestion: events[idx].isAISuggestion
                )
            }
            updateOptimisticDayFlags(at: idx)
            Self.sortEventsChronologically(&events)
        }
        lastLocalMutationAt = Date()
        calendarRevision &+= 1

        mutateEvent(id: id, failureMessage: loc("Calendar couldn't move the event.", "Calendario no pudo mover el evento.")) { event in
            let nextStart = event.startDate.addingTimeInterval(delta)
            let nextEnd = event.endDate.addingTimeInterval(delta)
            event.startDate = nextStart
            event.endDate = nextEnd
            let meta = CalendarIntelligence.parseEventMetadata(title: event.title ?? "", notes: event.notes)
            if meta.isAIAdded || !(event.alarms?.isEmpty ?? true) {
                let adapted = CalendarIntelligence.smartAlarmMinutes(
                    start: nextStart,
                    end: nextEnd,
                    isAllDay: event.isAllDay,
                    title: meta.displayTitle,
                    notes: meta.displayNotes,
                    isPriority: meta.isPriority,
                    isAISuggestion: meta.isAISuggestion
                )
                Self.applyAlarms(adapted, to: event)
            }
            return true
        }
        return true
    }

    @discardableResult
    func moveEventToDay(id: String, day: Date) -> Bool {
        guard eventAccess == .granted else { return false }
        let rawTarget = id.split(separator: "|", maxSplits: 1).first.map(String.init) ?? id
        let cal = ClockModel.calendar
        let targetDayStart = cal.startOfDay(for: day)
        if let idx = events.firstIndex(where: { $0.id == id || $0.rawIdentifier == rawTarget }) {
            let origStart = events[idx].start
            let origDayStart = cal.startOfDay(for: origStart)
            let offset = targetDayStart.timeIntervalSince(origDayStart)
            let dur = max(900, events[idx].end.timeIntervalSince(origStart))
            let nextStart = origStart.addingTimeInterval(offset)
            let nextEnd = nextStart.addingTimeInterval(dur)
            events[idx].start = nextStart
            events[idx].end = nextEnd
            if events[idx].isAIAdded || !events[idx].alarmMinutesBefore.isEmpty {
                events[idx].alarmMinutesBefore = CalendarIntelligence.smartAlarmMinutes(
                    start: nextStart,
                    end: nextEnd,
                    isAllDay: events[idx].isAllDay,
                    title: events[idx].displayTitle,
                    notes: events[idx].displayNotes,
                    isPriority: events[idx].isPriority,
                    isAISuggestion: events[idx].isAISuggestion
                )
            }
            updateOptimisticDayFlags(at: idx)
            Self.sortEventsChronologically(&events)
        }
        lastLocalMutationAt = Date()
        calendarRevision &+= 1

        mutateEvent(id: id, failureMessage: loc("Calendar couldn't move the event.", "Calendario no pudo mover el evento.")) { event in
            let originalDayStart = cal.startOfDay(for: event.startDate)
            let offset = targetDayStart.timeIntervalSince(originalDayStart)
            let duration = max(900, event.endDate.timeIntervalSince(event.startDate))
            let nextStart = event.startDate.addingTimeInterval(offset)
            let nextEnd = nextStart.addingTimeInterval(duration)
            event.startDate = nextStart
            event.endDate = nextEnd
            let meta = CalendarIntelligence.parseEventMetadata(title: event.title ?? "", notes: event.notes)
            if meta.isAIAdded || !(event.alarms?.isEmpty ?? true) {
                let adapted = CalendarIntelligence.smartAlarmMinutes(
                    start: nextStart,
                    end: nextEnd,
                    isAllDay: event.isAllDay,
                    title: meta.displayTitle,
                    notes: meta.displayNotes,
                    isPriority: meta.isPriority,
                    isAISuggestion: meta.isAISuggestion
                )
                Self.applyAlarms(adapted, to: event)
            }
            return true
        }
        return true
    }

    @discardableResult
    func deleteEvent(id: String) -> Bool {
        guard eventAccess == .granted else { return false }
        let rawTarget = id.split(separator: "|", maxSplits: 1).first.map(String.init) ?? id
        events.removeAll { $0.id == id || $0.rawIdentifier == rawTarget }
        lastLocalMutationAt = Date()
        calendarRevision &+= 1

        let box = UncheckedBox(value: store)
        ekQueue.async {
            guard let event = Self.findEvent(in: box.value, id: id) else { return }
            do {
                try box.value.remove(event, span: .thisEvent, commit: true)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        PlannerStore.shared.lastError = nil
                        PlannerStore.shared.refreshEvents()
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        PlannerStore.shared.lastError = loc("Couldn't delete the event.", "No se pudo eliminar el evento.")
                        PlannerStore.shared.refreshEvents()
                    }
                }
            }
        }
        return true
    }

    private func updateOptimisticDayFlags(at idx: Int) {
        let cal = ClockModel.calendar
        let startOfToday = cal.startOfDay(for: Date())
        let startOfTomorrow = cal.date(byAdding: .day, value: 1, to: startOfToday) ?? .distantFuture
        let endOfTomorrow = cal.date(byAdding: .day, value: 2, to: startOfToday) ?? .distantFuture
        events[idx].isToday = events[idx].end > startOfToday && events[idx].start < startOfTomorrow
        events[idx].isTomorrow = events[idx].start >= startOfTomorrow && events[idx].start < endOfTomorrow
    }

    nonisolated private static func sortEventsChronologically(_ items: inout [AgendaEvent]) {
        let cal = ClockModel.calendar
        items.sort { lhs, rhs in
            let dayA = cal.startOfDay(for: lhs.start)
            let dayB = cal.startOfDay(for: rhs.start)
            if dayA != dayB { return dayA < dayB }
            return (lhs.isAllDay ? 1 : 0, lhs.start) < (rhs.isAllDay ? 1 : 0, rhs.start)
        }
    }

    nonisolated private static func applyAlarms(_ minutes: [Int], to event: EKEvent) {
        event.alarms = minutes.isEmpty ? nil : minutes.map { EKAlarm(relativeOffset: TimeInterval(-$0 * 60)) }
    }

    private func mutateEvent(id: String, failureMessage: String, mutate: @escaping @Sendable (EKEvent) -> Bool) {
        let box = UncheckedBox(value: store)
        ekQueue.async {
            guard let event = Self.findEvent(in: box.value, id: id) else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { PlannerStore.shared.refreshEvents() }
                }
                return
            }
            guard mutate(event) else { return }
            do {
                try box.value.save(event, span: .thisEvent, commit: true)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        PlannerStore.shared.lastError = nil
                        PlannerStore.shared.refreshEvents()
                    }
                }
            } catch {
                Diagnostics.log("calendar mutate error \((error as NSError).domain) \((error as NSError).code)")
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        PlannerStore.shared.lastError = failureMessage
                        PlannerStore.shared.refreshEvents()
                    }
                }
            }
        }
    }

    func complete(_ id: String) {
        var matched = false
        if let idx = todos.firstIndex(where: { $0.id == id }) {
            var done = todos.remove(at: idx)
            done.isCompleted = true
            done.completionDate = Date()
            completedTodos.insert(done, at: 0)
            matched = true
        }
        lastLocalMutationAt = Date()
        if matched {
            notifyTodosChanged(userMutated: true)
        }

        let box = UncheckedBox(value: store)
        ekQueue.async {
            guard let reminder = box.value.calendarItem(withIdentifier: id) as? EKReminder else { return }
            reminder.isCompleted = true
            do {
                try box.value.save(reminder, commit: true)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { PlannerStore.shared.lastError = nil }
                }
            } catch {
                Diagnostics.log("reminders complete error \((error as NSError).domain) \((error as NSError).code)")
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        PlannerStore.shared.lastError = loc("Reminders rejected the change.", "Recordatorios no aceptó el cambio.")
                        PlannerStore.shared.refreshTodos()
                    }
                }
            }
        }
    }

    func delete(_ id: String) {
        let hadMatch = todos.contains(where: { $0.id == id }) || completedTodos.contains(where: { $0.id == id })
        todos.removeAll { $0.id == id }
        completedTodos.removeAll { $0.id == id }
        lastLocalMutationAt = Date()
        if hadMatch {
            notifyTodosChanged(userMutated: true)
        }

        let box = UncheckedBox(value: store)
        ekQueue.async {
            guard let reminder = box.value.calendarItem(withIdentifier: id) as? EKReminder else { return }
            do {
                try box.value.remove(reminder, commit: true)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { PlannerStore.shared.lastError = nil }
                }
            } catch {
                Diagnostics.log("reminders delete error \((error as NSError).domain) \((error as NSError).code)")
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        PlannerStore.shared.lastError = loc("Reminders rejected the change.", "Recordatorios no aceptó el cambio.")
                        PlannerStore.shared.refreshTodos()
                    }
                }
            }
        }
    }
}
