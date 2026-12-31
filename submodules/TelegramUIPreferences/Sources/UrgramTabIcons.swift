import Foundation
import UIKit

/// Abu al-Abd's five navigation-bar icons, exactly as supplied: one
/// 24-point grid, 1.5 stroke, round caps and joins. Every root tab
/// assigns these images directly and carries no animated tab glyph,
/// so Telegram's newer animated icons cannot replace them in any
/// tab-bar renderer or when Reduce Motion changes.
public enum UrgramTabIcon {
    case messages
    case calls
    case activity
    case profile
    case settings

    public func image() -> UIImage {
        let size = CGSize(width: 26.0, height: 26.0)
        let scale = size.width / 24.0
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            return CGPoint(x: x * scale, y: y * scale)
        }

        var paths: [UIBezierPath] = []
        switch self {
        case .messages:
            let path = UIBezierPath()
            path.move(to: point(10.065, 20.617))
            path.addCurve(to: point(21.272, 13.860), controlPoint1: point(15.190, 21.741), controlPoint2: point(20.208, 18.715))
            path.addCurve(to: point(13.920, 3.035), controlPoint1: point(22.337, 9.005), controlPoint2: point(19.045, 4.158))
            path.addCurve(to: point(2.713, 9.791), controlPoint1: point(8.795, 1.911), controlPoint2: point(3.778, 4.936))
            path.addCurve(to: point(4.956, 17.718), controlPoint1: point(2.075, 12.704), controlPoint2: point(3.004, 15.614))
            path.addLine(to: point(4.000, 22.500))
            path.addLine(to: point(8.356, 20.080))
            path.addCurve(to: point(10.065, 20.617), controlPoint1: point(8.898, 20.305), controlPoint2: point(9.469, 20.486))
            path.close()
            paths.append(path)
        case .calls:
            let path = UIBezierPath()
            path.move(to: point(4.58, 3.71))
            path.addLine(to: point(5.18, 3.12))
            path.addCurve(to: point(8.09, 3.46), controlPoint1: point(6.04, 2.29), controlPoint2: point(7.45, 2.45))
            path.addLine(to: point(9.13, 5.09))
            path.addCurve(to: point(8.75, 8.54), controlPoint1: point(9.83, 6.19), controlPoint2: point(9.67, 7.62))
            path.addLine(to: point(8.55, 8.74))
            path.addCurve(to: point(8.35, 9.80), controlPoint1: point(8.27, 9.02), controlPoint2: point(8.19, 9.44))
            path.addCurve(to: point(14.02, 15.67), controlPoint1: point(9.46, 12.38), controlPoint2: point(11.48, 14.47))
            path.addLine(to: point(14.16, 15.74))
            path.addCurve(to: point(15.30, 15.54), controlPoint1: point(14.54, 15.92), controlPoint2: point(15.00, 15.84))
            path.addLine(to: point(15.48, 15.36))
            path.addCurve(to: point(18.89, 14.98), controlPoint1: point(16.39, 14.45), controlPoint2: point(17.80, 14.29))
            path.addLine(to: point(20.49, 16.00))
            path.addCurve(to: point(20.80, 18.95), controlPoint1: point(21.52, 16.66), controlPoint2: point(21.67, 18.10))
            path.addLine(to: point(20.27, 19.46))
            path.addCurve(to: point(13.17, 20.75), controlPoint1: point(18.39, 21.30), controlPoint2: point(15.58, 21.81))
            path.addLine(to: point(13.02, 20.69))
            path.addCurve(to: point(3.17, 10.68), controlPoint1: point(8.58, 18.74), controlPoint2: point(5.05, 15.16))
            path.addCurve(to: point(4.58, 3.71), controlPoint1: point(2.16, 8.29), controlPoint2: point(2.72, 5.53))
            path.close()
            paths.append(path)
        case .activity:
            let outline = UIBezierPath()
            outline.move(to: point(9.00, 22.00))
            outline.addLine(to: point(15.00, 22.00))
            outline.addCurve(to: point(22.00, 15.00), controlPoint1: point(20.00, 22.00), controlPoint2: point(22.00, 20.00))
            outline.addLine(to: point(22.00, 9.00))
            outline.addCurve(to: point(15.00, 2.00), controlPoint1: point(22.00, 4.00), controlPoint2: point(20.00, 2.00))
            outline.addLine(to: point(9.00, 2.00))
            outline.addCurve(to: point(2.00, 9.00), controlPoint1: point(4.00, 2.00), controlPoint2: point(2.00, 4.00))
            outline.addLine(to: point(2.00, 15.00))
            outline.addCurve(to: point(9.00, 22.00), controlPoint1: point(2.00, 20.00), controlPoint2: point(4.00, 22.00))
            outline.close()
            paths.append(outline)

            let pulse = UIBezierPath()
            pulse.move(to: point(7.32, 14.49))
            pulse.addLine(to: point(9.70, 11.40))
            pulse.addCurve(to: point(11.12, 11.22), controlPoint1: point(10.05, 10.96), controlPoint2: point(10.68, 10.88))
            pulse.addLine(to: point(12.95, 12.66))
            pulse.addCurve(to: point(14.36, 12.49), controlPoint1: point(13.39, 13.00), controlPoint2: point(14.02, 12.92))
            pulse.addLine(to: point(16.67, 9.51))
            paths.append(pulse)
        case .profile:
            let head = UIBezierPath()
            head.move(to: point(12.16, 10.87))
            head.addCurve(to: point(11.83, 10.87), controlPoint1: point(12.06, 10.86), controlPoint2: point(11.94, 10.86))
            head.addCurve(to: point(7.56, 6.44), controlPoint1: point(9.45, 10.79), controlPoint2: point(7.56, 8.84))
            head.addCurve(to: point(12.00, 2.00), controlPoint1: point(7.56, 3.99), controlPoint2: point(9.54, 2.00))
            head.addCurve(to: point(16.44, 6.44), controlPoint1: point(14.45, 2.00), controlPoint2: point(16.44, 3.99))
            head.addCurve(to: point(12.16, 10.87), controlPoint1: point(16.43, 8.84), controlPoint2: point(14.54, 10.79))
            head.close()
            paths.append(head)

            let shoulders = UIBezierPath()
            shoulders.move(to: point(7.15, 14.56))
            shoulders.addCurve(to: point(7.15, 20.43), controlPoint1: point(4.73, 16.18), controlPoint2: point(4.73, 18.82))
            shoulders.addCurve(to: point(17.17, 20.43), controlPoint1: point(9.90, 22.27), controlPoint2: point(14.42, 22.27))
            shoulders.addCurve(to: point(17.17, 14.56), controlPoint1: point(19.59, 18.81), controlPoint2: point(19.59, 16.17))
            shoulders.addCurve(to: point(7.15, 14.56), controlPoint1: point(14.43, 12.73), controlPoint2: point(9.91, 12.73))
            shoulders.close()
            paths.append(shoulders)
        case .settings:
            let outline = UIBezierPath()
            outline.move(to: point(3.00, 9.10))
            outline.addLine(to: point(3.00, 14.88))
            outline.addCurve(to: point(5.00, 18.35), controlPoint1: point(3.00, 17.00), controlPoint2: point(3.00, 17.00))
            outline.addLine(to: point(10.50, 21.53))
            outline.addCurve(to: point(13.50, 21.53), controlPoint1: point(11.33, 22.01), controlPoint2: point(12.68, 22.01))
            outline.addLine(to: point(19.00, 18.35))
            outline.addCurve(to: point(21.00, 14.89), controlPoint1: point(21.00, 17.00), controlPoint2: point(21.00, 17.00))
            outline.addLine(to: point(21.00, 9.10))
            outline.addCurve(to: point(19.00, 5.64), controlPoint1: point(21.00, 6.99), controlPoint2: point(21.00, 6.99))
            outline.addLine(to: point(13.50, 2.46))
            outline.addCurve(to: point(10.50, 2.46), controlPoint1: point(12.68, 1.98), controlPoint2: point(11.33, 1.98))
            outline.addLine(to: point(5.00, 5.64))
            outline.addCurve(to: point(3.00, 9.10), controlPoint1: point(3.00, 6.99), controlPoint2: point(3.00, 6.99))
            outline.close()
            paths.append(outline)

            let center = UIBezierPath()
            center.move(to: point(15.00, 12.00))
            center.addCurve(to: point(12.00, 15.00), controlPoint1: point(15.00, 13.65), controlPoint2: point(13.65, 15.00))
            center.addCurve(to: point(9.00, 12.00), controlPoint1: point(10.34, 15.00), controlPoint2: point(9.00, 13.65))
            center.addCurve(to: point(12.00, 9.00), controlPoint1: point(9.00, 10.34), controlPoint2: point(10.34, 9.00))
            center.addCurve(to: point(15.00, 12.00), controlPoint1: point(13.65, 9.00), controlPoint2: point(15.00, 10.34))
            center.close()
            paths.append(center)
        }

        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { _ in
            for path in paths {
                path.lineWidth = 1.5 * scale
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                UIColor.black.setStroke()
                path.stroke()
            }
        }
        return image.withRenderingMode(.alwaysTemplate)
    }
}
