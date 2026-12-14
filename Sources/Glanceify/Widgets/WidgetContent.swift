import SwiftUI

/// SwiftUI content for a widget slot. Card chrome and backdrop live cleanly in `WidgetHostView`
/// so SwiftUI renders only the lightweight widget foreground without duplicate backdrop passes.
struct WidgetContent: View {
    let kind: WidgetKind
    let slot: SlotContext

    var body: some View {
        ZStack(alignment: .topLeading) {
            if kind != .clock {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        DetailOverlayStore.shared.open(DetailOverlayStore.shared.defaultRoute(for: kind))
                    }
            }

            Group {
                switch kind {
                case .clock:
                    ClockWidget(slot: slot)
                case .resources:
                    ResourcesWidget(slot: slot)
                case .temps:
                    TempsWidget(slot: slot)
                case .agents:
                    AgentsWidget(slot: slot)
                case .messages:
                    MessagesWidget(slot: slot)
                case .mail:
                    MailWidget(slot: slot)
                case .calendar:
                    CalendarWidget(slot: slot)
                case .todos:
                    TodosWidget(slot: slot)
                case .media:
                    MediaWidget(slot: slot)
                }
            }
            .padding(.top, slot.insetTop * 0.65)
            .padding(.leading, slot.insetLeft)
            .padding(.trailing, slot.insetRight)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
