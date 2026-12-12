import AppKit
import SwiftUI
import AlexCore

@MainActor @Observable final class HoverCard {
    enum Phase: Equatable { case loading, entry(WordEntry), failed(String) }
    let hit: HoverHit
    var phase: Phase
    init(hit: HoverHit, phase: Phase) { self.hit = hit; self.phase = phase }
    var entry: WordEntry? { if case .entry(let entry) = phase { entry } else { nil } }
}

/// Lead with the meaning in the text under the cursor, then list the general senses.
struct HoverCardView: View {
    let card: HoverCard
    let speak: (String) -> Void
    let expand: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            switch card.phase {
            case .loading:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("查询中…").font(.system(size: 12)).foregroundStyle(TranslationPanelStyle.secondaryText)
                }
            case .failed(let message):
                Text(message).font(.system(size: 12)).foregroundStyle(TranslationPanelStyle.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            case .entry(let entry):
                if card.hit.context != nil, let sense = entry.inContext { contextRow(sense) }
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(entry.senses.enumerated()), id: \.offset) { _, sense in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(sense.pos.isEmpty ? "—" : sense.pos).italic()
                                .foregroundStyle(TranslationPanelStyle.secondaryText)
                                .frame(minWidth: 24, alignment: .leading)
                            Text(sense.meanings.joined(separator: "；"))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .font(.system(size: 14))
                .padding(.horizontal, 3)
            }
            if let provenance {
                Text(provenance).font(.system(size: 12)).foregroundStyle(TranslationPanelStyle.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(width: 300, alignment: .leading)
        .modifier(Surface(radius: 16))
        .textSelection(.enabled)
    }

    private var provenance: String? {
        let screen = card.hit.source == .screen
        if card.entry != nil, card.hit.context == nil {
            return screen ? "从屏幕截图识别 · 未取得上下文 · 通用词义" : "未取得上下文 · 通用词义"
        }
        return screen ? "从屏幕截图识别" : nil
    }

    private var header: some View {
        let entry = card.entry
        return HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(entry?.word ?? card.hit.word).font(.system(size: 19, weight: .semibold)).lineLimit(1)
                .layoutPriority(1)
            if let phonetic = entry?.phonetic {
                Text(phonetic).font(.system(size: 12)).foregroundStyle(TranslationPanelStyle.secondaryText).lineLimit(1)
            }
            if let lemma = entry?.lemma {
                Text("原形 \(lemma)").font(.system(size: 11)).foregroundStyle(TranslationPanelStyle.secondaryText).lineLimit(1)
            }
            Spacer(minLength: 4)
            icon("speaker.wave.2", label: "朗读") { speak(entry?.word ?? card.hit.word) }
            icon("arrow.up.left.and.arrow.down.right", label: "在翻译面板中打开", action: expand)
        }
    }

    private func contextRow(_ sense: WordEntry.ContextSense) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(sense.pos.isEmpty ? "本句中" : "本句中 · \(sense.pos)")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(OnboardingStyle.blue)
            Text(sense.meaning).font(.system(size: 16, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(OnboardingStyle.blue.opacity(0.12), in: .rect(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }

    private func icon(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).frame(width: 22, height: 22).contentShape(.rect)
        }
        .buttonStyle(.plain).foregroundStyle(TranslationPanelStyle.secondaryText).help(label).accessibilityLabel(label)
    }
}

/// A borderless panel that never takes focus from the app being read.
final class HoverPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false; backgroundColor = .clear; hasShadow = true
        level = .floating
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        identifier = NSUserInterfaceItemIdentifier("alex.hover")
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Under the word, or above it when the screen ends; the top edge stays put while the card grows.
    func place(below word: CGRect) {
        guard let view = contentView else { return }
        let size = view.fittingSize
        let screen = NSScreen.screens.first { $0.frame.intersects(word) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? word.insetBy(dx: -400, dy: -400)
        var y = word.minY - 6 - size.height
        if y < visible.minY + 4 { y = min(word.maxY + 6, visible.maxY - size.height - 4) }
        let x = min(max(word.minX - 16, visible.minX + 4), visible.maxX - size.width - 4)
        setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
    }
}
