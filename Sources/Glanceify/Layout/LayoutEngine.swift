import Foundation
import CoreGraphics

/// One widget's place on screen for a given template.
nonisolated struct ResolvedArea: Equatable, Sendable {
    /// Frame in the dashboard view's coordinates (top-left origin).
    var frame: CGRect
    /// Outline in the frame's own coordinates, always `LayoutTemplate.renderVertices` points.
    var polygon: [CGPoint]
    /// Extra padding so content stays clear of slanted edges and the notch cutout.
    var insetTop: CGFloat
    var insetLeft: CGFloat
    var insetRight: CGFloat
    var variant: String?
}

nonisolated enum LayoutEngine {
    /// Maps a template onto `bounds`. Pinned widgets keep their own rect in every template;
    /// whatever would overlap them is moved to the slot the pinned widget left free, or trimmed.
    static func resolve(
        _ template: LayoutTemplate,
        in bounds: CGRect,
        safeTop: CGFloat,
        notchRect: CGRect = .zero,
        pinned: [String: [Double]]
    ) -> [WidgetKind: ResolvedArea] {
        guard template.grid.count == 2, template.grid[0] > 0, template.grid[1] > 0 else { return [:] }
        // Fit the template's occupied extent into the screen area below the menu-bar strip,
        // filling the entire display with uniform margin on sides and bottom.
        let allPoints = template.areas.flatMap { $0.polygon }
        guard !allPoints.isEmpty else { return [:] }
        let extent = Polygon.boundingBox(allPoints)
        guard extent.width > 0, extent.height > 0 else { return [:] }
        let margin = max(12, (min(bounds.width, bounds.height) * 0.018).rounded())
        let content = CGRect(
            x: bounds.minX + margin,
            y: bounds.minY + safeTop + 2,
            width: bounds.width - margin * 2,
            height: bounds.height - safeTop - margin - 2
        )
        let scaleX = content.width / extent.width
        let scaleY = content.height / extent.height

        var polygons: [WidgetKind: [CGPoint]] = [:]
        var variants: [WidgetKind: String] = [:]
        for area in template.areas {
            guard let kind = WidgetKind(rawValue: area.widget), !area.polygon.isEmpty else { continue }
            polygons[kind] = area.polygon.map {
                CGPoint(x: content.minX + ($0.x - extent.minX) * scaleX, y: content.minY + ($0.y - extent.minY) * scaleY)
            }
            variants[kind] = area.variant
        }

        // Pinned widgets.
        var freedSlots: [[CGPoint]] = []
        var pinnedRects: [WidgetKind: CGRect] = [:]
        for (id, values) in pinned {
            guard let kind = WidgetKind(rawValue: id), values.count == 4, polygons[kind] != nil else { continue }
            let rect = CGRect(
                x: bounds.minX + values[0] * bounds.width, y: bounds.minY + values[1] * bounds.height,
                width: values[2] * bounds.width, height: values[3] * bounds.height
            ).intersection(bounds)
            guard rect.width > 40, rect.height > 40 else { continue }
            if let slot = polygons[kind] { freedSlots.append(slot) }
            pinnedRects[kind] = rect
            polygons[kind] = rectPolygon(rect)
        }
        if !pinnedRects.isEmpty {
            let gap = max(4, bounds.width * 0.008)
            for kind in WidgetKind.allCases where pinnedRects[kind] == nil {
                guard var polygon = polygons[kind] else { continue }
                for pinnedRect in pinnedRects.values {
                    let blocked = pinnedRect.insetBy(dx: -gap, dy: -gap)
                    guard Polygon.boundingBox(polygon).intersects(blocked) else { continue }
                    if let index = freedSlots.firstIndex(where: { slot in
                        !pinnedRects.values.contains { Polygon.boundingBox(slot).intersects($0.insetBy(dx: -gap, dy: -gap)) }
                    }) {
                        polygon = freedSlots.remove(at: index)
                    } else {
                        polygon = rectPolygon(largestRemainder(of: Polygon.boundingBox(polygon), minus: blocked))
                    }
                }
                polygons[kind] = polygon
            }
        }

        let hasNotch = notchRect.width > 0
        let notchPad: CGFloat = 12
        let recessDepth: CGFloat = 18
        let nMinX = notchRect.minX - notchPad
        let nMaxX = notchRect.maxX + notchPad

        var result: [WidgetKind: ResolvedArea] = [:]
        for (kind, polygon) in polygons {
            var points = polygon
            if Polygon.signedArea(points) < 0 { points.reverse() }
            var box = Polygon.boundingBox(points)
            if box.minY < bounds.minY + safeTop {
                // Never draw under the notch / menu-bar strip.
                let shift = bounds.minY + safeTop - box.minY
                let squeeze = (box.height - shift) / box.height
                points = points.map { CGPoint(x: $0.x, y: box.maxY - (box.maxY - $0.y) * squeeze) }
                box = Polygon.boundingBox(points)
            }
            var insetTop: CGFloat = 0
            if hasNotch,
               box.minY <= content.minY + 10,
               box.maxX > nMinX,
               box.minX < nMaxX {
                let carved = applyNotchCutout(points, nMinX: nMinX, nMaxX: nMaxX, topY: box.minY, depth: recessDepth)
                if carved.didCarve {
                    points = carved.points
                    box = Polygon.boundingBox(points)
                    insetTop = recessDepth
                }
            }
            let frame = CGRect(
                x: (box.minX * 2).rounded() / 2, y: (box.minY * 2).rounded() / 2,
                width: (box.width * 2).rounded() / 2, height: (box.height * 2).rounded() / 2
            )
            guard frame.width >= 24, frame.height >= 24 else { continue }
            let local = points.map { CGPoint(x: $0.x - box.minX, y: $0.y - box.minY) }
            let insets = Polygon.horizontalInsets(local)
            result[kind] = ResolvedArea(
                frame: frame,
                polygon: Polygon.normalized(local, count: LayoutTemplate.renderVertices),
                insetTop: insetTop,
                insetLeft: insets.left,
                insetRight: insets.right,
                variant: variants[kind]
            )
        }
        return result
    }

    /// Carves a gentle downward step into a widget's top edge wherever it sits directly under the notch.
    private static func applyNotchCutout(
        _ points: [CGPoint],
        nMinX: CGFloat,
        nMaxX: CGFloat,
        topY: CGFloat,
        depth: CGFloat
    ) -> (points: [CGPoint], didCarve: Bool) {
        let count = points.count
        guard count >= 3 else { return (points, false) }
        var out: [CGPoint] = []
        var carved = false
        var dropNextTopVertex = false
        for i in 0..<count {
            let a = points[i]
            let b = points[(i + 1) % count]
            if dropNextTopVertex {
                dropNextTopVertex = false
                out.append(CGPoint(x: a.x, y: topY + depth))
                continue
            }
            let aOnTop = abs(a.y - topY) < 2.5
            let bOnTop = abs(b.y - topY) < 2.5
            if aOnTop && bOnTop && b.x > a.x + 1 {
                let x1 = a.x
                let x2 = b.x
                if x1 < nMinX - 6 && x2 > nMaxX + 6 {
                    // Spans across the whole notch: dip only under the notch width.
                    out.append(a)
                    out.append(CGPoint(x: nMinX, y: topY))
                    out.append(CGPoint(x: nMinX, y: topY + depth))
                    out.append(CGPoint(x: nMaxX, y: topY + depth))
                    out.append(CGPoint(x: nMaxX, y: topY))
                    carved = true
                    continue
                } else if x1 < nMinX - 6 && x2 > nMinX {
                    // Enters the notch from the left.
                    out.append(a)
                    out.append(CGPoint(x: nMinX, y: topY))
                    out.append(CGPoint(x: nMinX, y: topY + depth))
                    dropNextTopVertex = true
                    carved = true
                    continue
                } else if x1 < nMaxX && x2 > nMaxX + 6 {
                    // Exits the notch toward the right.
                    out.append(CGPoint(x: x1, y: topY + depth))
                    out.append(CGPoint(x: nMaxX, y: topY + depth))
                    out.append(CGPoint(x: nMaxX, y: topY))
                    carved = true
                    continue
                } else if x1 >= nMinX - 6 && x2 <= nMaxX + 6 {
                    // Wholly underneath the notch.
                    out.append(CGPoint(x: a.x, y: topY + depth))
                    dropNextTopVertex = true
                    carved = true
                    continue
                }
            }
            out.append(a)
        }
        if dropNextTopVertex && !out.isEmpty {
            out[0].y = topY + depth
        }
        return (out, carved)
    }

    private static func rectPolygon(_ rect: CGRect) -> [CGPoint] {
        [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY),
        ]
    }

    /// The biggest rectangle left of `rect` after cutting away `hole`.
    private static func largestRemainder(of rect: CGRect, minus hole: CGRect) -> CGRect {
        let candidates = [
            CGRect(x: rect.minX, y: rect.minY, width: max(0, hole.minX - rect.minX), height: rect.height),
            CGRect(x: hole.maxX, y: rect.minY, width: max(0, rect.maxX - hole.maxX), height: rect.height),
            CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: max(0, hole.minY - rect.minY)),
            CGRect(x: rect.minX, y: hole.maxY, width: rect.width, height: max(0, rect.maxY - hole.maxY)),
        ]
        return candidates.max { $0.width * $0.height < $1.width * $1.height } ?? .zero
    }
}
