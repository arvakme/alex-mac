import AppKit
import ScreenCaptureKit
import Vision
import AlexCore

/// A word recognised in a screenshot, with the marked window image the hover model judges it from.
struct ScreenCandidate: Sendable {
    let hit: HoverHit
    /// JPEG of the window under the cursor, at most 1280 px on its long side, with the cursor circled in red.
    let image: Data
}

@MainActor enum ScreenAccess {
    static var granted: Bool { CGPreflightScreenCaptureAccess() }
    /// Asks once through the system prompt; after a refusal the prompt no longer appears, so Settings opens instead.
    static func request() {
        guard !CGRequestScreenCaptureAccess(),
              let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else { return }
        NSWorkspace.shared.open(url)
    }
}

/// Used only when Accessibility cannot read the text under the cursor. Nothing leaves this Mac unless
/// on-device recognition finds a word right under the cursor; the screenshot is never written to disk.
actor ScreenText {
    static let shared = ScreenText()

    func read(at point: CGPoint, top: CGFloat, target: Language) async -> ScreenCandidate? {
        guard !Task.isCancelled, CGPreflightScreenCaptureAccess() else { return nil }
        let ax = CGPoint(x: point.x, y: top - point.y)
        guard let (id, frame) = windowUnder(ax),
              let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
              !Task.isCancelled, let window = content.windows.first(where: { $0.windowID == id }) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = CGFloat(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        config.width = Int(frame.width * scale)
        config.height = Int(frame.height * scale)
        config.showsCursor = false
        guard let shot = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
              !Task.isCancelled else { return nil }
        let cursor = CGPoint(x: (ax.x - frame.minX) * scale, y: (ax.y - frame.minY) * scale)
        guard let (word, line, box) = recognise(shot, around: cursor, scale: scale),
              !Task.isCancelled, HoverWord.eligible(word, target: target),
              let image = marked(shot, cursor: cursor) else { return nil }
        // Pixel box in the window, top-left origin → AppKit screen coordinates.
        let rect = CGRect(x: frame.minX + box.minX / scale, y: top - (frame.minY + box.maxY / scale),
                          width: box.width / scale, height: box.height / scale)
        return ScreenCandidate(hit: HoverHit(word: word, context: line == word ? nil : line, rect: rect, source: .screen), image: image)
    }

    /// The front-most normal window under the cursor that is not Alex's own, in AX (top-left) coordinates.
    private func windowUnder(_ ax: CGPoint) -> (CGWindowID, CGRect)? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for info in list {
            guard info[kCGWindowLayer as String] as? Int == 0,
                  info[kCGWindowOwnerPID as String] as? pid_t != getpid(),
                  let bounds = info[kCGWindowBounds as String] as! CFDictionary?,
                  let frame = CGRect(dictionaryRepresentation: bounds), frame.contains(ax),
                  let id = info[kCGWindowNumber as String] as? CGWindowID else { continue }
            return (id, frame)
        }
        return nil
    }

    /// On-device recognition of a strip around the cursor; returns the word under it, its line and its pixel box.
    private func recognise(_ image: CGImage, around cursor: CGPoint, scale: CGFloat) -> (String, String, CGRect)? {
        let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let strip = CGRect(x: cursor.x - 360 * scale, y: cursor.y - 60 * scale, width: 720 * scale, height: 120 * scale)
            .intersection(full).integral
        guard !strip.isEmpty, let crop = image.cropping(to: strip) else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = true
        guard (try? VNImageRequestHandler(cgImage: crop).perform([request])) != nil else { return nil }
        // Vision boxes are normalised with a bottom-left origin.
        let local = CGPoint(x: (cursor.x - strip.minX) / strip.width, y: 1 - (cursor.y - strip.minY) / strip.height)
        let slack = 3 * scale / strip.width
        for observation in request.results ?? [] {
            guard observation.boundingBox.insetBy(dx: -slack, dy: -slack).contains(local),
                  let candidate = observation.topCandidates(1).first else { continue }
            // Vision boxes whole space-separated tokens, so the cursor's share of the token's width picks the character.
            let line = candidate.string
            var index = line.startIndex
            while index < line.endIndex {
                guard !line[index].isWhitespace else { index = line.index(after: index); continue }
                let end = line[index...].firstIndex(where: \.isWhitespace) ?? line.endIndex
                let token = index..<end
                index = end
                guard let box = try? candidate.boundingBox(for: token)?.boundingBox,
                      box.insetBy(dx: -slack, dy: -slack).contains(local) else { continue }
                let units = NSRange(token, in: line)
                let share = min(max((local.x - box.minX) / max(box.width, .ulpOfOne), 0), 0.999)
                guard let found = HoverWord.word(at: units.location + Int(share * CGFloat(units.length)), in: line) else { return nil }
                let from = CGFloat(found.range.location - units.location) / CGFloat(units.length)
                let to = CGFloat(NSMaxRange(found.range) - units.location) / CGFloat(units.length)
                let pixel = CGRect(x: strip.minX + (box.minX + from * box.width) * strip.width,
                                   y: strip.minY + (1 - box.maxY) * strip.height,
                                   width: (to - from) * box.width * strip.width, height: box.height * strip.height)
                return (found.word, line.trimmingCharacters(in: .whitespaces), pixel)
            }
            return nil
        }
        return nil
    }

    private func marked(_ image: CGImage, cursor: CGPoint) -> Data? {
        let ratio = min(1, 1280 / CGFloat(max(image.width, image.height)))
        let size = CGSize(width: CGFloat(image.width) * ratio, height: CGFloat(image.height) * ratio)
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(origin: .zero, size: size))
        let center = CGPoint(x: cursor.x * ratio, y: size.height - cursor.y * ratio)
        context.setStrokeColor(CGColor(red: 1, green: 0.1, blue: 0.1, alpha: 1))
        context.setLineWidth(3)
        context.strokeEllipse(in: CGRect(x: center.x - 14, y: center.y - 14, width: 28, height: 28))
        guard let output = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: output).representation(using: .jpeg, properties: [.compressionFactor: 0.75])
    }
}
