import Foundation
import CoreGraphics

/// A layout template: named widget areas on a fractional grid. Loaded from JSON so templates
/// can be edited or added without recompiling.
///
/// ```json
/// { "id": "bento", "name": "Bento", "grid": [290, 188],
///   "areas": [ { "widget": "clock", "rect": [4, 9, 116, 94] },
///              { "widget": "mail", "shape": [[71,95],[135,95],[121,119],[115,184],[63,184]] } ] }
/// ```
/// `grid` is the size of the coordinate space mapped onto the whole screen; coordinates may be
/// fractional. An area is either a `rect` `[x, y, width, height]` or a polygon `shape` of 3 to 8
/// points. `variant` selects an alternate arrangement of the widget's content (e.g. "vertical").
nonisolated struct LayoutTemplate: Codable, Equatable, Sendable, Identifiable {
    var id: String
    var name: String
    var order: Int?
    var grid: [Double]
    var background: Background?
    var areas: [Area]

    nonisolated struct Background: Codable, Equatable, Sendable {
        var kind: String
    }

    nonisolated struct Area: Codable, Equatable, Sendable {
        var widget: String
        var rect: [Double]?
        var shape: [[Double]]?
        var variant: String?

        /// Polygon in grid units, clockwise from the top-left corner for rects.
        var polygon: [CGPoint] {
            if let shape, shape.count >= 3, shape.allSatisfy({ $0.count == 2 }) {
                return shape.map { CGPoint(x: $0[0], y: $0[1]) }
            }
            if let rect, rect.count == 4 {
                let r = CGRect(x: rect[0], y: rect[1], width: rect[2], height: rect[3])
                return [
                    CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                    CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY),
                ]
            }
            return []
        }
    }

    static let clockShare = 0.20
    static let clockTolerance = 0.005
    static let maxVertices = 8
    static let renderVertices = 12

    /// Human-readable problems, in the UI language. An empty list means the template is usable.
    func validate() -> [String] {
        var issues: [String] = []
        guard grid.count == 2, grid[0] > 0, grid[1] > 0 else {
            return [locOffMain("\"grid\" must be [width, height] with positive values.", "\"grid\" debe ser [ancho, alto] con valores positivos.")]
        }
        let bounds = CGRect(x: 0, y: 0, width: grid[0], height: grid[1]).insetBy(dx: -0.001, dy: -0.001)
        var seen = Set<String>()
        for area in areas {
            guard WidgetKind(rawValue: area.widget) != nil else {
                issues.append(locOffMain("Unknown widget: \"\(area.widget)\".", "Widget desconocido: \"\(area.widget)\"."))
                continue
            }
            if !seen.insert(area.widget).inserted {
                issues.append(locOffMain("The widget \"\(area.widget)\" appears more than once.", "El widget \"\(area.widget)\" aparece más de una vez."))
            }
            if let shape = area.shape {
                if shape.count < 3 || shape.count > Self.maxVertices || shape.contains(where: { $0.count != 2 }) {
                    issues.append(locOffMain("\"shape\" of \"\(area.widget)\" must have 3 to \(Self.maxVertices) points [x, y].", "\"shape\" de \"\(area.widget)\" debe tener de 3 a \(Self.maxVertices) puntos [x, y]."))
                    continue
                }
            } else if area.rect?.count != 4 || (area.rect?[2] ?? 0) <= 0 || (area.rect?[3] ?? 0) <= 0 {
                issues.append(locOffMain("\"\(area.widget)\" needs \"rect\": [x, y, width, height] or \"shape\".", "\"\(area.widget)\" necesita \"rect\": [x, y, ancho, alto] o \"shape\"."))
                continue
            }
            if area.polygon.contains(where: { !bounds.contains($0) }) {
                issues.append(locOffMain("\"\(area.widget)\" goes outside the grid.", "\"\(area.widget)\" se sale de la retícula."))
            }
        }
        if let clock = areas.first(where: { $0.widget == WidgetKind.clock.rawValue }), !clock.polygon.isEmpty {
            let share = Polygon.area(clock.polygon) / (grid[0] * grid[1])
            if abs(share - Self.clockShare) > Self.clockTolerance {
                let percent = (share * 1000).rounded() / 10
                issues.append(locOffMain("The clock covers \(percent)% of the area; it must cover 20%.", "El reloj ocupa \(percent) % del área; debe ocupar 20 %."))
            }
        } else {
            issues.append(locOffMain("The clock area is missing.", "Falta el área del reloj."))
        }
        return issues
    }
}

