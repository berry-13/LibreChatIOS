import LibreChatDomain
import SwiftUI

/// LibreChat-web's default agents glyph is lucide's quill "Feather". The
/// lucide original is stroke-drawn (unsupported by the asset compiler), so
/// this is its filled silhouette.
struct FeatherShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let x = rect.minX
        let y = rect.minY
        var path = Path()
        // Quill body: from the stem base sweeping up to the rounded tip.
        path.move(to: CGPoint(x: x + 0.20 * w, y: y + 0.82 * h))
        path.addCurve(
            to: CGPoint(x: x + 0.22 * w, y: y + 0.40 * h),
            control1: CGPoint(x: x + 0.26 * w, y: y + 0.72 * h),
            control2: CGPoint(x: x + 0.13 * w, y: y + 0.55 * h)
        )
        path.addCurve(
            to: CGPoint(x: x + 0.70 * w, y: y + 0.06 * h),
            control1: CGPoint(x: x + 0.32 * w, y: y + 0.22 * h),
            control2: CGPoint(x: x + 0.50 * w, y: y + 0.06 * h)
        )
        path.addArc(
            center: CGPoint(x: x + 0.76 * w, y: y + 0.12 * h),
            radius: 0.085 * min(w, h),
            startAngle: .degrees(-75),
            endAngle: .degrees(80),
            clockwise: false
        )
        path.addCurve(
            to: CGPoint(x: x + 0.40 * w, y: y + 0.60 * h),
            control1: CGPoint(x: x + 0.92 * w, y: y + 0.32 * h),
            control2: CGPoint(x: x + 0.62 * w, y: y + 0.48 * h)
        )
        // Two barb notches along the lower edge, as in the feather original.
        path.addLine(to: CGPoint(x: x + 0.48 * w, y: y + 0.56 * h))
        path.addLine(to: CGPoint(x: x + 0.38 * w, y: y + 0.60 * h))
        path.addLine(to: CGPoint(x: x + 0.36 * w, y: y + 0.48 * h))
        path.addLine(to: CGPoint(x: x + 0.30 * w, y: y + 0.54 * h))
        path.addLine(to: CGPoint(x: x + 0.28 * w, y: y + 0.42 * h))
        path.addCurve(
            to: CGPoint(x: x + 0.20 * w, y: y + 0.82 * h),
            control1: CGPoint(x: x + 0.26 * w, y: y + 0.50 * h),
            control2: CGPoint(x: x + 0.28 * w, y: y + 0.68 * h)
        )
        path.closeSubpath()
        // Bare stem continuing past the body to the lower-left corner.
        path.move(to: CGPoint(x: x + 0.20 * w, y: y + 0.80 * h))
        path.addLine(to: CGPoint(x: x + 0.07 * w, y: y + 0.93 * h))
        path.addLine(to: CGPoint(x: x + 0.12 * w, y: y + 0.99 * h))
        path.addLine(to: CGPoint(x: x + 0.25 * w, y: y + 0.87 * h))
        path.closeSubpath()
        return path
    }
}
