import AppKit
import SwiftUI
import AlexCore

/// Hover lookup: when the cursor rests on a single word, show its parts of speech and senses under it.
/// Text is read through Accessibility; only when that reads nothing, and the person allowed it, from a screenshot.
@MainActor final class HoverLookup {
    private let model: AppModel
    var onExpand: ((CapturedSelection) -> Void)?
    private var monitors: [Any] = []
    private var dwell: Task<Void, Never>?
    private var work: Task<Void, Never>?
    private var panel: HoverPanel?
    private var card: HoverCard?
    private struct LookupKey: Hashable {
        let word: String
        let context: String?
        let source: HoverHit.Source
        let target: Language
        let endpoint: String
        let model: String
        let hoverModel: String
    }
    private var cache: [LookupKey: (entry: WordEntry, lastUsed: ContinuousClock.Instant)] = [:]
    private var rest = CGPoint(x: -1, y: -1)

    init(model: AppModel) { self.model = model }

    func start() {
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown,
                                             .leftMouseDragged, .scrollWheel, .keyDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }) { monitors.append(local) }
    }
    func stop() {
        monitors.forEach(NSEvent.removeMonitor); monitors = []
        dismiss()
    }

    private func handle(_ event: NSEvent) {
        guard model.configuration.hoverLookup else {
            if dwell != nil || work != nil || card != nil { dismiss() }
            return
        }
        let point = NSEvent.mouseLocation
        guard event.type == .mouseMoved else {
            // Clicking the card's own buttons keeps it; any other click, scroll or key press is the person moving on.
            if event.window == nil || event.window !== panel { dismiss() }
            return
        }
        if let panel, let card {
            let zone = card.hit.rect.insetBy(dx: -4, dy: -4).union(panel.frame.insetBy(dx: -8, dy: -8))
            if zone.contains(point) { return }
            dismiss()
        }
        // Hand tremor is not a new position.
        guard hypot(point.x - rest.x, point.y - rest.y) >= 3 else { return }
        rest = point
        dwell?.cancel(); work?.cancel()
        let delay = model.configuration.hoverDelay
        dwell = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, self?.model.configuration.hoverLookup == true else { return }
            self?.lookUp(at: point)
        }
    }

    private func lookUp(at point: CGPoint) {
        let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
        // blocked: 1 a mouse button is down, 2 no Accessibility permission, 3 no API key, 4 over Alex's own window.
        let blocked = NSEvent.pressedMouseButtons != 0 ? 1 : !SelectionReader.authorized ? 2 : !model.keySaved ? 3
            : NSApp.windows.contains(where: { $0.windowNumber == number && $0.isVisible }) ? 4 : 0
        guard blocked == 0 else { DiagnosticLog.shared.record(.hoverRead, ["blocked": blocked]); return }
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let config = model.configuration
        let target = config.target
        work = Task { [weak self] in
            let started = Date()
            func read(_ result: Int) {
                DiagnosticLog.shared.record(.hoverRead, ["result": result, "milliseconds": Int(Date().timeIntervalSince(started) * 1000)])
            }
            var screenshot: Data?
            let hit: HoverHit
            // result: 0 word read as text, 1 nothing to look up, 2 unreadable and screenshots off,
            // 3 unreadable and no word recognised in the screenshot, 4 word recognised in the screenshot.
            let result = await HoverText.shared.read(at: point, top: top, target: target)
            guard !Task.isCancelled, self?.model.configuration == config else { return }
            switch result {
            case .word(let found): hit = found; read(0)
            case .skip: read(1); return
            case .unreadable:
                guard config.hoverScreen else { read(2); return }
                let candidate = await ScreenText.shared.read(at: point, top: top, target: target)
                guard !Task.isCancelled, self?.model.configuration == config else { return }
                guard let candidate else { read(3); return }
                read(4)
                hit = candidate.hit; screenshot = candidate.image
            }
            guard let self else { return }
            let key = LookupKey(word: hit.word, context: hit.context, source: hit.source, target: target,
                                endpoint: config.endpoint, model: config.wireModel, hoverModel: config.hoverModel)
            if let cached = self.cache[key] {
                self.cache[key]?.lastUsed = .now
                self.show(hit, .entry(cached.entry))
                return
            }
            // The card opens as soon as a word is found; a screenshot the model declines closes it again.
            self.show(hit, .loading)
            let source = hit.source == .screen ? 1 : 0
            DiagnosticLog.shared.record(.hoverStart, ["source": source, "characters": hit.word.utf16.count, "context": hit.context?.utf16.count ?? 0])
            let start = Date()
            do {
                let apiKey = try self.model.apiKey()
                let entry = try await TranslationClient().lookup(word: hit.word, context: hit.context, screenshot: screenshot,
                                                                 target: target, configuration: config, key: apiKey)
                guard !Task.isCancelled else { return }
                guard self.model.configuration == config else { self.dismiss(); return }
                let milliseconds = Int(Date().timeIntervalSince(start) * 1000)
                guard let entry else {
                    DiagnosticLog.shared.record(.hoverDeclined, ["source": source, "milliseconds": milliseconds])
                    self.dismiss(); return
                }
                DiagnosticLog.shared.record(.hoverComplete, ["source": source, "senses": entry.senses.count, "milliseconds": milliseconds])
                if self.cache.count >= 300, let oldest = self.cache.min(by: { $0.value.lastUsed < $1.value.lastUsed }) {
                    self.cache.removeValue(forKey: oldest.key)
                }
                self.cache[key] = (entry, .now)
                self.show(hit, .entry(entry))
            } catch {
                guard !Task.isCancelled else { return }
                DiagnosticLog.shared.record(.hoverFailed, ["source": source, "code": (error as NSError).code])
                self.show(hit, .failed(error.localizedDescription))
            }
        }
    }

    private func show(_ hit: HoverHit, _ phase: HoverCard.Phase) {
        if let card, card.hit == hit, let panel {
            card.phase = phase
            // Let SwiftUI lay out the new content before measuring it.
            DispatchQueue.main.async { [weak self] in
                guard self?.card === card else { return }
                panel.place(below: hit.rect)
            }
            return
        }
        let card = HoverCard(hit: hit, phase: phase)
        let panel = self.panel ?? HoverPanel()
        panel.contentView = NSHostingView(rootView: HoverCardView(card: card, speak: { [weak self] in self?.model.speak($0) },
                                                                   expand: { [weak self] in self?.expand() }))
        self.card = card; self.panel = panel
        panel.place(below: hit.rect)
        panel.orderFrontRegardless()
    }

    private func expand() {
        guard let hit = card?.hit else { return }
        dismiss()
        onExpand?(CapturedSelection(text: hit.word, context: hit.context, anchor: NSPoint(x: hit.rect.midX, y: hit.rect.minY - 8)))
    }

    private func dismiss() {
        dwell?.cancel(); dwell = nil
        work?.cancel(); work = nil
        panel?.orderOut(nil)
        card = nil
    }
}
