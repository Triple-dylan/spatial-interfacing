import AppKit
import QuartzCore

/// The throw animation, drawn in clear, click-through windows over every screen:
/// the grabbed window lifts into a glowing card, follows your fist, streaks off
/// the screen with a comet trail, and lands on the wall with shockwave rings as it
/// unfolds to full size. The real window is moved once the card lands.
@MainActor
public final class WallAnimator {
    private var overlays: [CGDirectDisplayID: (window: NSWindow, root: CALayer)] = [:]
    private var card: CALayer?
    private var trail: CAEmitterLayer?
    private var grabCenter: CGPoint = .zero
    private var grabScreen: NSScreen?
    private var grabFrame: CGRect = .zero

    private let glow = NSColor(red: 0.45, green: 0.9, blue: 1.0, alpha: 1)

    public init() {}

    /// Runs `work` on the main thread after `seconds` (when an animation has finished).
    private func after(_ seconds: Double, _ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated { work() } }
    }

    public var isHolding: Bool { card != nil }

    // MARK: overlays

    private func overlay(for screen: NSScreen) -> CALayer {
        let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        if let o = overlays[id], o.window.frame == screen.frame { return o.root }
        overlays[id]?.window.orderOut(nil)
        let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.level = .screenSaver
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        w.isReleasedWhenClosed = false
        let v = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        v.wantsLayer = true
        let root = CALayer()
        root.frame = v.bounds
        v.layer = root
        w.contentView = v
        w.setFrame(screen.frame, display: false)
        w.orderFrontRegardless()
        overlays[id] = (w, root)
        return root
    }

    private static func screen(containing p: CGPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(p) } ?? NSScreen.main
    }

    /// Cocoa global → a screen's overlay coordinates.
    private static func local(_ p: CGPoint, on s: NSScreen) -> CGPoint {
        CGPoint(x: p.x - s.frame.minX, y: p.y - s.frame.minY)
    }

    private static func cocoa(_ r: WallGeometry.Rect) -> CGRect {
        CGRect(x: r.x, y: r.y, width: r.w, height: r.h)
    }

    // MARK: pieces

    private func makeCard(size: CGSize, icon: NSImage?, title: String) -> CALayer {
        let c = CALayer()
        c.bounds = CGRect(origin: .zero, size: size)
        c.cornerRadius = 22
        c.backgroundColor = NSColor(red: 0.03, green: 0.07, blue: 0.13, alpha: 0.9).cgColor
        c.borderColor = glow.withAlphaComponent(0.95).cgColor
        c.borderWidth = 2.5
        c.shadowColor = glow.cgColor
        c.shadowOpacity = 0.95
        c.shadowRadius = 34
        c.shadowOffset = .zero
        let sheen = CAGradientLayer()
        sheen.frame = c.bounds
        sheen.cornerRadius = 22
        sheen.colors = [glow.withAlphaComponent(0.28).cgColor, NSColor.clear.cgColor, glow.withAlphaComponent(0.12).cgColor]
        sheen.startPoint = CGPoint(x: 0, y: 1)
        sheen.endPoint = CGPoint(x: 1, y: 0)
        c.addSublayer(sheen)
        let side = min(160, min(size.width, size.height) * 0.3)
        if let icon {
            let i = CALayer()
            i.contents = icon
            i.contentsGravity = .resizeAspect
            i.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            i.position = CGPoint(x: size.width / 2, y: size.height / 2 + side * 0.2)
            c.addSublayer(i)
        }
        let t = CATextLayer()
        t.string = title
        t.fontSize = max(14, min(30, side * 0.2))
        t.foregroundColor = NSColor.white.cgColor
        t.alignmentMode = .center
        t.contentsScale = 2
        t.bounds = CGRect(x: 0, y: 0, width: size.width - 20, height: t.fontSize * 1.4)
        t.position = CGPoint(x: size.width / 2, y: size.height / 2 - side * 0.55)
        c.addSublayer(t)
        return c
    }

    private static let dot: CGImage? = {
        let n = 32
        guard let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                           colors: [CGColor(red: 1, green: 1, blue: 1, alpha: 1), CGColor(red: 1, green: 1, blue: 1, alpha: 0)] as CFArray,
                           locations: [0, 1])!
        ctx.drawRadialGradient(g, startCenter: CGPoint(x: 16, y: 16), startRadius: 0, endCenter: CGPoint(x: 16, y: 16), endRadius: 16, options: [])
        return ctx.makeImage()
    }()

    private func makeTrail(at p: CGPoint, size: CGSize) -> CAEmitterLayer {
        let e = CAEmitterLayer()
        e.emitterPosition = p
        e.emitterShape = .circle
        e.emitterMode = .outline
        e.emitterSize = CGSize(width: size.width * 0.35, height: size.height * 0.35)
        e.renderMode = .additive
        let cell = CAEmitterCell()
        cell.contents = Self.dot
        cell.birthRate = 900
        cell.lifetime = 0.7
        cell.lifetimeRange = 0.25
        cell.velocity = 30
        cell.velocityRange = 40
        cell.emissionRange = .pi * 2
        cell.scale = 0.5
        cell.scaleRange = 0.3
        cell.scaleSpeed = -0.6
        cell.alphaSpeed = -1.5
        cell.color = glow.cgColor
        e.emitterCells = [cell]
        return e
    }

    private func shockwave(on root: CALayer, at p: CGPoint, radius: CGFloat, delay: CFTimeInterval) {
        let ring = CAShapeLayer()
        ring.path = CGPath(ellipseIn: CGRect(x: -radius, y: -radius, width: 2 * radius, height: 2 * radius), transform: nil)
        ring.position = p
        ring.fillColor = nil
        ring.strokeColor = glow.cgColor
        ring.lineWidth = 16
        ring.shadowColor = glow.cgColor
        ring.shadowOpacity = 1
        ring.shadowRadius = 18
        ring.opacity = 0
        root.addSublayer(ring)
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 0.04
        grow.toValue = 1.0
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0.0, 1.0, 0.0]
        fade.keyTimes = [0, 0.15, 1]
        let thin = CABasicAnimation(keyPath: "lineWidth")
        thin.fromValue = 22
        thin.toValue = 1
        let g = CAAnimationGroup()
        g.animations = [grow, fade, thin]
        g.duration = 0.85
        g.beginTime = CACurrentMediaTime() + delay
        g.timingFunction = CAMediaTimingFunction(name: .easeOut)
        g.fillMode = .backwards
        ring.add(g, forKey: "wave")
        after(delay + 0.9) { ring.removeFromSuperlayer() }
    }

    private func flash(on root: CALayer) {
        let f = CALayer()
        f.frame = root.bounds
        f.backgroundColor = glow.withAlphaComponent(0.35).cgColor
        f.opacity = 0
        root.addSublayer(f)
        let a = CAKeyframeAnimation(keyPath: "opacity")
        a.values = [0, 1, 0]
        a.keyTimes = [0, 0.2, 1]
        a.duration = 0.45
        f.add(a, forKey: "flash")
        after(0.5) { f.removeFromSuperlayer() }
    }

    private static func perspective(_ t: CATransform3D) -> CATransform3D {
        var p = CATransform3DIdentity
        p.m34 = -1.0 / 900
        return CATransform3DConcat(t, p)
    }

    // MARK: cursor ring

    private var ring: CAShapeLayer?
    private var ringScreen: NSScreen?
    /// Control mode's cursor color.
    public static let controlColor = NSColor(red: 1.0, green: 0.55, blue: 0.15, alpha: 1)

    /// An orange ring around the Mac's cursor while your hand drives it (filled
    /// while pressing). `p` is in cursor coordinates (top-left origin).
    public func showCursorRing(at p: CGPoint, pressed: Bool, primaryHeight: Double) {
        let cocoa = CGPoint(x: p.x, y: CGFloat(primaryHeight) - p.y)
        guard let s = Self.screen(containing: cocoa) else { return }
        let root = overlay(for: s)
        if ring == nil || ringScreen != s {
            ring?.removeFromSuperlayer()
            let r = CAShapeLayer()
            r.path = CGPath(ellipseIn: CGRect(x: -22, y: -22, width: 44, height: 44), transform: nil)
            r.lineWidth = 4
            r.strokeColor = Self.controlColor.cgColor
            r.shadowColor = Self.controlColor.cgColor
            r.shadowOpacity = 0.9
            r.shadowRadius = 8
            r.shadowOffset = .zero
            root.addSublayer(r)
            ring = r
            ringScreen = s
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring?.position = Self.local(cocoa, on: s)
        ring?.fillColor = pressed ? Self.controlColor.withAlphaComponent(0.45).cgColor : NSColor.clear.cgColor
        ring?.transform = CATransform3DMakeScale(pressed ? 0.8 : 1, pressed ? 0.8 : 1, 1)
        CATransaction.commit()
    }

    public func hideCursorRing() {
        ring?.removeFromSuperlayer()
        ring = nil
        ringScreen = nil
    }

    // MARK: calibration target

    private var calTarget: CALayer?
    private var calRing: CAShapeLayer?
    private var calLabel: CATextLayer?
    private var calScreen: NSScreen?

    /// A glowing target to point at, with a ring that fills while you hold still.
    /// `p` is in cursor coordinates (top-left origin).
    public func showCalibrationTarget(at p: CGPoint, step: Int, progress: Double, primaryHeight: Double) {
        let cocoa = CGPoint(x: p.x, y: CGFloat(primaryHeight) - p.y)
        guard let s = Self.screen(containing: cocoa) else { return }
        let root = overlay(for: s)
        if calTarget == nil || calScreen != s {
            hideCalibrationTarget()
            let g = CALayer()
            let dot = CAShapeLayer()
            dot.path = CGPath(ellipseIn: CGRect(x: -9, y: -9, width: 18, height: 18), transform: nil)
            dot.fillColor = Self.controlColor.cgColor
            dot.shadowColor = Self.controlColor.cgColor
            dot.shadowOpacity = 1
            dot.shadowRadius = 12
            dot.shadowOffset = .zero
            let track = CAShapeLayer()
            track.path = CGPath(ellipseIn: CGRect(x: -34, y: -34, width: 68, height: 68), transform: nil)
            track.fillColor = NSColor.black.withAlphaComponent(0.35).cgColor
            track.strokeColor = NSColor.white.withAlphaComponent(0.35).cgColor
            track.lineWidth = 5
            let ring = CAShapeLayer()
            let path = CGMutablePath()
            path.addArc(center: .zero, radius: 34, startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
            ring.path = path
            ring.fillColor = nil
            ring.strokeColor = Self.controlColor.cgColor
            ring.lineWidth = 5
            ring.lineCap = .round
            ring.strokeEnd = 0
            let label = CATextLayer()
            label.fontSize = 15
            label.foregroundColor = NSColor.white.cgColor
            label.alignmentMode = .center
            label.contentsScale = s.backingScaleFactor
            label.frame = CGRect(x: -140, y: -70, width: 280, height: 22)
            label.shadowOpacity = 0.9
            label.shadowRadius = 3
            label.shadowOffset = .zero
            g.addSublayer(track)
            g.addSublayer(ring)
            g.addSublayer(dot)
            g.addSublayer(label)
            root.addSublayer(g)
            calTarget = g
            calRing = ring
            calLabel = label
            calScreen = s
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let local = Self.local(cocoa, on: s)
        calTarget?.position = local
        calRing?.strokeEnd = CGFloat(progress)
        // Keep the words inside the screen.
        let below = local.y > s.frame.height / 2
        calLabel?.frame = CGRect(x: local.x < s.frame.width / 2 ? -20 : -260, y: below ? -70 : 48, width: 280, height: 22)
        calLabel?.alignmentMode = local.x < s.frame.width / 2 ? .left : .right
        calLabel?.string = "Point here and hold still (\(step + 1) of 4)"
        CATransaction.commit()
    }

    public func hideCalibrationTarget() {
        calTarget?.removeFromSuperlayer()
        calTarget = nil
        calRing = nil
        calLabel = nil
        calScreen = nil
    }

    // MARK: moves

    /// Pick the window up: a glowing card lifts off it.
    public func lift(_ g: GrabbedWindow, primaryHeight: Double) {
        drop(animated: false)
        let r = WallGeometry.Rect(x: g.frame.x, y: primaryHeight - (g.frame.y + g.frame.h), w: g.frame.w, h: g.frame.h)
        let frame = Self.cocoa(r)
        let center = CGPoint(x: frame.midX, y: frame.midY)
        guard let s = Self.screen(containing: center) else { return }
        let root = overlay(for: s)
        let c = makeCard(size: frame.size, icon: g.icon, title: g.name)
        c.position = Self.local(center, on: s)
        root.addSublayer(c)
        let lift = CASpringAnimation(keyPath: "transform.scale")
        lift.fromValue = 1.0
        lift.toValue = 0.86
        lift.damping = 14
        lift.initialVelocity = 4
        lift.duration = lift.settlingDuration
        c.transform = CATransform3DMakeScale(0.86, 0.86, 1)
        c.add(lift, forKey: "lift")
        let appear = CABasicAnimation(keyPath: "opacity")
        appear.fromValue = 0
        appear.toValue = 1
        appear.duration = 0.18
        c.add(appear, forKey: "appear")
        card = c
        grabCenter = center
        grabScreen = s
        grabFrame = frame
    }

    /// Card follows the fist: `delta` is how far the fist moved, 0…1 of the picture.
    public func follow(delta: Vec2) {
        guard let c = card, let s = grabScreen else { return }
        let p = CGPoint(x: grabCenter.x + CGFloat(delta.x) * s.frame.width * 0.9,
                        y: grabCenter.y - CGFloat(delta.y) * s.frame.height * 0.9)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        c.position = Self.local(p, on: s)
        CATransaction.commit()
    }

    /// Fist opened without a throw: the card settles back onto the window and fades.
    public func drop(animated: Bool = true) {
        guard let c = card else { return }
        card = nil
        guard animated, let s = grabScreen else { c.removeFromSuperlayer(); return }
        let home = Self.local(CGPoint(x: grabFrame.midX, y: grabFrame.midY), on: s)
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.28)
        c.position = home
        c.transform = CATransform3DIdentity
        c.opacity = 0
        CATransaction.commit()
        after(0.3) { c.removeFromSuperlayer() }
    }

    /// Where a card leaves one screen toward another (and enters the other).
    private static func edgePoint(of s: NSScreen, toward dir: CGVector, margin: CGFloat) -> CGPoint {
        let f = s.frame
        let len = max(0.001, hypot(dir.dx, dir.dy))
        let d = CGVector(dx: dir.dx / len, dy: dir.dy / len)
        let c = CGPoint(x: f.midX, y: f.midY)
        let tx = d.dx == 0 ? CGFloat.infinity : (f.width / 2 + margin) / abs(d.dx)
        let ty = d.dy == 0 ? CGFloat.infinity : (f.height / 2 + margin) / abs(d.dy)
        let t = min(tx, ty)
        return CGPoint(x: c.x + d.dx * t, y: c.y + d.dy * t)
    }

    /// Throw: the card streaks off toward the wall and lands there with shockwaves,
    /// unfolding to fill it. `landed` runs when it lands (move the real window then).
    public func throwCard(toWall wall: WallGeometry.Rect, landed: @escaping @MainActor () -> Void) {
        guard let c = card, let from = grabScreen else { landed(); return }
        card = nil
        let wallFrame = Self.cocoa(wall)
        let wallScreen = Self.screen(containing: CGPoint(x: wallFrame.midX, y: wallFrame.midY)) ?? from
        let dir = CGVector(dx: wallScreen.frame.midX - from.frame.midX, dy: wallScreen.frame.midY - from.frame.midY)
        let away = hypot(dir.dx, dir.dy) < 1 ? CGVector(dx: 0, dy: 1) : dir
        let start = c.presentation()?.position ?? c.position
        let exitGlobal = Self.edgePoint(of: from, toward: away, margin: max(c.bounds.width, c.bounds.height) * 0.3)
        let exit = Self.local(exitGlobal, on: from)
        let root = c.superlayer

        // Comet trail that follows the card out.
        let trail = makeTrail(at: start, size: c.bounds.size)
        root?.insertSublayer(trail, below: c)
        let trailMove = CABasicAnimation(keyPath: "emitterPosition")
        trailMove.fromValue = NSValue(point: start)
        trailMove.toValue = NSValue(point: exit)
        trailMove.duration = 0.34
        trailMove.timingFunction = CAMediaTimingFunction(name: .easeIn)
        trail.emitterPosition = exit
        trail.add(trailMove, forKey: "move")

        let icon = c.sublayers?.compactMap { $0.contents as? NSImage }.first
        let title = (c.sublayers?.compactMap { $0 as? CATextLayer }.first?.string as? String) ?? ""
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.34)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeIn))
        c.position = exit
        c.transform = CATransform3DRotate(CATransform3DMakeScale(0.45, 0.45, 1), .pi / 20, 0, 0, 1)
        CATransaction.commit()
        after(0.34) { [weak self] in
            c.removeFromSuperlayer()
            trail.birthRate = 0
            self?.after(0.8) { trail.removeFromSuperlayer() }
            guard let self else { landed(); return }
            self.arrive(on: wallScreen, fill: wallFrame, from: from, landed: landed, icon: icon, title: title)
        }
    }

    private func arrive(on s: NSScreen, fill: CGRect, from: NSScreen, landed: @escaping @MainActor () -> Void,
                        icon: NSImage?, title: String) {
        let root = overlay(for: s)
        let back = CGVector(dx: from.frame.midX - s.frame.midX, dy: from.frame.midY - s.frame.midY)
        let entryDir = hypot(back.dx, back.dy) < 1 ? CGVector(dx: 0, dy: -1) : back
        let entry = Self.local(Self.edgePoint(of: s, toward: entryDir, margin: 40), on: s)
        let target = Self.local(CGPoint(x: fill.midX, y: fill.midY), on: s)
        let c = makeCard(size: fill.size, icon: icon, title: title)
        c.position = entry
        c.transform = Self.perspective(CATransform3DRotate(CATransform3DMakeScale(0.16, 0.16, 1), .pi * 0.42, 1, 0, 0))
        root.addSublayer(c)

        let trail = makeTrail(at: entry, size: CGSize(width: fill.width * 0.16, height: fill.height * 0.16))
        root.insertSublayer(trail, below: c)
        let tm = CABasicAnimation(keyPath: "emitterPosition")
        tm.fromValue = NSValue(point: entry)
        tm.toValue = NSValue(point: target)
        tm.duration = 0.3
        trail.emitterPosition = target
        trail.add(tm, forKey: "move")

        // Fly in…
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.3)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        c.position = target
        c.transform = Self.perspective(CATransform3DRotate(CATransform3DMakeScale(0.3, 0.3, 1), .pi * 0.2, 1, 0, 0))
        CATransaction.commit()
        after(0.3) { [weak self] in
            guard let self else { landed(); return }
            trail.birthRate = 0
            self.after(0.8) { trail.removeFromSuperlayer() }
            // …land with shockwaves, and unfold to fill the wall.
            let radius = hypot(s.frame.width, s.frame.height) / 2
            self.flash(on: root)
            for i in 0..<3 { self.shockwave(on: root, at: target, radius: radius, delay: Double(i) * 0.1) }
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.55)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.2, 1.3, 0.4, 1))
            c.transform = CATransform3DIdentity
            CATransaction.commit()
            self.after(0.55) {
                landed()
                // Reveal the real window underneath.
                self.after(0.15) {
                    CATransaction.begin()
                    CATransaction.setAnimationDuration(0.45)
                    c.opacity = 0
                    CATransaction.commit()
                    self.after(0.5) { c.removeFromSuperlayer() }
                }
            }
        }
    }

    /// Pull back: the wall's card shrinks and streaks back to the main screen, then
    /// lands where the window came from. `landed` runs when it lands.
    public func pullBack(_ g: GrabbedWindow, from wall: WallGeometry.Rect, to home: WallGeometry.Rect,
                         primaryHeight: Double, landed: @escaping @MainActor () -> Void) {
        let wallFrame = Self.cocoa(wall)
        let homeFrame = CGRect(x: home.x, y: primaryHeight - (home.y + home.h), width: home.w, height: home.h)
        guard let ws = Self.screen(containing: CGPoint(x: wallFrame.midX, y: wallFrame.midY)),
              let hs = Self.screen(containing: CGPoint(x: homeFrame.midX, y: homeFrame.midY)) else { landed(); return }
        let wroot = overlay(for: ws)
        let c = makeCard(size: wallFrame.size, icon: g.icon, title: g.name)
        c.position = Self.local(CGPoint(x: wallFrame.midX, y: wallFrame.midY), on: ws)
        wroot.addSublayer(c)
        let dir = CGVector(dx: hs.frame.midX - ws.frame.midX, dy: hs.frame.midY - ws.frame.midY)
        let exit = Self.local(Self.edgePoint(of: ws, toward: hypot(dir.dx, dir.dy) < 1 ? CGVector(dx: 0, dy: -1) : dir, margin: 60), on: ws)
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.38)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeIn))
        c.position = exit
        c.transform = CATransform3DMakeScale(0.2, 0.2, 1)
        c.opacity = 0.6
        CATransaction.commit()
        after(0.38) { [weak self] in
            c.removeFromSuperlayer()
            guard let self else { landed(); return }
            let hroot = self.overlay(for: hs)
            let back = CGVector(dx: ws.frame.midX - hs.frame.midX, dy: ws.frame.midY - hs.frame.midY)
            let entry = Self.local(Self.edgePoint(of: hs, toward: hypot(back.dx, back.dy) < 1 ? CGVector(dx: 0, dy: 1) : back, margin: 40), on: hs)
            let target = Self.local(CGPoint(x: homeFrame.midX, y: homeFrame.midY), on: hs)
            let h = self.makeCard(size: homeFrame.size, icon: g.icon, title: g.name)
            h.position = entry
            h.transform = CATransform3DMakeScale(0.25, 0.25, 1)
            hroot.addSublayer(h)
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.42)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.2, 1.25, 0.4, 1))
            h.position = target
            h.transform = CATransform3DIdentity
            CATransaction.commit()
            self.after(0.42) {
                self.shockwave(on: hroot, at: target, radius: max(homeFrame.width, homeFrame.height) * 0.7, delay: 0)
                landed()
                self.after(0.12) {
                    CATransaction.begin()
                    CATransaction.setAnimationDuration(0.4)
                    h.opacity = 0
                    CATransaction.commit()
                    self.after(0.45) { h.removeFromSuperlayer() }
                }
            }
        }
    }
}
