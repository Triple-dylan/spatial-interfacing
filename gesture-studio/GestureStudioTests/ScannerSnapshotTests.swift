import AppKit
import CoreImage
import XCTest
@testable import GestureStudio

/// Runs the scanner filter on real photos that ship with macOS (and a drawn
/// scene as a fallback), checks that outlines light up, and prints the result
/// so the look can be checked by eye from the CI log.
final class ScannerSnapshotTests: XCTestCase {
    @MainActor
    func testScannerLightsUpOutlines() throws {
        let renderer = XRayRenderer()
        var inputs: [(String, CIImage)] = []
        for url in Self.samplePhotos(limit: 3) {
            if let image = CIImage(contentsOf: url) {
                let scale = 640 / max(image.extent.width, 1)
                let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                inputs.append((url.deletingPathExtension().lastPathComponent,
                               small.transformed(by: CGAffineTransform(translationX: -small.extent.minX, y: -small.extent.minY))))
            }
        }
        inputs.append(("drawn-scene", try XCTUnwrap(Self.drawnScene())))

        for (name, input) in inputs {
            let out = try XCTUnwrap(renderer.render(image: input), "scanner renders \(name)")
            let rep = NSBitmapImageRep(cgImage: out)
            var glowing = 0, total = 0
            for y in stride(from: 0, to: rep.pixelsHigh, by: 4) {
                for x in stride(from: 0, to: rep.pixelsWide, by: 4) {
                    guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    total += 1
                    if c.greenComponent > 0.45 && c.blueComponent > 0.45 && c.redComponent < c.greenComponent { glowing += 1 }
                }
            }
            let share = Double(glowing) / Double(max(total, 1))
            print("scanner \(name): glowing share \(share)")
            XCTAssertGreaterThan(share, 0.005, "\(name): some outlines glow cyan")
            XCTAssertLessThan(share, 0.6, "\(name): not everything glows")
            Self.printImage(name, input: input, output: out, renderer: renderer)
        }
    }

    private static func samplePhotos(limit: Int) -> [URL] {
        let roots = ["/Library/User Pictures", "/System/Library/Desktop Pictures"]
        var found: [URL] = []
        let fm = FileManager.default
        for root in roots {
            guard let walker = fm.enumerator(atPath: root) else { continue }
            for case let rel as String in walker {
                let ext = (rel as NSString).pathExtension.lowercased()
                guard ["heic", "jpg", "jpeg", "png", "tif", "tiff"].contains(ext) else { continue }
                found.append(URL(fileURLWithPath: root).appendingPathComponent(rel))
                if found.count >= limit { return found }
            }
        }
        return found
    }

    /// A simple scene: soft background, a head-and-shoulders shape, a hand, picture frames, noise.
    private static func drawnScene() -> CIImage? {
        let w = 640, h = 480
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 0.78, green: 0.76, blue: 0.72, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(CGColor(red: 0.35, green: 0.33, blue: 0.3, alpha: 1))
        for x in [40, 180] { ctx.fill(CGRect(x: x, y: 250, width: 90, height: 120)) }
        ctx.setFillColor(CGColor(red: 0.55, green: 0.55, blue: 0.56, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: 180, y: -120, width: 320, height: 260))
        ctx.setFillColor(CGColor(red: 0.85, green: 0.68, blue: 0.58, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: 270, y: 150, width: 130, height: 170))
        ctx.setFillColor(CGColor(red: 0.2, green: 0.15, blue: 0.12, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: 265, y: 250, width: 140, height: 80))
        ctx.setFillColor(CGColor(red: 0.86, green: 0.7, blue: 0.6, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: 470, y: 160, width: 80, height: 90))
        for i in 0..<4 { ctx.fill(CGRect(x: 478 + i * 18, y: 240, width: 12, height: 70 - abs(i - 1) * 10)) }
        var seed: UInt64 = 7
        for _ in 0..<6000 {
            seed = seed &* 6364136223846793005 &+ 1
            let x = Int(seed >> 33) % w
            seed = seed &* 6364136223846793005 &+ 1
            let y = Int(seed >> 33) % h
            ctx.setFillColor(CGColor(gray: Double((seed >> 20) % 100) / 100, alpha: 0.12))
            ctx.fill(CGRect(x: x, y: y, width: 1, height: 1))
        }
        return ctx.makeImage().map { CIImage(cgImage: $0) }
    }

    @MainActor
    private static func printImage(_ name: String, input: CIImage, output: CGImage, renderer: XRayRenderer) {
        let ci = CIContext()
        guard let inCG = ci.createCGImage(input, from: input.extent) else { return }
        let w = output.width, h = output.height
        guard let ctx = CGContext(data: nil, width: w * 2 + 8, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.draw(inCG, in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(output, in: CGRect(x: w + 8, y: 0, width: w, height: h))
        guard let both = ctx.makeImage(),
              let jpeg = NSBitmapImageRep(cgImage: both).representation(using: .jpeg, properties: [.compressionFactor: 0.75])
        else { return }
        let dir = URL(fileURLWithPath: "/tmp/gesture-studio-snapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? jpeg.write(to: dir.appendingPathComponent("scanner-\(name).jpg"))
        let b64 = jpeg.base64EncodedString()
        print("SNAPSHOT-BEGIN \(name)")
        var i = b64.startIndex
        while i < b64.endIndex {
            let j = b64.index(i, offsetBy: 120, limitedBy: b64.endIndex) ?? b64.endIndex
            print("SNAP[\(name)]:" + b64[i..<j])
            i = j
        }
        print("SNAPSHOT-END \(name)")
    }
}
