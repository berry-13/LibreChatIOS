import LibreChatDomain
import SwiftUI

/// LibreChat-web's generic custom-endpoint mark: lucide's stroke-drawn
/// "bot" (antenna, rounded head, side arms, two eyes) on a 24-unit grid.
struct BotGlyph: View {
    var body: some View {
        Canvas { context, size in
            let unit = min(size.width, size.height) / 24
            let scaled = BotGlyphPath()
                .path(in: CGRect(x: 0, y: 0, width: 24, height: 24))
                .applying(CGAffineTransform(scaleX: unit, y: unit))
            context.stroke(
                scaled,
                with: .color(.primary),
                style: StrokeStyle(lineWidth: 2 * unit, lineCap: .round, lineJoin: .round)
            )
        }
        .aspectRatio(1, contentMode: .fit)
    }

    private struct BotGlyphPath: Shape {
        func path(in rect: CGRect) -> Path {
            let unit = min(rect.width, rect.height) / 24
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: rect.minX + x * unit, y: rect.minY + y * unit)
            }
            var path = Path()
            // Antenna: up from the head, then left.
            path.move(to: point(12, 8))
            path.addLine(to: point(12, 4))
            path.addLine(to: point(8, 4))
            // Side arms.
            path.move(to: point(2, 14))
            path.addLine(to: point(4, 14))
            path.move(to: point(20, 14))
            path.addLine(to: point(22, 14))
            // Eyes.
            path.move(to: point(9, 13))
            path.addLine(to: point(9, 15))
            path.move(to: point(15, 13))
            path.addLine(to: point(15, 15))
            path.addPath(Path(roundedRect: CGRect(
                origin: point(4, 8),
                size: CGSize(width: 16 * unit, height: 12 * unit)
            ), cornerRadius: 2 * unit))
            return path
        }
    }
}
