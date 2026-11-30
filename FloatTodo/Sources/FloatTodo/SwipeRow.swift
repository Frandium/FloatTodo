import SwiftUI
import AppKit

/// 每行左右两侧的完成区宽度
private let swipeZoneWidth: CGFloat = 64
private let swipeRowHeight: CGFloat = 34

/// 自定义 NSScrollView：初始停在中间（显示 item），横向滚动结束时回调
final class SwipeHostScrollView: NSScrollView {
    private var didSetInitialOffset = false

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSScrollView.noIntrinsicMetric, height: swipeRowHeight)
    }

    override func layout() {
        super.layout()
        if !didSetInitialOffset, contentView.bounds.width > 0 {
            didSetInitialOffset = true
            // 等 AppKit 完成本轮 documentView 布局后再设初始偏移，否则会被重置为 0
            DispatchQueue.main.async { [weak self] in
                self?.contentView.bounds.origin.x = swipeZoneWidth
            }
        }
    }
}

/// 把行内容包进一个支持触摸板二指横滑的横向滚动容器。
/// 中间显示 content，左右滑出完成区；松手越过阈值触发 onComplete，否则弹回中间。
struct SwipeContainer: NSViewRepresentable {
    let content: AnyView
    let onComplete: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SwipeHostScrollView {
        let scroll = SwipeHostScrollView()
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.horizontalScrollElasticity = .none
        scroll.verticalScrollElasticity = .none

        let left = completeZone
        let right = completeZone
        let root = AnyView(
            GeometryReader { geo in
                HStack(spacing: 0) {
                    left
                    content
                        .frame(width: max(0, geo.size.width - swipeZoneWidth * 2))
                    right
                }
            }
        )

        let hosting = NSHostingView(rootView: root)
        hosting.translatesAutoresizingMaskIntoConstraints = false

        let doc = NSView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(hosting)
        scroll.documentView = doc

        NSLayoutConstraint.activate([
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor,
                                       constant: swipeZoneWidth * 2),
            doc.heightAnchor.constraint(equalTo: scroll.contentView.heightAnchor),
            hosting.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            hosting.topAnchor.constraint(equalTo: doc.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            hosting.widthAnchor.constraint(equalTo: doc.widthAnchor),
        ])

        context.coordinator.attach(scroll, onComplete: onComplete)
        return scroll
    }

    func updateNSView(_ scroll: SwipeHostScrollView, context: Context) {
        context.coordinator.onComplete = onComplete
    }

    private var completeZone: some View {
        ZStack {
            Color.green.opacity(0.16)
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(Color.green)
        }
        .frame(width: swipeZoneWidth)
        .contentShape(Rectangle())
        .onTapGesture { onComplete() }
    }

    final class Coordinator: NSObject {
        weak var scroll: SwipeHostScrollView?
        var onComplete: (() -> Void)?
        private var observer: NSObjectProtocol?

        func attach(_ scroll: SwipeHostScrollView, onComplete: @escaping () -> Void) {
            self.scroll = scroll
            self.onComplete = onComplete
            observer = NotificationCenter.default.addObserver(
                forName: NSScrollView.didEndLiveScrollNotification,
                object: scroll,
                queue: .main
            ) { [weak self] _ in
                self?.handleScrollEnd()
            }
        }

        private func handleScrollEnd() {
            guard let scroll else { return }
            let x = scroll.contentView.bounds.origin.x
            let base = swipeZoneWidth
            if abs(x - base) > swipeZoneWidth * 0.5 {
                onComplete?()
            } else {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.2
                    scroll.contentView.animator().bounds.origin.x = base
                }
            }
        }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }
}
