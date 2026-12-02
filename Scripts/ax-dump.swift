#!/usr/bin/env swift
// Dumps a meeting app's accessibility tree — every window's elements with
// their role, labels and on-screen frame — to learn what Teams exposes while
// someone shares without popping out ("Stop viewing", a presenter label,
// the shared-content region). Grey Eminence is sandboxed and can't read
// another app's elements, so this runs from Terminal, which needs the
// Accessibility permission (System Settings → Privacy & Security →
// Accessibility); the first run asks.
//
//   swift scripts/ax-dump.swift                      # Teams, once
//   swift scripts/ax-dump.swift --every 30           # Teams, every 30 s until ^C
//   swift scripts/ax-dump.swift us.zoom.xos          # another app
//
// Output: diagnostics/ax-<bundle>-<HHmmss>.txt in the current directory.

import AppKit
import ApplicationServices

var arguments = Array(CommandLine.arguments.dropFirst())
var every: Double?
if let index = arguments.firstIndex(of: "--every"), index + 1 < arguments.count {
    every = Double(arguments[index + 1])
    arguments.removeSubrange(index...(index + 1))
}
let bundlePrefix = arguments.first ?? "com.microsoft.teams2"
let maxDepth = 60
let maxNodes = 40_000

let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
guard AXIsProcessTrustedWithOptions(prompt) else {
    print("Terminal needs Accessibility: System Settings → Privacy & Security → Accessibility, enable your terminal app, then run this again.")
    exit(1)
}

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

func text(_ element: AXUIElement, _ name: String) -> String? {
    guard let value = attribute(element, name) else { return nil }
    let string: String
    if let s = value as? String { string = s }
    else if let n = value as? NSNumber { string = n.stringValue }
    else { return nil }
    let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    return trimmed.count > 160 ? String(trimmed.prefix(160)) + "…" : trimmed
}

func frame(_ element: AXUIElement) -> String? {
    guard let positionValue = attribute(element, kAXPositionAttribute),
          let sizeValue = attribute(element, kAXSizeAttribute) else { return nil }
    var point = CGPoint.zero, size = CGSize.zero
    // swiftlint:disable:next force_cast
    AXValueGetValue(positionValue as! AXValue, .cgPoint, &point)
    // swiftlint:disable:next force_cast
    AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
    return "[\(Int(point.x)),\(Int(point.y)) \(Int(size.width))×\(Int(size.height))]"
}

func dump(_ element: AXUIElement, depth: Int, into lines: inout [String], count: inout Int) {
    guard depth <= maxDepth, count < maxNodes else { return }
    count += 1
    var parts = [text(element, kAXRoleAttribute) ?? "?"]
    if let subrole = text(element, kAXSubroleAttribute) { parts.append("(\(subrole))") }
    for (label, name) in [("title", kAXTitleAttribute), ("desc", kAXDescriptionAttribute), ("value", kAXValueAttribute),
                          ("help", kAXHelpAttribute), ("id", "AXIdentifier"), ("roleDesc", kAXRoleDescriptionAttribute)] {
        if let value = text(element, name) { parts.append("\(label)=\"\(value)\"") }
    }
    if let frame = frame(element) { parts.append(frame) }
    lines.append(String(repeating: "  ", count: depth) + parts.joined(separator: " "))
    let children = (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    for child in children { dump(child, depth: depth + 1, into: &lines, count: &count) }
}

func snapshot() {
    let apps = NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier?.hasPrefix(bundlePrefix) == true }
    guard !apps.isEmpty else { print("No running app matches \(bundlePrefix)"); return }
    let stamp = { () -> String in
        let formatter = DateFormatter()
        formatter.dateFormat = "HHmmss"
        return formatter.string(from: Date())
    }()
    var lines: [String] = ["# \(bundlePrefix) at \(Date())"]
    var count = 0
    for app in apps {
        lines.append("## \(app.bundleIdentifier ?? "?") pid \(app.processIdentifier)")
        let root = AXUIElementCreateApplication(app.processIdentifier)
        // Electron/WebView apps build their tree only for assistive clients.
        AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        let windows = (attribute(root, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        for window in windows { dump(window, depth: 0, into: &lines, count: &count) }
    }
    let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("diagnostics")
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appendingPathComponent("ax-\(bundlePrefix)-\(stamp).txt")
    do {
        try lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        print("\(count) element(s) → \(file.path)\(count >= maxNodes ? " (capped)" : "")")
    } catch {
        print("Couldn't write \(file.path): \(error.localizedDescription)")
    }
}

snapshot()
if let every {
    while true {
        Thread.sleep(forTimeInterval: every)
        snapshot()
    }
}
