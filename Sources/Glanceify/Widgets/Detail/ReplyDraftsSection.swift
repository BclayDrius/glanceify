import AppKit
import SwiftUI

/// Replies the AI drafted for unread messages or mails. They are only ever copied to the
/// clipboard: the app never sends anything.
struct ReplyDraftsSection: View {
    /// `true` shows the mail drafts, `false` the message drafts.
    let mail: Bool
    private var ai: AIAgentStore { AIAgentStore.shared }
    private var state: AppState { AppState.shared }

    @State private var copiedID: String?

    private var drafts: [AIReplyDraft] { ai.replyDrafts.filter { $0.isMail == mail } }

    var body: some View {
        if !drafts.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                    Text(loc("Reply drafts", "Borradores de respuesta"))
                        .font(Fonts.text(12.5, weight: 650))
                    Text(loc("copy and paste, nothing is sent", "copia y pega, no se envía nada"))
                        .font(Fonts.text(11, weight: 450))
                        .foregroundStyle(state.palette.muted.color)
                }
                .foregroundStyle(state.palette.accent.color)

                ForEach(drafts) { draft in
                    let copied = copiedID == draft.id
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text(draft.to)
                                .font(Fonts.text(13, weight: 650))
                                .foregroundStyle(state.palette.foreground.color)
                            if !draft.about.isEmpty {
                                Text(draft.about)
                                    .font(Fonts.text(11.5, weight: 450))
                                    .foregroundStyle(state.palette.muted.color)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button {
                                ai.dismissReplyDraft(draft.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(state.palette.muted.color)
                                    .frame(width: 22, height: 22)
                            }
                            .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                            .help(loc("Discard draft", "Descartar borrador"))
                        }
                        Text(draft.draft)
                            .font(Fonts.text(13.5, weight: 450))
                            .foregroundStyle(state.palette.foreground.color.opacity(0.94))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Spacer()
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(draft.draft, forType: .string)
                                copiedID = draft.id
                            } label: {
                                Label(copied ? loc("Copied", "Copiado") : loc("Copy", "Copiar"), systemImage: copied ? "checkmark" : "doc.on.doc")
                                    .font(Fonts.text(12, weight: 600))
                                    .foregroundStyle(state.palette.background.color)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(Capsule().fill((copied ? state.palette.success : state.palette.accent).color))
                            }
                            .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                        }
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(state.palette.accent.color.opacity(0.09)))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(state.palette.accent.color.opacity(0.35), lineWidth: 1))
                }
            }
            .padding(.bottom, 6)
        }
    }
}
