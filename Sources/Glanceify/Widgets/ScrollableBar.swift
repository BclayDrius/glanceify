import SwiftUI
import AppKit

/// Captures mouse-wheel / trackpad scroll (and optional click-drag) inside its frame.
/// When `onSet` is nil, mouse clicks pass straight through to underlying SwiftUI buttons while
/// scroll wheel events anywhere over the region still trigger `onDelta`.
struct ScrollWheelArea: NSViewRepresentable {
    var onDelta: ((Double) -> Void)?
    var onSet: ((Double) -> Void)? = nil

    func makeNSView(context: Context) -> ScrollWheelCaptureView {
        let view = ScrollWheelCaptureView()
        view.onDelta = onDelta
        view.onSet = onSet
        return view
    }

    func updateNSView(_ view: ScrollWheelCaptureView, context: Context) {
        view.onDelta = onDelta
        view.onSet = onSet
    }
}

final class ScrollWheelCaptureView: NSView {
    var onDelta: ((Double) -> Void)?
    var onSet: ((Double) -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Scroll-only areas let clicks pass through to underlying SwiftUI controls.
        guard onSet != nil else { return nil }
        return super.hitTest(point)
    }

    override func scrollWheel(with event: NSEvent) {
        if onDelta != nil {
            handleScroll(event)
        } else {
            super.scrollWheel(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard onSet != nil else {
            super.mouseDown(with: event)
            return
        }
        updateForPointer(event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard onSet != nil else {
            super.mouseDragged(with: event)
            return
        }
        updateForPointer(event)
    }

    private func updateForPointer(_ event: NSEvent) {
        guard let onSet, bounds.width > 0 else { return }
        let local = convert(event.locationInWindow, from: nil)
        let ratio = min(max(Double(local.x / bounds.width), 0), 1)
        onSet(ratio)
    }

    private func handleScroll(_ event: NSEvent) {
        guard let onDelta else { return }
        let dy = event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY
        let dx = event.isDirectionInvertedFromDevice ? -event.scrollingDeltaX : event.scrollingDeltaX
        let raw = abs(dy) >= abs(dx) ? dy : dx
        guard raw != 0 else { return }
        let delta: Double
        if event.hasPreciseScrollingDeltas {
            delta = Double(raw) / 180.0
        } else {
            let sign: Double = raw > 0 ? 1 : -1
            delta = sign * max(0.04, min(abs(Double(raw)) * 0.025, 0.10))
        }
        onDelta(delta)
    }
}

/// Interactive capsule control bar that adjusts via mouse wheel scroll and click/drag.
struct ScrollableControlBar: View {
    let icon: String
    let label: String
    let value: Double
    var height: CGFloat = 14
    var fontSize: CGFloat = 11
    var muted: Bool = false
    var tint: Color? = nil
    var compact: Bool = false
    /// Shared label column width so every bar in a stack starts at the same x.
    var labelWidth: CGFloat? = nil
    /// An app icon, shown instead of the `icon` symbol and faded when muted.
    var image: NSImage? = nil
    var onIconClick: (() -> Void)? = nil
    var onScrollDelta: ((Double) -> Void)?
    let onSet: (Double) -> Void

    private var state: AppState { AppState.shared }

    var body: some View {
        let clamped = min(max(value, 0), 1)
        let fillColor = muted ? state.palette.muted.color.opacity(0.45) : (tint ?? state.palette.accentFill.color)
        let iconSide = max(11, fontSize * 1.12)

        return HStack(spacing: compact ? 4 : 6) {
            if let onIconClick {
                Button(action: onIconClick) {
                    Group {
                        if let image {
                            Image(nsImage: image)
                                .resizable()
                                .frame(width: min(iconSide + 2, height), height: min(iconSide + 2, height))
                                .saturation(muted ? 0 : 1)
                                .opacity(muted ? 0.45 : 1)
                        } else {
                            Image(systemName: icon)
                                .font(.system(size: iconSide * 0.88, weight: .medium))
                                .foregroundStyle((muted ? state.palette.muted : state.palette.foreground).color)
                        }
                    }
                    .frame(width: iconSide + 2, height: height)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
            } else {
                Image(systemName: icon)
                    .font(.system(size: iconSide * 0.88, weight: .medium))
                    .foregroundStyle(state.palette.muted.color)
                    .frame(width: iconSide + 2, height: height)
            }

            if !label.isEmpty {
                Text(label)
                    .font(Fonts.text(fontSize, weight: 500))
                    .foregroundStyle(state.palette.foreground.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .truncationMode(.tail)
                    .frame(width: labelWidth, alignment: .leading)
                    .frame(minWidth: labelWidth == nil ? (compact ? 24 : 32) : nil,
                           maxWidth: labelWidth == nil ? (compact ? 42 : 62) : nil,
                           alignment: .leading)
            }

            GeometryReader { proxy in
                let w = max(proxy.size.width, 1)
                let barH = max(6, min(height, 14))
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(state.palette.foreground.color.opacity(0.14))
                    Capsule(style: .continuous)
                        .fill(fillColor)
                        .frame(width: max(clamped > 0.01 ? barH : 0, w * CGFloat(clamped)))
                }
                .frame(height: barH)
                .frame(maxHeight: .infinity, alignment: .center)
                .liquidGlassHover(isCapsule: true, alwaysGlass: true)
                .overlay {
                    ScrollWheelArea(
                        onDelta: onScrollDelta.map { fn in
                            { delta in fn(delta) }
                        },
                        onSet: onSet
                    )
                }
            }
            .frame(height: height)

            Text("\(Int((clamped * 100).rounded()))%")
                .font(Fonts.mono(max(9.5, fontSize * 0.9), weight: 500))
                .foregroundStyle(state.palette.muted.color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(width: max(compact ? 25 : 30, fontSize * (compact ? 2.3 : 2.6)), alignment: .trailing)
        }
        .padding(.horizontal, compact ? 2 : 4)
        .frame(height: height)
    }
}
