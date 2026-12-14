import Foundation

/// The English or Spanish text, following Settings › Language (English by default).
func loc(_ english: String, _ spanish: String) -> String {
    AppState.shared.config.general.language == "es" ? spanish : english
}

/// `loc` for code off the main actor (formatters, background work). Reads the language the clock
/// keeps in sync with Settings, so it needs no main-actor hop.
nonisolated func locOffMain(_ english: String, _ spanish: String) -> String {
    ClockModel.isSpanish ? spanish : english
}
