import AppKit
import ApplicationServices
import AlexCore

/// The word under a resting cursor, with the sentence it was read from and where it sits on screen.
struct HoverHit: Sendable, Equatable {
    enum Source: Sendable { case text, screen }
    let word: String
    /// Read from the screen, never generated: the AX sentence, or the line recognised in a screenshot.
    let context: String?
    /// AppKit screen coordinates (bottom-left origin) of the word, or of its line when only that is known.
    let rect: CGRect
    let source: Source
}

/// `skip`: the text there was readable but holds nothing to look up. `unreadable`: no text could be read at all.
enum HoverRead: Sendable { case word(HoverHit), skip, unreadable }

/// Reads hovered text through Accessibility: plain text ranges first, then the text markers web views expose.
actor HoverText {
    static let shared = HoverText()
    private var awakened: Set<pid_t> = []
    /// Set only when the text under the cursor was located for certain: a word box, or a text line, that holds
    /// the cursor. Chromium answers position queries with index 0 and page-sized boxes, which proves nothing.
    private var readable = false

    /// `point` is in AppKit screen coordinates; `top` is the primary screen's height for the flip to AX coordinates.
    func read(at point: CGPoint, top: CGFloat, target: Language) -> HoverRead {
        guard AXIsProcessTrusted() else { return .unreadable }
        readable = false
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.3)
        let ax = CGPoint(x: point.x, y: top - point.y)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(ax.x), Float(ax.y), &hit) == .success, let hit else { return .unreadable }
        var pid: pid_t = 0
        AXUIElementGetPid(hit, &pid)
        guard pid != getpid() else { return .skip }
        awaken(pid)
        var element: AXUIElement? = hit
        for _ in 0..<3 {
            guard let current = element else { break }
            AXUIElementSetMessagingTimeout(current, 0.3)
            if let found = rangeWord(current, at: ax, top: top) ?? markerWord(current, at: ax, top: top) {
                return HoverWord.eligible(found.word, target: target) ? .word(found) : .skip
            }
            element = attribute(current, kAXParentAttribute).map { $0 as! AXUIElement }
        }
        return readable ? .skip : .unreadable
    }

    /// Chromium and Electron build their accessibility tree only when asked; this asks once per process.
    private func awaken(_ pid: pid_t) {
        guard !awakened.contains(pid) else { return }
        awakened.insert(pid)
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    private func rangeWord(_ element: AXUIElement, at ax: CGPoint, top: CGFloat) -> HoverHit? {
        var point = ax
        guard let position = AXValueCreate(.cgPoint, &point),
              let raw = parameter(element, kAXRangeForPositionParameterizedAttribute, position), let hitRange = range(raw) else { return nil }
        guard let count = (attribute(element, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue,
              hitRange.location < count else { return nil }
        if let box = bounds(element, NSRange(location: hitRange.location, length: 1)), box.width < 200,
           box.insetBy(dx: -2, dy: -2).contains(ax) { readable = true }
        let start = max(0, hitRange.location - 600)
        let end = min(count, hitRange.location + 600)
        guard let text = string(element, NSRange(location: start, length: end - start)),
              let found = HoverWord.word(at: hitRange.location - start, in: text) else { return nil }
        let global = NSRange(location: found.range.location + start, length: found.range.length)
        guard let box = bounds(element, global), box.insetBy(dx: -2, dy: -2).contains(ax) else { return nil }
        var context = SelectionContext.sentence(in: text, selected: found.word, range: found.range)
        // A sentence cut off at the edge of this bounded read is not trusted as context.
        if let sentence = context, (start > 0 && text.hasPrefix(sentence)) || (end < count && text.hasSuffix(sentence)) { context = nil }
        return HoverHit(word: found.word, context: context, rect: flip(box, top: top), source: .text)
    }

    private func markerWord(_ element: AXUIElement, at ax: CGPoint, top: CGFloat) -> HoverHit? {
        var point = ax
        guard let position = AXValueCreate(.cgPoint, &point),
              let marker = parameter(element, "AXTextMarkerForPosition", position) else { return nil }
        guard let line = parameter(element, "AXLineTextMarkerRangeForTextMarker", marker),
              let lineBox = markerBounds(element, line), lineBox.height < 80, lineBox.insetBy(dx: -1, dy: -1).contains(ax) else { return nil }
        readable = true
        guard let lineText = parameter(element, "AXStringForTextMarkerRange", line) as? String,
              let lineStart = parameter(element, "AXStartTextMarkerForTextMarkerRange", line),
              let prefix = parameter(element, "AXTextMarkerRangeForUnorderedTextMarkers", [lineStart, marker] as CFArray),
              let before = parameter(element, "AXStringForTextMarkerRange", prefix) as? String,
              let found = HoverWord.word(at: (before as NSString).length, in: lineText) else { return nil }
        var rect = lineBox
        // The word's own box, when the view offers word ranges; otherwise the bubble sits under the line.
        for name in ["AXLeftWordTextMarkerRangeForTextMarker", "AXRightWordTextMarkerRangeForTextMarker"] {
            if let word = parameter(element, name, marker), let box = markerBounds(element, word),
               (parameter(element, "AXStringForTextMarkerRange", word) as? String)?.trimmingCharacters(in: .whitespaces) == found.word,
               box.insetBy(dx: -2, dy: -2).contains(ax) { rect = box; break }
        }
        var context: String?
        if let sentence = parameter(element, "AXSentenceTextMarkerRangeForTextMarker", marker),
           let text = (parameter(element, "AXStringForTextMarkerRange", sentence) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           text.contains(found.word), text != found.word { context = text }
        return HoverHit(word: found.word, context: context, rect: flip(rect, top: top), source: .text)
    }

    private func flip(_ rect: CGRect, top: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
    }
    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success ? result : nil
    }
    private func parameter(_ element: AXUIElement, _ name: String, _ value: CFTypeRef) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyParameterizedAttributeValue(element, name as CFString, value, &result) == .success ? result : nil
    }
    private func range(_ raw: CFTypeRef) -> NSRange? {
        guard CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(raw as! AXValue, .cfRange, &range), range.location >= 0 else { return nil }
        return NSRange(location: range.location, length: range.length)
    }
    private func string(_ element: AXUIElement, _ range: NSRange) -> String? {
        var value = CFRange(location: range.location, length: range.length)
        guard let raw = AXValueCreate(.cfRange, &value) else { return nil }
        return parameter(element, kAXStringForRangeParameterizedAttribute, raw) as? String
    }
    private func bounds(_ element: AXUIElement, _ range: NSRange) -> CGRect? {
        var value = CFRange(location: range.location, length: range.length)
        guard let raw = AXValueCreate(.cfRange, &value) else { return nil }
        return rect(parameter(element, kAXBoundsForRangeParameterizedAttribute, raw))
    }
    private func markerBounds(_ element: AXUIElement, _ range: CFTypeRef) -> CGRect? {
        rect(parameter(element, "AXBoundsForTextMarkerRange", range))
    }
    private func rect(_ raw: CFTypeRef?) -> CGRect? {
        guard let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(raw as! AXValue, .cgRect, &rect), rect.width > 0, rect.height > 0 else { return nil }
        return rect
    }
}
