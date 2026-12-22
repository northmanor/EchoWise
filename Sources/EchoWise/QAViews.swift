import AppKit
import EchoWiseCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - small pieces

/// "Answer is being written": bouncing dots + skeleton lines.
struct ThinkingPlaceholder: View {
    let phase: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: reduceMotion)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 4) {
                    Text(phase).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.accentColor)
                    ForEach(0..<3) { i in
                        Circle().fill(Color.accentColor).frame(width: 5, height: 5)
                            .offset(y: reduceMotion ? 0 : -3 * max(0, sin(t * 5 - Double(i) * 0.7)))
                    }
                }
                ForEach([0.92, 0.78, 0.55], id: \.self) { w in
                    GeometryReader { g in
                        let shimmer = reduceMotion ? 0.5 : (sin(t * 2.5 + w * 6) + 1) / 2
                        RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.10 + 0.10 * shimmer))
                            .frame(width: g.size.width * w)
                    }.frame(height: 10)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "Running" border: a softly breathing accent outline.
/// It used to be a rotating AngularGradient redrawn every frame; conic gradients are rendered on the
/// CPU, and during a long step that alone kept the main thread ~60 % busy (seen in a macOS CPU report)
/// and made the app stutter. An opacity animation is composited by Core Animation and costs ~nothing.
struct RunningBorder: View {
    var cornerRadius: CGFloat = 8
    var lineWidth: CGFloat = 2
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bright = false
    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .stroke(Color.accentColor, lineWidth: lineWidth)
            .opacity(reduceMotion ? 1 : (bright ? 1 : 0.3))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { bright = true }
            }
    }
}

/// Wrapping row of chips.
struct FlowRow<Item: Hashable, Content: View>: View {
    let items: [Item]
    let content: (Item) -> Content
    init(_ items: [Item], @ViewBuilder content: @escaping (Item) -> Content) { self.items = items; self.content = content }
    var body: some View {
        FlowLayout(spacing: 6) { ForEach(items, id: \.self) { content($0) } }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 600
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, maxX: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0, x + sz.width > w { x = 0; y += row + spacing; row = 0 }
            x += sz.width + spacing; row = max(row, sz.height); maxX = max(maxX, x)
        }
        return CGSize(width: min(maxX, w), height: y + row)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + sz.width > bounds.maxX { x = bounds.minX; y += row + spacing; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing; row = max(row, sz.height)
        }
    }
}
