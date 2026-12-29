import os
import SwiftUI

private let uiLog = Logger(subsystem: "com.orbitdesk.macagent", category: "ui")

/// Pure-SwiftUI Liquid Glass segmented control.
/// Uses standard SwiftUI Buttons for guaranteed click delivery (zero AppKit NSViewRepresentable hit-test traps)
/// plus a non-interfering horizontal DragGesture for iPhone-style lens sliding.
struct GlassSegments<Option: Hashable & CaseIterable>: View {
    @Binding private var selection: Option
    private let label: String
    private let options: [Option]
    private let height: CGFloat
    private let title: KeyPath<Option, String>

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme

    @State private var dragX: CGFloat?
    @State private var pressedIndex: Int?

    init(_ label: String, selection: Binding<Option>, height: CGFloat, title: KeyPath<Option, String>) {
        self.label = label
        self._selection = selection
        self.height = height
        self.title = title
        self.options = Array(Option.allCases)
    }

    var body: some View {
        let selectedIndex = options.firstIndex(of: selection) ?? 0
        let count = max(options.count, 1)

        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let cell = width / CGFloat(count)
            let lensWidth = max(0, cell - 4)
            let lensHeight = max(0, geo.size.height - 5)
            let minCenter = 0.5 * cell
            let maxCenter = (CGFloat(count) - 0.5) * cell
            let activeCenter: CGFloat = {
                if let dragX {
                    return min(maxCenter, max(minCenter, dragX))
                }
                let targetIdx = pressedIndex ?? selectedIndex
                return (CGFloat(targetIdx) + 0.5) * cell
            }()
            let highlightedIndex: Int = {
                if let dragX {
                    return min(count - 1, max(0, Int(dragX / max(cell, 1))))
                }
                return pressedIndex ?? selectedIndex
            }()
            let isPressed = (dragX != nil || pressedIndex != nil)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.thinMaterial)
                    .overlay(Capsule().fill(Color.primary.opacity(0.055)))
                    .allowsHitTesting(false)

                Capsule()
                    .fill(
                        LinearGradient(
                            colors: (scheme == .dark ? [0.30, 0.43] : [0.95, 1.0]).map {
                                Color(white: $0).opacity(opaque ? 1 : 0.85)
                            },
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(
                        Capsule()
                            .stroke(Color.white.opacity(scheme == .dark ? 0.25 : 0.88), lineWidth: 0.75)
                    )
                    .shadow(color: .black.opacity(0.15), radius: 1.6, y: 1)
                    .frame(width: lensWidth, height: lensHeight)
                    .scaleEffect(
                        x: isPressed && !reduceMotion ? 1.025 : 1,
                        y: isPressed && !reduceMotion ? 1.045 : 1
                    )
                    .position(x: activeCenter, y: geo.size.height / 2)
                    .animation(
                        dragX != nil || reduceMotion
                            ? nil
                            : .interpolatingSpring(stiffness: 380, damping: 32),
                        value: activeCenter
                    )
                    .animation(
                        reduceMotion ? nil : .easeOut(duration: isPressed ? 0.07 : 0.13),
                        value: isPressed
                    )
                    .allowsHitTesting(false)

                HStack(spacing: 0) {
                    ForEach(Array(options.enumerated()), id: \.offset) { idx, option in
                        Button {
                            choose(idx)
                        } label: {
                            Text(option[keyPath: title])
                                .font(.system(size: height < 28 ? 11 : 12.5, weight: .medium))
                                .lineLimit(1)
                                .foregroundStyle(idx == highlightedIndex ? Color.primary : Color.secondary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(SegmentPressStyle(isPressedChanged: { down in
                            if down {
                                pressedIndex = idx
                            } else if pressedIndex == idx {
                                pressedIndex = nil
                            }
                        }))
                        .focusEffectDisabled()
                        .pointingHandCursor()
                    }
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 8, coordinateSpace: .local)
                    .onChanged { value in
                        let inSlop = value.location.y >= -24 && value.location.y <= geo.size.height + 24
                            && value.location.x >= -24 && value.location.x <= width + 24
                        dragX = inSlop ? value.location.x : nil
                    }
                    .onEnded { value in
                        let inSlop = value.location.y >= -24 && value.location.y <= geo.size.height + 24
                            && value.location.x >= -24 && value.location.x <= width + 24
                        dragX = nil
                        pressedIndex = nil
                        if inSlop {
                            let idx = min(count - 1, max(0, Int(value.location.x / max(cell, 1))))
                            choose(idx)
                        }
                    }
            )
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(selection[keyPath: title])
    }

    private func choose(_ index: Int) {
        guard options.indices.contains(index) else { return }
        let next = options[index]
        uiLog.notice("GlassSegments[\(label, privacy: .public)] click idx=\(index) next=\(next[keyPath: title], privacy: .public) current=\(selection[keyPath: title], privacy: .public)")
        guard next != selection else { return }
        selection = next
    }
}

private struct SegmentPressStyle: ButtonStyle {
    let isPressedChanged: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, pressed in
                isPressedChanged(pressed)
            }
    }
}
