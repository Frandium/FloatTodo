import SwiftUI
import AppKit

/// 左右动作区宽度
private let swipeZoneWidth: CGFloat = 64
/// 行高
private let swipeRowHeight: CGFloat = 34
/// 必须滑到距边缘 6pt 内才算「滑到底」，避免误触
private let swipeCommitInset: CGFloat = 6

/// SwiftUI Color -> AppKit NSColor（带兜底）
private func appKitColor(_ color: Color, fallback: NSColor = .systemGray) -> NSColor {
    guard let cg = color.cgColor else { return fallback }
    return NSColor(cgColor: cg) ?? fallback
}

/// 一个滑动动作：显示在某一侧，滑到底时执行
struct SwipeAction {
    let title: String
    let systemImage: String
    let color: Color
    let action: () -> Void

    var nsColor: NSColor {
        guard let cg = color.cgColor else { return .systemGreen }
        return NSColor(cgColor: cg) ?? .systemGreen
    }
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
    private(set) var isExiting = false
    /// documentView 由 SwiftUI 内容撑开（长文本 hover 展开时变高），缓存它的高度
    /// 作为本行 intrinsic 高度，让 SwiftUI 重新给这一行分配空间。
    private var lastDocHeight: CGFloat = swipeRowHeight
    weak var docView: NSView?

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSScrollView.noIntrinsicMetric,
               height: max(swipeRowHeight, lastDocHeight))
    }

    /// 用户没碰过之前，持续把内容保持在中间。
    /// 新建行（如从已完成恢复）时 AppKit 会在约束落地后再重置一次 origin，
    /// 只在首次 layout 设一次不够，要在每次 layout 都强制居中直到用户真的滑动过。
    override func layout() {
        super.layout()
        syncContentHeight()
        centerIfNeeded()
    }

    /// 内容高度变化（hover 展开长文本）时同步给 intrinsicContentSize。
    /// 用阈值防止 layout 循环。
    func syncContentHeight() {
        guard let docView, docView.frame.height > 0 else { return }
        let h = ceil(docView.frame.height)
        if abs(h - lastDocHeight) > 0.5 {
            lastDocHeight = h
            invalidateIntrinsicContentSize()
        }
    }

    /// 视图被放进窗口（新建或从弹层恢复）时强制归位，避免沿用上一次滑到底的偏移
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { resetToCenter() }
    }

    private func centerIfNeeded() {
        guard !isExiting, !userEngaged, !isCentering, contentView.bounds.width > 0 else { return }
        if abs(contentView.bounds.origin.x - swipeZoneWidth) > 0.5 {
            isCentering = true
            contentView.bounds.origin.x = swipeZoneWidth
            isCentering = false
        }
    }

    /// 清除上一次消失动画留下的所有痕迹。
    /// LazyVStack 会复用行视图：事项从已完成回到列表时，可能拿到一个
    /// 刚播完动画的旧视图。若 overlay / alpha=0 / 结束时的偏移没清掉，
    /// 新事项就会被盖住或完全透明，表现为「空白行」。
    func resetToCenter() {
        userEngaged = false
        isExiting = false
        isCentering = true
        contentView.bounds.origin.x = swipeZoneWidth
        isCentering = false
        alphaValue = 1
        for subview in subviews where subview.identifier?.rawValue == Self.wipeOverlayID {
            subview.removeFromSuperview()
        }
    }

    static let wipeOverlayID = "floatTodo.wipeOverlay"

    /// 行视图被复用时可能保留上一次消失动画的痕迹；此时即使 resetKey 没变
    /// （同一个 item 完成后又恢复），也必须强制归位。
    var hasExitRemnants: Bool {
        isExiting || alphaValue < 0.99 || subviews.contains { $0.identifier?.rawValue == Self.wipeOverlayID }
    }

    func markUserEngaged() { userEngaged = true }
    func markExiting() { isExiting = true }

    override func scrollWheel(with event: NSEvent) {
        guard !isExiting else { return }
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
    /// 滑到底后的消失动画，对应 Settings.swipeExitStyle 的 rawValue
    let exitStyle: String
    /// 事项所属项目的颜色，擦除动画里画在左缘竖条上（身份提示）
    let projectTint: Color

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
        scroll.docView = doc

        // 高度不再钉死为 34：hosting 由 SwiftUI 内容（文本行数）撑开，
        // doc 跟随 hosting，scroll 的 intrinsicContentSize 再跟随 doc。
        NSLayoutConstraint.activate([
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor,
                                       constant: swipeZoneWidth * 2),
            hosting.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            hosting.topAnchor.constraint(equalTo: doc.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            hosting.widthAnchor.constraint(equalTo: doc.widthAnchor),
        ])

        context.coordinator.resetKey = resetKey
        context.coordinator.configure(scroll: scroll, hosting: hosting,
                                      left: onSwipeRight, right: onSwipeLeft,
                                      exitStyle: exitStyle,
                                      projectTint: appKitColor(projectTint))
        return scroll
    }

    func updateNSView(_ scroll: SwipeHostScrollView, context: Context) {
        // 数据变化时同步 SwiftUI 内容，否则会显示旧的标题/项目色
        context.coordinator.hosting?.rootView = buildRoot(in: self)
        context.coordinator.leftAction = onSwipeRight
        context.coordinator.rightAction = onSwipeLeft
        context.coordinator.exitStyle = exitStyle
        context.coordinator.projectTint = appKitColor(projectTint)
        if context.coordinator.resetKey != resetKey || scroll.hasExitRemnants {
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
        var exitStyle = "slideOut"
        var projectTint: NSColor = .systemGray
        /// item 往右动（露出左区）
        var leftAction: SwipeAction?
        /// item 往左动（露出右区）
        var rightAction: SwipeAction?
        private var endObserver: NSObjectProtocol?

        func configure(scroll: SwipeHostScrollView, hosting: NSHostingView<AnyView>,
                       left: SwipeAction, right: SwipeAction, exitStyle: String,
                       projectTint: NSColor) {
            self.scroll = scroll
            self.hosting = hosting
            self.leftAction = left
            self.rightAction = right
            self.exitStyle = exitStyle
            self.projectTint = projectTint
            endObserver = NotificationCenter.default.addObserver(
                forName: NSScrollView.didEndLiveScrollNotification,
                object: scroll, queue: .main
            ) { [weak self] _ in self?.handleScrollEnd() }
        }

        private func handleScrollEnd() {
            guard let scroll, !scroll.isExiting else { return }
            let x = scroll.contentView.bounds.origin.x
            if x <= swipeCommitInset {
                commit(scroll, isLeft: true)
            } else if x >= swipeZoneWidth * 2 - swipeCommitInset {
                commit(scroll, isLeft: false)
            } else {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.2
                    scroll.contentView.animator().bounds.origin.x = swipeZoneWidth
                }
            }
        }

        /// 播放消失动画，结束后再改数据（让 item 真正离开列表）
        private func commit(_ scroll: SwipeHostScrollView, isLeft: Bool) {
            scroll.markExiting()
            let action = isLeft ? leftAction : rightAction
            let color = isLeft ? leftAction?.nsColor ?? .systemGreen
                               : rightAction?.nsColor ?? .systemRed
            let finish: () -> Void = {
                withAnimation(.easeOut(duration: 0.18)) {
                    action?.action()
                }
            }

            switch exitStyle {
            case "fadeOut":
                // 原地淡出：先弹回中间，同时整行淡出
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.24
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    scroll.contentView.animator().bounds.origin.x = swipeZoneWidth
                    scroll.animator().alphaValue = 0
                }, completionHandler: finish)

            case "bounce":
                // 弹性回弹：带轻微过冲地弹回中间，再淡出
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.28
                    ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.35, 0.35, 1)
                    scroll.contentView.animator().bounds.origin.x = swipeZoneWidth
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                    NSAnimationContext.runAnimationGroup({ ctx in
                        ctx.duration = 0.14
                        scroll.animator().alphaValue = 0
                    }, completionHandler: finish)
                }

            case "wipe":
                // 操作色主导 + 项目色条：淡操作色从露出的一侧横向铺满整行（表动作），
                // 左缘保留一条项目色竖条（表身份）；两个视图都带 wipeOverlayID 便于复用前清理。
                let full = scroll.bounds
                let overlay = NSView()
                overlay.identifier = NSUserInterfaceItemIdentifier(
                    SwipeHostScrollView.wipeOverlayID
                )
                overlay.wantsLayer = true
                overlay.layer?.backgroundColor = color.withAlphaComponent(0.26).cgColor
                scroll.addSubview(overlay)
                overlay.frame = isLeft
                    ? NSRect(x: 0, y: 0, width: swipeZoneWidth, height: full.height)
                    : NSRect(x: full.width - swipeZoneWidth, y: 0,
                             width: swipeZoneWidth, height: full.height)

                let tintBar = NSView()
                tintBar.identifier = NSUserInterfaceItemIdentifier(
                    SwipeHostScrollView.wipeOverlayID
                )
                tintBar.wantsLayer = true
                tintBar.layer?.backgroundColor = projectTint.withAlphaComponent(0.9).cgColor
                tintBar.layer?.cornerRadius = 1.75
                tintBar.frame = NSRect(x: 8, y: (full.height - 18) / 2,
                                       width: 3.5, height: 18)
                scroll.addSubview(tintBar)

                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.26
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    overlay.animator().frame = full
                }, completionHandler: {
                    overlay.removeFromSuperview()
                    tintBar.removeFromSuperview()
                    finish()
                })

            default:
                // 顺势滑出（默认）：沿滑动方向继续滑出视野，同时淡出
                let target: CGFloat = isLeft
                    ? -scroll.bounds.width - swipeZoneWidth
                    : swipeZoneWidth * 2 + scroll.bounds.width
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.26
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                    scroll.contentView.animator().bounds.origin.x = target
                    scroll.animator().alphaValue = 0
                }, completionHandler: finish)
            }
        }

        deinit {
            if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        }
    }
}
