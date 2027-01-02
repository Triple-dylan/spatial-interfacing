import SwiftUI
import XCTest
@testable import GestureStudio

/// Draws the window's controls over a stand-in camera picture so the look can be
/// checked from the test log (SNAP lines) without a Mac screen.
@MainActor
final class UIRenderTests: XCTestCase {
    private func fakeCamera(_ w: CGFloat, _ h: CGFloat) -> some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.22, green: 0.2, blue: 0.17), Color(red: 0.07, green: 0.07, blue: 0.08)],
                           startPoint: .top, endPoint: .bottom)
            Ellipse().fill(Color(red: 0.32, green: 0.27, blue: 0.22))
                .frame(width: w * 0.34, height: h * 0.55).offset(y: h * 0.22).blur(radius: 30)
            Circle().fill(Color(red: 0.4, green: 0.33, blue: 0.27))
                .frame(width: h * 0.26).offset(y: -h * 0.02).blur(radius: 14)
        }
        .frame(width: w, height: h)
    }

    private func render<V: View>(_ name: String, _ w: CGFloat, _ h: CGFloat, @ViewBuilder _ content: () -> V) throws {
        let view = content()
            .frame(width: w, height: h)
            .environment(\.colorScheme, .dark)
        let r = ImageRenderer(content: view)
        r.scale = 1
        let img = try XCTUnwrap(r.cgImage, "rendered \(name)")
        XCTAssertEqual(img.width, Int(w))
        XRayRenderTests.printImage(name, img, png: true)
    }

    private func controllerWithStatus() -> StudioController {
        let c = StudioController()
        c.trackingSource = "Hands: none in view"
        return c
    }

    func testStudioWindowLooksClean() throws {
        let c = controllerWithStatus()
        for (name, w, h) in [("ui-studio", 1280.0, 800.0), ("ui-studio-small", 900.0, 600.0)] {
            try render(name, w, h) {
                ZStack {
                    fakeCamera(w, h)
                    BoardControlsView()
                    StudioChromeView()
                }
                .environmentObject(c)
            }
        }
    }

    func testHelpCard() throws {
        let c = controllerWithStatus()
        c.showHelp = true
        try render("ui-help", 1280, 800) {
            ZStack {
                fakeCamera(1280, 800)
                BoardControlsView()
                StudioChromeView()
            }
            .environmentObject(c)
        }
    }

    func testControlModeMiniWindow() throws {
        let c = StudioController()
        c.cursorMode = true
        try render("ui-control", 360, 225) {
            ZStack {
                fakeCamera(360, 225)
                ControlMiniView()
            }
            .environmentObject(c)
        }
        c.modeSwitchProgress = 0.6
        try render("ui-control-switching", 360, 225) {
            ZStack {
                fakeCamera(360, 225)
                ControlMiniView()
            }
            .environmentObject(c)
        }
    }
}