/// Polygon helpers shared by validation, layout and shape drawing.
nonisolated enum Polygon {
    static func area(_ points: [CGPoint]) -> Double {
        guard points.count >= 3 else { return 0 }
        var sum = 0.0
        for index in points.indices {
            let a = points[index], b = points[(index + 1) % points.count]
            sum += Double(a.x * b.y - b.x * a.y)
        }
        return abs(sum) / 2
    }

    static func signedArea(_ points: [CGPoint]) -> Double {
        var sum = 0.0
        for index in points.indices {
            let a = points[index], b = points[(index + 1) % points.count]
            sum += Double(a.x * b.y - b.x * a.y)
        }
        return sum / 2
    }

    static func boundingBox(_ points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .zero }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for point in points.dropFirst() {
            minX = min(minX, point.x); maxX = max(maxX, point.x)
            minY = min(minY, point.y); maxY = max(maxY, point.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Same winding (clockwise on a y-down canvas), starting at the vertex nearest the top-left
    /// corner, and exactly `count` vertices (extra ones are added at edge midpoints). With every
    /// shape normalised this way, two shapes interpolate vertex by vertex without twisting.
    static func normalized(_ input: [CGPoint], count: Int) -> [CGPoint] {
        guard input.count >= 3 else { return input }
        var points = input
        if signedArea(points) < 0 { points.reverse() }
        let box = boundingBox(points)
        let start = points.indices.min { lhs, rhs in
            hypot(points[lhs].x - box.minX, points[lhs].y - box.minY) < hypot(points[rhs].x - box.minX, points[rhs].y - box.minY)
        } ?? 0
        points = Array(points[start...] + points[..<start])
        while points.count < count {
            var longest = 0
            var longestLength: CGFloat = -1
            for index in points.indices {
                let a = points[index], b = points[(index + 1) % points.count]
                let length = hypot(b.x - a.x, b.y - a.y)
                if length > longestLength + 0.0001 {
                    longestLength = length
                    longest = index
                }
            }
            let a = points[longest], b = points[(longest + 1) % points.count]
            points.insert(CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), at: longest + 1)
        }
        return points
    }

    /// Closed path with rounded corners. Every vertex contributes one line and one curve segment,
    /// so paths built from equally sized vertex lists animate into each other.
    static func roundedPath(_ points: [CGPoint], radius: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let count = points.count
        guard count >= 3 else { return path }
        for index in 0..<count {
            let previous = points[(index + count - 1) % count]
            let current = points[index]
            let next = points[(index + 1) % count]
            let inLength = hypot(current.x - previous.x, current.y - previous.y)
            let outLength = hypot(next.x - current.x, next.y - current.y)
            let cross = (current.x - previous.x) * (next.y - current.y) - (current.y - previous.y) * (next.x - current.x)
            let isCorner = abs(cross) > 0.01 * max(inLength * outLength, 0.0001)
            let r = isCorner ? min(radius, inLength / 2, outLength / 2) : 0
            let entry = inLength > 0
                ? CGPoint(x: current.x - (current.x - previous.x) / inLength * r, y: current.y - (current.y - previous.y) / inLength * r)
                : current
            let exit = outLength > 0
                ? CGPoint(x: current.x + (next.x - current.x) / outLength * r, y: current.y + (next.y - current.y) / outLength * r)
                : current
            if index == 0 { path.move(to: entry) } else { path.addLine(to: entry) }
            path.addQuadCurve(to: exit, control: current)
        }
        path.closeSubpath()
        return path
    }

    /// Horizontal extent of the polygon at a given y, or nil when the row misses it.
    static func span(_ points: [CGPoint], atY y: CGFloat) -> (CGFloat, CGFloat)? {
        var crossings: [CGFloat] = []
        for index in points.indices {
            let a = points[index], b = points[(index + 1) % points.count]
            if (a.y <= y && b.y > y) || (b.y <= y && a.y > y) {
                crossings.append(a.x + (y - a.y) / (b.y - a.y) * (b.x - a.x))
            }
        }
        guard let low = crossings.min(), let high = crossings.max(), high > low else { return nil }
        return (low, high)
    }

    /// Left/right insets (in the polygon's own coordinates) that keep content clear of slanted
    /// or chamfered edges.
    static func horizontalInsets(_ points: [CGPoint]) -> (left: CGFloat, right: CGFloat) {
        let box = boundingBox(points)
        var left: CGFloat = 0, right: CGFloat = 0
        for fraction in [0.08, 0.3, 0.5, 0.7, 0.92] {
            guard let (low, high) = span(points, atY: box.minY + box.height * fraction) else { continue }
            left = max(left, low - box.minX)
            right = max(right, box.maxX - high)
        }
        return (left, right)
    }
}
