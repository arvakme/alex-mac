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

/// The dictionary card under a hovered word: parts of speech first, the sense in this sentence highlighted.
struct HoverCardView: View {
    let card: HoverCard
    let speak: (String) -> Void
    let expand: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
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
                if let sense = entry.inContext { contextRow(sense) }
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(entry.senses.enumerated()), id: \.offset) { _, sense in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            PartOfSpeech(text: sense.pos, emphasised: false)
                            Text(sense.meanings.joined(separator: "；")).font(.system(size: 13))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.horizontal, 8)
            }
            if card.hit.source == .screen {
                Text("从屏幕截图识别").padding(.horizontal, 8).font(.system(size: 10.5)).foregroundStyle(TranslationPanelStyle.secondaryText.opacity(0.8))
            }
        }
        .padding(EdgeInsets(top: 11, leading: 13, bottom: 12, trailing: 11))
        .frame(width: 300, alignment: .leading)
        .modifier(Surface(radius: 14))
        .textSelection(.enabled)
    }

    private var header: some View {
        let entry = card.entry
        return HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(entry?.word ?? card.hit.word).font(.system(size: 17, weight: .semibold)).lineLimit(1)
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
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            PartOfSpeech(text: sense.pos, emphasised: true)
            Text(sense.meaning).font(.system(size: 13, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Text("在这句里").font(.system(size: 10.5)).foregroundStyle(OnboardingStyle.blue)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(OnboardingStyle.blue.opacity(0.09), in: .rect(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }

    private func icon(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).frame(width: 22, height: 22).contentShape(.rect)
        }
        .buttonStyle(.plain).foregroundStyle(TranslationPanelStyle.secondaryText).help(label).accessibilityLabel(label)
    }
}

private struct PartOfSpeech: View {
    let text: String
    let emphasised: Bool
    var body: some View {
        Text(text.isEmpty ? "—" : text).font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(emphasised ? OnboardingStyle.blue : TranslationPanelStyle.secondaryText)
            .frame(minWidth: 30, alignment: .leading)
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
        let x = min(max(word.minX - 13, visible.minX + 4), visible.maxX - size.width - 4)
        setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
    }
}
