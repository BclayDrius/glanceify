import Foundation

/// The dashboard's widgets, in order of importance (used for stagger order).
nonisolated enum WidgetKind: String, CaseIterable, Codable, Sendable {
    case clock
    case agents
    case messages
    case mail
    case calendar
    case todos
    case resources
    case temps
    case media

    /// Section title shown in the UI, in the language set in Settings.
    var title: String {
        switch self {
        case .clock: return locOffMain("Clock", "Reloj")
        case .agents: return locOffMain("AI Agents", "Agentes de IA")
        case .messages: return locOffMain("Messages", "Mensajes")
        case .mail: return locOffMain("Mail", "Correos")
        case .calendar: return locOffMain("Calendar", "Calendario")
        case .todos: return locOffMain("To-dos", "Pendientes")
        case .resources: return locOffMain("Resources", "Uso de recursos")
        case .temps: return locOffMain("Temperatures", "Temperaturas")
        case .media: return locOffMain("Media", "Multimedia")
        }
    }
}
