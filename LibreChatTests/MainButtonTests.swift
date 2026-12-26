import SwiftUI
import XCTest
@testable import LibreChat

@MainActor
final class MainButtonTests: XCTestCase {
    /// Measured on the drawn button, so a system style that picks its own text
    /// colour is caught too.
    func testTextStaysReadableOnFilledButtons() throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let mode = style == .dark ? "dark" : "light"
            let main = Button("MMMMMM") {}.buttonStyle(.main)
            XCTAssertGreaterThan(try contrast(of: main, in: style), 4.5, "Main button, \(mode)")
            XCTAssertGreaterThan(try contrast(of: main.disabled(true), in: style), 2, "Disabled main button, \(mode)")
            let green = Button("MMMMMM") {}.buttonStyle(GreenContinueButtonStyle())
            XCTAssertGreaterThan(try contrast(of: green, in: style), 3, "Green button, \(mode)")
        }
    }

    /// Whatever floats over the chat can lie on any picture. Glass fades to its
    /// final look, so the worst moment on the way counts too.
    func testFloatingTextStaysReadableOverPictures() throws {
        let pictures: [(String, Color)] = [
            ("black", .black), ("white", .white), ("purple", Color(red: 0.66, green: 0.6, blue: 0.95)), ("green", .green)
        ]
        for style in [UIUserInterfaceStyle.light, .dark] {
            for (name, picture) in pictures {
                let kinds = [
                    ("text", AnyShapeStyle(.primary)), ("hint", AnyShapeStyle(Color.hint)), ("second", AnyShapeStyle(.secondary))
                ]
                for (kind, color) in kinds {
                    let floating = ZStack {
                        picture
                        Text("MMMMMM").foregroundStyle(color).padding().adaptiveGlass(in: Capsule())
                    }
                    XCTAssertGreaterThan(
                        try contrast(of: floating, in: style, moments: 6), 4.5,
                        "\(kind) over \(name), \(style == .dark ? "dark" : "light")"
                    )
                }
            }
        }
    }

    func testFilledButtonsUseTheSharedStyle() throws {
        let app = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "LibreChat")
        let files = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        guard !files.isEmpty else { throw XCTSkip("The sources are not on this machine.") }
        let offenders = try files.filter { file in
            let source = try String(contentsOf: file, encoding: .utf8)
            return file.lastPathComponent != "MainButtonStyle.swift"
                && ["borderedProminent", "glassProminent"].contains { source.localizedCaseInsensitiveContains($0) }
        }
        XCTAssertEqual(offenders.map(\.lastPathComponent), [], "Use .buttonStyle(.main), it keeps text and fill apart.")
    }

    /// The contrast ratio between text and fill in the middle of the button,
    /// where nothing else is. Single odd pixels at either end do not count.
    /// With more than one moment, the lowest of them.
    private func contrast(of button: some View, in style: UIUserInterfaceStyle, moments: Int = 1) throws -> Double {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 240, height: 100)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = UIHostingController(
            rootView: button.frame(maxWidth: .infinity, maxHeight: .infinity).ignoresSafeArea()
        )
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        return try (0..<moments).map { _ in
            RunLoop.main.run(until: Date(timeIntervalSinceNow: moments == 1 ? 0.2 : 0.1))
            return try contrast(in: window)
        }.min() ?? 0
    }

    private func contrast(in window: UIWindow) throws -> Double {
        let size = (width: 120, height: 24)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let picture = UIGraphicsImageRenderer(size: CGSize(width: size.width / 3, height: size.height / 3), format: format).image { _ in
            let origin = CGPoint(x: size.width / 6 - 120, y: size.height / 6 - 50)
            window.drawHierarchy(in: CGRect(origin: origin, size: window.bounds.size), afterScreenUpdates: true)
        }
        let context = try XCTUnwrap(CGContext(
            data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: size.width * 4,
            space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(try XCTUnwrap(picture.cgImage), in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        let pixels = Array(UnsafeBufferPointer(start: bytes, count: size.width * size.height * 4))
        let luminances = stride(from: 0, to: pixels.count, by: 4).map { index in
            zip([0.2126, 0.7152, 0.0722], pixels[index..<index + 3]).reduce(0.0) { sum, part in
                let value = Double(part.1) / 255
                return sum + part.0 * (value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4))
            }
        }.sorted()
        let edge = luminances.count / 20
        return (luminances[luminances.count - 1 - edge] + 0.05) / (luminances[edge] + 0.05)
    }
}
