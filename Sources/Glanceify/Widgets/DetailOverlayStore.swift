import Foundation
import Observation
import CoreGraphics
import SwiftUI

enum CalendarViewMode: String, CaseIterable, Equatable, Sendable {
    case agenda = "Próximos"
    case day = "Día"
    case week = "Semana"

    /// Shown in the UI; `rawValue` stays the Spanish label.
    var title: String {
        switch self {
        case .agenda: return loc("Upcoming", "Próximos")
        case .day: return loc("Day", "Día")
        case .week: return loc("Week", "Semana")
        }
    }
}

enum ActivityTab: String, CaseIterable, Equatable, Sendable {
    case cpu = "CPU"
    case gpu = "GPU"
    case memory = "RAM"
    case disk = "Disco"
    case network = "Red"
    case thermal = "Térmico"

    /// Shown in the UI; `rawValue` stays the Spanish label.
    var title: String {
        switch self {
        case .cpu, .gpu, .memory: return rawValue
        case .disk: return loc("Disk", "Disco")
        case .network: return loc("Network", "Red")
        case .thermal: return loc("Thermal", "Térmico")
        }
    }
}

enum DetailRoute: Equatable, Sendable {
    case clock
    case todos(selectedID: String? = nil)
    case calendar(selectedEventID: String? = nil, mode: CalendarViewMode = .agenda)
    case mail(selectedID: String? = nil)
    case messages(selectedID: String? = nil)
    case activityMonitor(tab: ActivityTab = .cpu)
    case fanControl
    case peripherals
    case agents(selectedID: String? = nil)
    case media(selectedID: String? = nil)

    var widgetKind: WidgetKind {
        switch self {
        case .clock: return .clock
        case .todos: return .todos
        case .calendar: return .calendar
        case .mail: return .mail
        case .messages: return .messages
        case .activityMonitor(let tab): return tab == .thermal ? .temps : .resources
        case .fanControl: return .temps
        case .peripherals: return .temps
        case .agents: return .agents
        case .media: return .media
        }
    }
}

@Observable
final class DetailOverlayStore {
    static let shared = DetailOverlayStore()
    static let didChangeNotification = Notification.Name("gfy.detailOverlayDidChange")
    static var resolveWidgetOffset: ((WidgetKind) -> CGSize)?

    private(set) var activeRoute: DetailRoute?
    private(set) var sourceOffset: CGSize = .zero
    var isOpen: Bool { activeRoute != nil }

    private init() {}

    func open(_ route: DetailRoute) {
        sourceOffset = Self.resolveWidgetOffset?(route.widgetKind) ?? .zero
        NotificationCenter.default.post(name: Self.didChangeNotification, object: true)
        withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
            activeRoute = route
        }
    }

    func close() {
        withAnimation(.easeOut(duration: 0.15)) {
            activeRoute = nil
        }
        NotificationCenter.default.post(name: Self.didChangeNotification, object: false)
    }

    func defaultRoute(for kind: WidgetKind) -> DetailRoute {
        switch kind {
        case .clock: return .clock
        case .todos: return .todos(selectedID: nil)
        case .calendar: return .calendar(selectedEventID: nil, mode: .agenda)
        case .mail: return .mail(selectedID: nil)
        case .messages: return .messages(selectedID: nil)
        case .resources: return .activityMonitor(tab: .cpu)
        case .temps: return .activityMonitor(tab: .thermal)
        case .agents: return .agents(selectedID: nil)
        case .media: return .media(selectedID: nil)
        }
    }
}
