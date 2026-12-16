// ABOUTME: Lays out two panes with a draggable divider between them to resize a split,
// ABOUTME: and adds a cursor modifier for the divider's hover cursor.
import SwiftUI

private let splitCoordinateSpace = "SplitDividerView"

struct SplitDividerView<First: View, Second: View>: View {
    let orientation: SplitOrientation
    @Binding var ratio: CGFloat
    @ViewBuilder let first: () -> First
    @ViewBuilder let second: () -> Second

    private let dividerSize: CGFloat = 2
    /// Thickness of the invisible grab area centered on the divider. It is
    /// wider than the visible divider and overlaps the neighboring panes, so
    /// the divider is easy to hit without drawing a thick line.
    private let grabSize: CGFloat = 12
    private var grabOverhang: CGFloat { (grabSize - dividerSize) / 2 }
    private let minRatio: CGFloat = 0.1
    private let maxRatio: CGFloat = 0.9

    @State private var dragStartRatio: CGFloat?

    var body: some View {
        GeometryReader { geo in
            let totalSize = orientation == .horizontal
                ? geo.size.width : geo.size.height
            let firstSize = max(0, totalSize * ratio - dividerSize / 2)

            Group {
                if orientation == .horizontal {
                    HStack(spacing: 0) {
                        first()
                            .frame(width: firstSize)
                        dividerBar
                        second()
                            .frame(maxWidth: .infinity)
                    }
                } else {
                    VStack(spacing: 0) {
                        first()
                            .frame(height: firstSize)
                        dividerBar
                        second()
                            .frame(maxHeight: .infinity)
                    }
                }
            }
            // The grab area sits above both panes so its overhang can take
            // hover and drags from the edges of the terminals beside it.
            .overlay(alignment: .topLeading) {
                grabArea(totalSize: totalSize)
                    .offset(
                        x: orientation == .horizontal ? firstSize - grabOverhang : 0,
                        y: orientation == .vertical ? firstSize - grabOverhang : 0
                    )
            }
            .coordinateSpace(name: splitCoordinateSpace)
        }
    }

    private var dividerBar: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(
                width: orientation == .horizontal ? dividerSize : nil,
                height: orientation == .vertical ? dividerSize : nil
            )
    }

    private func grabArea(totalSize: CGFloat) -> some View {
        Color.clear
            .frame(
                width: orientation == .horizontal ? grabSize : nil,
                height: orientation == .vertical ? grabSize : nil
            )
            .contentShape(Rectangle())
            .cursor(orientation == .horizontal ? .resizeLeftRight : .resizeUpDown)
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named(splitCoordinateSpace))
                    .onChanged { value in
                        guard totalSize > 0 else { return }
                        let startRatio = dragStartRatio ?? ratio
                        dragStartRatio = startRatio
                        let translation = orientation == .horizontal
                            ? value.translation.width : value.translation.height
                        let newRatio = startRatio + translation / totalSize
                        ratio = min(maxRatio, max(minRatio, newRatio))
                    }
                    .onEnded { _ in
                        dragStartRatio = nil
                    }
            )
    }
}

extension View {
    /// Shows `style` while the pointer is over this view. SwiftUI's pointerStyle
    /// keeps no cursor stack, so it cannot strand a cursor the way unbalanced
    /// NSCursor push/pop calls can; macOS 14 falls back to push/pop.
    @ViewBuilder
    func cursor(_ style: BackportPointerStyle) -> some View {
        if #available(macOS 15, *) {
            pointerStyle(style.official)
        } else {
            onHover { hovering in
                if hovering {
                    style.fallbackCursor.push()
                } else {
                    NSCursor.pop()
                }
            }
        }
    }
}

private extension BackportPointerStyle {
    var fallbackCursor: NSCursor {
        switch self {
        case .resizeLeftRight: return .resizeLeftRight
        case .resizeUpDown: return .resizeUpDown
        default: return .arrow
        }
    }
}
