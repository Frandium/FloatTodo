import SwiftUI
import AppKit

/// 左右动作区宽度
private let swipeZoneWidth: CGFloat = 64
/// 行高
private let swipeRowHeight: CGFloat = 34
/// 必须滑到距边缘 6pt 内才算「滑到底」，避免误触
private let swipeCommitInset: CGFloat = 6

/// 一个滑动动作：显示在某一侧，滑到底时执行
struct SwipeAction {
    let title: String
    let systemImage: String
    let color: Color
    let action: () -> Void
}

private struct SwipeZone: View {
    let action: SwipeAction
    var body: some View {
        ZStack {
            action.color.opacity(0.15)
            VStack(spacing: 3) {
                Image(systemName: action.systemImage)
                    .font(.system(size: 14))
                Text(action.title)
                    .font(.system(size: 9))
            }
            .foregroundStyle(action.color)
        }
        .frame(width: swipeZoneWidth)
        .contentShape(Rectangle())
        .onTapGesture { action.action() }
    }
}

final class SwipeHostScrollView: NSScrollView {
    private var userEngaged = false
    private var isCentering = false

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSScrollView.noIntrinsicMetric, height: swipeRowHeight)
    }

    /// 用户没碰过之前，持续把内容保持在中间。
    /// 新建行（如从已完成恢复）时 AppKit 会在约束落地后再重置一次 origin，
    /// 只在首次 layout 设一次不够，要在每次 layout 都强制居中直到用户真的滑动过。
    override func layout() {
        super.layout()
        centerIfNeeded()
    }

    /// 视图被放进窗口（新建或从弹层恢复）时强制归位，避免沿用上一次滑到底的偏移
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { resetToCenter() }
    }

    private func centerIfNeeded() {
        guard !userEngaged, !isCentering, contentView.bounds.width > 0 else { return }
        if abs(contentView.bounds.origin.x - swipeZoneWidth) > 0.5 {
            isCentering = true
            contentView.bounds.origin.x = swipeZoneWidth
            isCentering = false
        }
    }

    /// 回到中间并清除「用户已划过」标记
    func resetToCenter() {
        userEngaged = false
        isCentering = true
        contentView.bounds.origin.x = swipeZoneWidth
        isCentering = false
    }

    func markUserEngaged() { userEngaged = true }

    override func scrollWheel(with event: NSEvent) {
        if abs(event.deltaX) > 0.1, abs(event.deltaX) >= abs(event.deltaY) {
            userEngaged = true
        }
        super.scrollWheel(with: event)
    }
}

/// 把行内容包进横向滑动容器：中间是 content，左右各一个动作区。
/// 语义按「item 内容移动方向」：item 往右动露出左侧动作区，往左动露出右侧动作区；
/// 必须滑到边缘才触发，否则弹回中间。
struct SwipeContainer: NSViewRepresentable {
    let content: AnyView
    /// 行身份（item.id），变化时强制归位居中，防止恢复/复用后露出动作区
    let resetKey: String
    let onSwipeRight: SwipeAction
    let onSwipeLeft: SwipeAction

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SwipeHostScrollView {
        let scroll = SwipeHostScrollView()
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.horizontalScrollElasticity = .none
        scroll.verticalScrollElasticity = .none

        let hosting = NSHostingView(rootView: buildRoot(in: self))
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

        context.coordinator.resetKey = resetKey
        context.coordinator.configure(scroll: scroll, hosting: hosting,
                                      left: onSwipeRight.action, right: onSwipeLeft.action)
        return scroll
    }

    func updateNSView(_ scroll: SwipeHostScrollView, context: Context) {
        // 数据变化时同步 SwiftUI 内容，否则会显示旧的标题/项目色
        context.coordinator.hosting?.rootView = buildRoot(in: self)
        context.coordinator.leftAction = onSwipeRight.action
        context.coordinator.rightAction = onSwipeLeft.action
        if context.coordinator.resetKey != resetKey {
            context.coordinator.resetKey = resetKey
            scroll.resetToCenter()
        }
    }

    private func buildRoot(in container: SwipeContainer) -> AnyView {
        AnyView(
            GeometryReader { geo in
                HStack(spacing: 0) {
                    SwipeZone(action: container.onSwipeRight)
                    container.content
                        .frame(width: max(0, geo.size.width - swipeZoneWidth * 2))
                    SwipeZone(action: container.onSwipeLeft)
                }
            }
        )
    }

    final class Coordinator: NSObject {
        weak var scroll: SwipeHostScrollView?
        weak var hosting: NSHostingView<AnyView>?
        var resetKey = ""
        /// item 往右动（露出左区）
        var leftAction: (() -> Void)?
        /// item 往左动（露出右区）
        var rightAction: (() -> Void)?
        private var endObserver: NSObjectProtocol?

        func configure(scroll: SwipeHostScrollView, hosting: NSHostingView<AnyView>,
                       left: @escaping () -> Void, right: @escaping () -> Void) {
            self.scroll = scroll
            self.hosting = hosting
            self.leftAction = left
            self.rightAction = right
            endObserver = NotificationCenter.default.addObserver(
                forName: NSScrollView.didEndLiveScrollNotification,
                object: scroll, queue: .main
            ) { [weak self] _ in self?.handleScrollEnd() }
        }

        private func handleScrollEnd() {
            guard let scroll else { return }
            let x = scroll.contentView.bounds.origin.x
            if x <= swipeCommitInset {
                // 先归位再执行动作：即使视图被复用也不会露出动作区
                scroll.resetToCenter()
                leftAction?()
            } else if x >= swipeZoneWidth * 2 - swipeCommitInset {
                scroll.resetToCenter()
                rightAction?()
            } else {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.2
                    scroll.contentView.animator().bounds.origin.x = swipeZoneWidth
                }
            }
        }

        deinit {
            if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        }
    }
}
