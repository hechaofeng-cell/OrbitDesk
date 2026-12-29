import OrbitDeskCore
import SwiftUI

private struct TurnDotMidYPreferenceKey: PreferenceKey {
    static let defaultValue: [UUID: CGFloat] = [:]
    static func reduce(value: inout [UUID: CGFloat], nextValue: () -> [UUID: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// Floating left-gutter vertical dot timeline inspired by Antigravity / Codex Desktop:
/// hover any dot to preview the user prompt + reply excerpt, and click to jump directly to that turn.
struct TurnTimelineRailView: View {
    @Environment(\.colorScheme) private var colorScheme

    let turns: [ConversationTurnPreview]
    let activeTurnId: UUID?
    let viewportSize: CGSize
    let onSelectTurn: (ConversationTurnPreview) -> Void

    @State private var hoveredTurnId: UUID?
    @State private var isHoveringCard: Bool = false
    @State private var dotMidY: [UUID: CGFloat] = [:]
    @State private var dismissWorkItem: DispatchWorkItem?

    private var dotRowHeight: CGFloat {
        if turns.count > 45 { return 9 }
        if turns.count > 28 { return 11 }
        return 13
    }

    private var hoveredTurn: ConversationTurnPreview? {
        guard let id = hoveredTurnId else { return nil }
        return turns.first(where: { $0.id == id })
    }

    var body: some View {
        if turns.count >= 2 {
            let railNaturalHeight = CGFloat(turns.count) * dotRowHeight + 16
            let railHeight = min(railNaturalHeight, max(120, viewportSize.height - 44))
            ZStack(alignment: .topLeading) {
                // Vertical dot rail pinned quietly to the left gutter
                VStack {
                    Spacer(minLength: 0)
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 0) {
                            ForEach(turns) { turn in
                                let isActive = (activeTurnId ?? turns.last?.id) == turn.id
                                let isHovered = hoveredTurnId == turn.id
                                Button {
                                    onSelectTurn(turn)
                                } label: {
                                    ZStack {
                                        Circle()
                                            .fill(dotColor(isActive: isActive, isHovered: isHovered))
                                            .frame(
                                                width: (isActive || isHovered) ? 6.5 : 5.2,
                                                height: (isActive || isHovered) ? 6.5 : 5.2
                                            )
                                            .scaleEffect(isHovered ? 1.15 : 1.0)
                                            .animation(.easeOut(duration: 0.12), value: isHovered)
                                    }
                                    .frame(width: 22, height: dotRowHeight)
                                    .contentShape(Rectangle())
                                    .background {
                                        if isHovered {
                                            GeometryReader { dotGeo in
                                                Color.clear.preference(
                                                    key: TurnDotMidYPreferenceKey.self,
                                                    value: [turn.id: dotGeo.frame(in: .named("turn-rail-space")).midY]
                                                )
                                            }
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                                .onHover { entering in
                                    handleDotHover(turnId: turn.id, entering: entering)
                                }
                            }
                        }
                        .padding(.vertical, 8)
                    }
                    .frame(width: 24, height: railHeight)
                    .pointingHandCursor()
                    Spacer(minLength: 0)
                }
                .padding(.leading, 6)

                // Floating preview card anchored smoothly next to the hovered dot
                if let turn = hoveredTurn, let midY = dotMidY[turn.id] {
                    let cardWidth = min(286, max(210, viewportSize.width - 54))
                    let estimatedCardHeight: CGFloat = turn.replyPreview.isEmpty ? 88 : 148
                    let rawY = midY - estimatedCardHeight / 2
                    let clampedY = min(
                        max(14, rawY),
                        max(14, viewportSize.height - estimatedCardHeight - 16)
                    )

                    TurnPreviewCard(turn: turn, cardWidth: cardWidth) {
                        onSelectTurn(turn)
                    }
                    .offset(x: 34, y: clampedY)
                    .onHover { entering in
                        isHoveringCard = entering
                        if entering {
                            dismissWorkItem?.cancel()
                        } else {
                            scheduleDismiss()
                        }
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .leading)))
                    .animation(.easeOut(duration: 0.14), value: turn.id)
                    .zIndex(20)
                }
            }
            .coordinateSpace(name: "turn-rail-space")
            .onPreferenceChange(TurnDotMidYPreferenceKey.self) { next in
                dotMidY = next
            }
        }
    }

    private func dotColor(isActive: Bool, isHovered: Bool) -> Color {
        if isActive {
            return MacTheme.textPrimary
        }
        if isHovered {
            return colorScheme == .dark
                ? Color.white.opacity(0.68)
                : Color.black.opacity(0.58)
        }
        return colorScheme == .dark
            ? Color.white.opacity(0.22)
            : Color.black.opacity(0.20)
    }

    private func handleDotHover(turnId: UUID, entering: Bool) {
        if entering {
            dismissWorkItem?.cancel()
            hoveredTurnId = turnId
        } else if hoveredTurnId == turnId {
            scheduleDismiss()
        }
    }

    private func scheduleDismiss() {
        dismissWorkItem?.cancel()
        let item = DispatchWorkItem {
            if !isHoveringCard {
                withAnimation(.easeOut(duration: 0.12)) {
                    hoveredTurnId = nil
                }
            }
        }
        dismissWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: item)
    }
}

private struct TurnPreviewCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let turn: ConversationTurnPreview
    let cardWidth: CGFloat
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 7) {
                Text(turn.userPrompt)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(MacTheme.textPrimary)
                    .lineSpacing(2.5)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if !turn.replyPreview.isEmpty {
                    Text(turn.replyPreview)
                        .font(.system(size: 12))
                        .foregroundStyle(MacTheme.textSecondary)
                        .lineSpacing(2.5)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                }

                HStack {
                    Text("\(turn.index)/\(turn.total)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(MacTheme.textTertiary)
                    Spacer(minLength: 8)
                    Text(turn.timestampText.isEmpty ? "点按跳转" : turn.timestampText)
                        .font(.system(size: 11, design: turn.timestampText.isEmpty ? .default : .monospaced))
                        .foregroundStyle(MacTheme.textTertiary)
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(width: cardWidth, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(colorScheme == .dark ? Color(white: 0.16) : Color(nsColor: .windowBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(MacTheme.hairline, lineWidth: 0.75)
            )
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.42 : 0.13), radius: 16, y: 6)
            .pointingHandCursor()
        }
        .buttonStyle(.plain)
    }
}
