import AppKit
import ApplicationServices
import Foundation

/// Moves another app's window (say, a browser playing YouTube) onto the projector
/// and back, using the macOS Accessibility API. Needs Spatial Interface to be allowed
/// under System Settings › Privacy & Security › Accessibility.
/// A window picked up by a fist.
public struct GrabbedWindow {
    public var window: AXUIElement
    public var pid: pid_t
    public var name: String
    public var icon: NSImage?
    /// Accessibility frame (top-left origin).
    public var frame: WallGeometry.Rect
}

@MainActor
public final class WindowMover {
    private var lastOtherApp: pid_t?
    private var thrown: (window: AXUIElement, pid: pid_t, home: WallGeometry.Rect)?
    private var observer: NSObjectProtocol?

    public init() {
        let me = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != me {
            lastOtherApp = front.processIdentifier
        }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != me else { return }
            let pid = app.processIdentifier
            MainActor.assumeIsolated { self?.lastOtherApp = pid }
        }
    }

    /// Asks macOS for permission the first time (shows its own dialog).
    public static func hasPermission(prompt: Bool) -> Bool {
        // Same text as kAXTrustedCheckOptionPrompt (that global isn't concurrency-safe in Swift 6).
        return AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": prompt] as CFDictionary)
    }

    private static func screens() -> [(cocoa: WallGeometry.Rect, visible: WallGeometry.Rect)] {
        NSScreen.screens.map {
            (WallGeometry.Rect(x: $0.frame.minX, y: $0.frame.minY, w: $0.frame.width, h: $0.frame.height),
             WallGeometry.Rect(x: $0.visibleFrame.minX, y: $0.visibleFrame.minY, w: $0.visibleFrame.width, h: $0.visibleFrame.height))
        }
    }

    /// The app you were using before Spatial Interface.
    private func targetApp() -> NSRunningApplication? {
        let me = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != me { return front }
        guard let pid = lastOtherApp else { return nil }
        return NSRunningApplication(processIdentifier: pid)
    }

    private static func window(of pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        for attr in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, attr as CFString, &value) == .success, let v = value {
                return (v as! AXUIElement)
            }
        }
        var list: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &list) == .success,
           let windows = list as? [AXUIElement], let first = windows.first {
            return first
        }
        return nil
    }

    private static func frame(of window: AXUIElement) -> WallGeometry.Rect? {
        var pos: CFTypeRef?, size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &pos) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &size) == .success else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(pos as! AXValue, .cgPoint, &p)
        AXValueGetValue(size as! AXValue, .cgSize, &s)
        return WallGeometry.Rect(x: Double(p.x), y: Double(p.y), w: Double(s.width), h: Double(s.height))
    }

    @discardableResult
    private static func move(_ window: AXUIElement, to r: WallGeometry.Rect) -> Bool {
        var p = CGPoint(x: r.x, y: r.y)
        var s = CGSize(width: r.w, height: r.h)
        guard let pv = AXValueCreate(.cgPoint, &p), let sv = AXValueCreate(.cgSize, &s) else { return false }
        // Move first (so the new size fits the new screen), size, then move again
        // because some apps nudge the window while resizing.
        let a = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, pv)
        _ = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sv)
        _ = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, pv)
        return a == .success
    }

    public var primaryHeight: Double { Self.screens().first?.cocoa.h ?? 0 }

    /// The projector screen (Cocoa frame and visible frame), if one is connected.
    public func wallScreen() -> (frame: WallGeometry.Rect, visible: WallGeometry.Rect)? {
        let s = Self.screens()
        guard let i = WallGeometry.wallScreenIndex(s.map(\.cocoa)) else { return nil }
        return (s[i].cocoa, s[i].visible)
    }

    public func mainScreen() -> (frame: WallGeometry.Rect, visible: WallGeometry.Rect)? {
        Self.screens().first.map { ($0.cocoa, $0.visible) }
    }

    private static func grabbed(_ window: AXUIElement, pid: pid_t) -> GrabbedWindow? {
        guard let f = frame(of: window) else { return nil }
        let app = NSRunningApplication(processIdentifier: pid)
        return GrabbedWindow(window: window, pid: pid, name: app?.localizedName ?? "Window", icon: app?.icon, frame: f)
    }

    /// The window you were using before Spatial Interface.
    public func frontWindow() -> GrabbedWindow? {
        guard let app = targetApp(), let w = Self.window(of: app.processIdentifier) else { return nil }
        return Self.grabbed(w, pid: app.processIdentifier)
    }

    /// The topmost ordinary window under a point (Accessibility coordinates).
    public func window(at point: CGPoint) -> GrabbedWindow? {
        let me = ProcessInfo.processInfo.processIdentifier
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for w in info {
            guard let layer = w[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: b), rect.contains(point) else { continue }
            // Match the Accessibility window with the same frame.
            let app = AXUIElementCreateApplication(pid)
            var list: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &list) == .success,
               let windows = list as? [AXUIElement] {
                for aw in windows {
                    if let f = Self.frame(of: aw), abs(f.x - rect.minX) < 6, abs(f.y - rect.minY) < 6,
                       abs(f.w - rect.width) < 6, abs(f.h - rect.height) < 6 {
                        return Self.grabbed(aw, pid: pid)
                    }
                }
            }
            if let aw = Self.window(of: pid) { return Self.grabbed(aw, pid: pid) }
        }
        return nil
    }

    /// Moves a grabbed window onto the projector, filling it. Returns a line to show.
    @discardableResult
    public func send(_ g: GrabbedWindow) -> String {
        guard let wall = wallScreen() else { return "Connect a projector or second screen to throw windows onto the wall" }
        let target = WallGeometry.accessibilityRect(wall.visible, primaryHeight: primaryHeight)
        guard Self.move(g.window, to: target) else { return "\(g.name) wouldn't let its window move" }
        thrown = (g.window, g.pid, g.frame)
        return "Threw \(g.name) onto the wall"
    }

    /// The window on the wall and where it came from, if there is one.
    public func thrownWindow() -> (grabbed: GrabbedWindow, home: WallGeometry.Rect)? {
        guard let t = thrown, let g = Self.grabbed(t.window, pid: t.pid) else { return nil }
        return (g, t.home)
    }

    /// Sends the window you were using onto the projector, filling it. Returns a
    /// short line to show on screen.
    public func throwToWall() -> String {
        let screens = Self.screens()
        guard let wallIndex = WallGeometry.wallScreenIndex(screens.map(\.cocoa)) else {
            return "Connect a projector or second screen to throw windows onto the wall"
        }
        guard Self.hasPermission(prompt: true) else {
            return "Allow Spatial Interface under System Settings › Privacy & Security › Accessibility, then try again"
        }
        guard let app = targetApp(), let window = Self.window(of: app.processIdentifier) else {
            return "Click the window you want to throw (like YouTube), then try again"
        }
        let primaryHeight = screens[0].cocoa.h
        let home = Self.frame(of: window) ?? WallGeometry.accessibilityRect(
            WallGeometry.homeRect(on: screens[0].visible), primaryHeight: primaryHeight)
        let target = WallGeometry.accessibilityRect(screens[wallIndex].visible, primaryHeight: primaryHeight)
        guard Self.move(window, to: target) else {
            return "\(app.localizedName ?? "That app") wouldn't let its window move"
        }
        thrown = (window, app.processIdentifier, home)
        return "Threw \(app.localizedName ?? "the window") onto the wall"
    }

    /// Brings the thrown window back to where it was on your main screen.
    public func bringBack() -> String {
        guard Self.hasPermission(prompt: true) else {
            return "Allow Spatial Interface under System Settings › Privacy & Security › Accessibility, then try again"
        }
        let screens = Self.screens()
        let primaryHeight = screens.first?.cocoa.h ?? 0
        let name: String
        let window: AXUIElement
        let home: WallGeometry.Rect
        if let t = thrown, Self.frame(of: t.window) != nil {
            window = t.window
            home = t.home
            name = NSRunningApplication(processIdentifier: t.pid)?.localizedName ?? "the window"
        } else if let app = targetApp(), let w = Self.window(of: app.processIdentifier), let first = screens.first {
            window = w
            home = WallGeometry.accessibilityRect(WallGeometry.homeRect(on: first.visible), primaryHeight: primaryHeight)
            name = app.localizedName ?? "the window"
        } else {
            return "Nothing on the wall to bring back"
        }
        Self.move(window, to: home)
        thrown = nil
        return "Brought \(name) back"
    }
}
