import SwiftUI
import AppKit
import Combine

/// 测量事项文字在当前宽度下换行后的理想高度（只作用于标题 Text）
private struct TextMeasuredHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private enum Theme {
    static let accent = Color(red: 0.33, green: 0.42, blue: 0.95)
    static let danger = Color(red: 0.88, green: 0.27, blue: 0.30)
    static let warn = Color(red: 0.88, green: 0.55, blue: 0.12)
    static let radius: CGFloat = 18
}

/// 空闲态毛玻璃参数：数值越小越透；悬停时全部拉满变实心
private enum Glass {
    static let idleAlpha: Double = 0.38
    static let idleTint: Double = 0.12
    static let solidTint: Double = 0.88
    static let animation: Animation = .easeInOut(duration: 0.20)
}

extension Color {
    /// 解析 #RRGGBB / RRGGBB；老数据里的 "blue" 等非法值回退到主题色
    init(hex: String) {
        let raw = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard raw.count == 6, let value = UInt64(raw, radix: 16) else {
            self = Theme.accent
            return
        }
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}

private func projectColor(_ projectId: UUID, store: TodoStore) -> Color {
    guard let project = store.data.projects.first(where: { $0.id == projectId }) else {
        return Theme.accent
    }
    return Color(hex: project.accent)
}

private let shortDateFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "M/d"
    return f
}()

private func endOfDay(_ offset: Int) -> Date {
    let cal = Calendar.current
    let day = cal.date(byAdding: .day, value: offset, to: Date()) ?? Date()
    return cal.date(bySettingHour: 23, minute: 59, second: 0, of: day) ?? day
}

private func nextMonday() -> Date {
    let cal = Calendar.current
    let now = Date()
    for i in 1...7 {
        if let d = cal.date(byAdding: .day, value: i, to: now),
           cal.component(.weekday, from: d) == 2 {
            return cal.date(bySettingHour: 23, minute: 59, second: 0, of: d) ?? d
        }
    }
    return endOfDay(7)
}

private func isOverdue(_ date: Date?) -> Bool {
    guard let date else { return false }
    return date < Date()
}

private func dueInfo(_ date: Date) -> (String, Color) {
    let cal = Calendar.current
    let now = Date()
    if date < now {
        let days = cal.dateComponents(
            [.day],
            from: cal.startOfDay(for: date),
            to: cal.startOfDay(for: now)
        ).day ?? 0
        return (days > 0 ? "逾期 \(days) 天" : "已过时间", Theme.danger)
    }
    if cal.isDateInToday(date) { return ("今天", Theme.warn) }
    if cal.isDateInTomorrow(date) { return ("明天", Theme.warn) }
    let soon = date.timeIntervalSince(now) < 3 * 86_400
    return (shortDateFormatter.string(from: date), soon ? Theme.warn : Color.secondary)
}

// MARK: - 可拖动区域

final class DragHandleNSView: NSView {
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
}

struct DragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> DragHandleNSView { DragHandleNSView() }
    func updateNSView(_ nsView: DragHandleNSView, context: Context) {}
}

// MARK: - 毛玻璃背景

/// NSVisualEffectView 负责真正的毛玻璃；透明度交给 SwiftUI 的 .opacity 控制并带动动画。
/// 窗口本身是透明的，所以空闲时能透出后面的屏幕内容。
struct GlassBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView(frame: .zero)
        v.material = .popover
        v.blendingMode = .behindWindow
        v.state = .active
        v.wantsLayer = true
        v.layer?.cornerRadius = Theme.radius
        v.layer?.cornerCurve = .continuous
        v.layer?.masksToBounds = true
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.layer?.cornerRadius = Theme.radius
    }
}

// MARK: - 主界面

struct RootView: View {
    @ObservedObject var store: TodoStore
    var onHide: () -> Void
    var onTopChanged: (Bool) -> Void
    var onHotKeyChanged: (Bool) -> Void
    var onRevealData: () -> Void
    var onExport: () -> Void
    var onQuit: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedProject: UUID? = nil      // nil = 全部
    @State private var draft = ""
    @State private var draftDue: Date? = nil
    @State private var showDuePicker = false
    @State private var showMoreMenu = false
    @State private var showDone = false
    @State private var editingChipId: UUID? = nil
    /// 每行事项的实际高度：由 ItemRow 用 GeometryReader 测量文字回写，单向传给滑动容器
    @State private var rowHeights: [UUID: CGFloat] = [:]

    @State private var chipEditText = ""
    @State private var colorEditorId: UUID? = nil
    /// 鼠标是否停在面板上（由窗口级 tracking area 驱动）
    @State private var isHovering = false
    /// 项目栏加号显示的颜色：就是下一次点击会用来建项目的颜色
    @State private var nextProjectHex: String = ProjectPalette.randomHex(avoiding: [])
    @FocusState private var inputFocused: Bool
    @FocusState private var chipEditFocused: Bool

    private var active: [TodoItem] { store.activeItems(selectedProject) }
    private var done: [TodoItem] { store.completedItems(selectedProject) }
    private var overdueCount: Int { active.filter { isOverdue($0.dueAt) }.count }

    /// 输入加号底色：选中项目时跟着项目走，"全部"时用显式黑/白（与「全部」标签反相）
    private var currentTabColor: Color {
        guard let id = selectedProject else { return colorScheme == .dark ? Color.white : Color.black }
        return projectColor(id, store: store)
    }

    /// 输入加号里的小十字：反相色，保证黑白底下都能看清
    private var inputPlusGlyphColor: Color {
        guard selectedProject != nil else { return colorScheme == .dark ? Color.black : Color.white }
        return Color.white
    }

    /// 标题小点：跟随当前选中项目；"全部"时跟随系统黑/白
    private var headerDotColor: Color {
        guard let id = selectedProject else { return Color.primary }
        return projectColor(id, store: store)
    }

    private var nextProjectColor: Color { Color(hex: nextProjectHex) }

    /// 弹层是独立窗口，鼠标移进去主面板会收到 mouseExited；
    /// 只要还有弹层开着，就认为仍聚焦在本 App，保持实心。
    private var hasOpenPopover: Bool {
        showDone || showMoreMenu || showDuePicker || colorEditorId != nil
    }

    /// 空闲 + 开启半透明 => 透出屏幕；悬停 / 有弹层 / 关闭该选项 => 实心
    private var isSolid: Bool {
        !store.data.settings.idleTranslucent || isHovering || hasOpenPopover
    }

    private let plusAnchorID = "projectBarAddButton"
    private let scrollEndID = "projectBarScrollEnd"

    /// 重新摇一个不与现有项目（也不与旧预览色）重复的颜色给加号预览
    private func refreshNextProjectHex() {
        let used = store.data.projects.map { $0.accent } + [nextProjectHex]
        nextProjectHex = ProjectPalette.randomHex(avoiding: used)
    }

    var body: some View {
        ZStack(alignment: .top) {
            GlassBackground()
                .opacity(isSolid ? 1 : Glass.idleAlpha)
                .animation(Glass.animation, value: isSolid)
            RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor)
                    .opacity(isSolid ? Glass.solidTint : Glass.idleTint))
                .animation(Glass.animation, value: isSolid)
            RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                .stroke(Color.primary.opacity(isSolid ? 0.14 : 0.07), lineWidth: 1)
                .animation(Glass.animation, value: isSolid)

            VStack(spacing: 0) {
                header
                Divider().opacity(0.4)
                projectBar
                inputBar
                if overdueCount > 0 { overdueBanner }
                Divider().opacity(0.4)
                ScrollView {
                    LazyVStack(spacing: 2) {
                        if active.isEmpty { emptyHint }
                        ForEach(active) { item in
                            let rowH = rowHeights[item.id] ?? swipeRowHeight
                            SwipeContainer(
                                content: AnyView(
                                    ItemRow(item: item, store: store,
                                            reportHeight: { h in
                                                if abs((rowHeights[item.id] ?? swipeRowHeight) - h) > 0.5 {
                                                    rowHeights[item.id] = h
                                                }
                                            })
                                ),
                                resetKey: "active-\(item.id.uuidString)",
                                onSwipeRight: SwipeAction(
                                    title: "完成", systemImage: "checkmark", color: .green
                                ) { store.toggleDone(item.id) },
                                onSwipeLeft: SwipeAction(
                                    title: "删除", systemImage: "trash", color: .red
                                ) { store.purge(item.id) },
                                exitStyle: store.data.settings.swipeExitStyle,
                                projectTint: projectColor(item.projectId, store: store),
                                rowHeight: rowH
                            )
                            .frame(height: rowH)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider().opacity(0.4)
                footer
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay {
                if let id = colorEditorId,
                   let project = store.data.projects.first(where: { $0.id == id }) {
                    ZStack {
                        Color.black.opacity(0.16)
                        ColorEditor(
                            title: project.name,
                            initialHex: project.accent,
                            onCancel: { colorEditorId = nil },
                            onPick: { hex in
                                store.setProjectColor(id: id, hex: hex)
                                colorEditorId = nil
                            }
                        )
                    }
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.14), value: colorEditorId)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .ignoresSafeArea()
        .onReceive(NotificationCenter.default.publisher(for: .floatTodoMouseEntered)) { _ in
            isHovering = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .floatTodoMouseExited)) { _ in
            isHovering = false
        }
        .onReceive(NotificationCenter.default.publisher(for: .floatTodoFocusInput)) { _ in
            inputFocused = true
        }
        .onAppear { refreshNextProjectHex() }
        .onChange(of: store.data.projects.map { $0.accent }) { _ in refreshNextProjectHex() }
    }

    // MARK: 顶部

    private var header: some View {
        HStack(spacing: 8) {
            Circle().fill(headerDotColor).frame(width: 7, height: 7)
            Text("FloatTodo").font(.system(size: 12, weight: .semibold))
            Text("· \(active.count) 待办")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
            Button(action: onHide) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.055)))
            .help("收起面板（菜单栏图标或 ⌃⌥T 唤回）")

            Button {
                showMoreMenu = true
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.055)))
            .help("更多：撤销 / 置顶 / 备份 / 退出")
            .popover(isPresented: $showMoreMenu, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 3) {
                    Toggle("始终置顶", isOn: Binding(
                        get: { store.data.settings.alwaysOnTop },
                        set: { onTopChanged($0) }
                    ))
                    Toggle("全局快捷键 ⌃⌥T", isOn: Binding(
                        get: { store.data.settings.hotKeyEnabled },
                        set: { onHotKeyChanged($0) }
                    ))
                    Toggle("空闲时半透明", isOn: Binding(
                        get: { store.data.settings.idleTranslucent },
                        set: { value in
                            store.data.settings.idleTranslucent = value
                            store.saveNow()
                        }
                    ))
                    Menu("滑动消失动画") {
                        ForEach(SwipeExitStyle.allCases) { style in
                            Button {
                                store.data.settings.swipeExitStyle = style.rawValue
                                store.saveNow()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: store.data.settings.swipeExitStyle == style.rawValue
                                          ? "checkmark" : "circle")
                                    Text(style.label)
                                }
                            }
                        }
                    }
                    Divider().padding(.vertical, 3)
                    Button("撤销上一步") { store.undo(); showMoreMenu = false }
                        .disabled(!store.canUndo)
                    Divider().padding(.vertical, 3)
                    Button("在 Finder 中显示数据文件") { onRevealData(); showMoreMenu = false }
                    Button("导出备份…") { onExport(); showMoreMenu = false }
                    Divider().padding(.vertical, 3)
                    Button("退出 FloatTodo") { onQuit() }
                }
                .font(.system(size: 12))
                .buttonStyle(.plain)
                .padding(12)
                .frame(width: 208)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 32)
        .background(DragHandle())
    }

    // MARK: 项目层

    private var projectBar: some View {
        ScrollViewReader { proxy in
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                AllChip(count: store.activeCount(nil), selected: selectedProject == nil)
                .onTapGesture {
                    if editingChipId != nil { commitChipEdit() }
                    selectedProject = nil
                }
                ForEach(store.data.projects.filter { !$0.isDefault }) { project in
                    if editingChipId == project.id {
                        ChipEditor(
                            text: $chipEditText,
                            color: Color(hex: project.accent),
                            onCommit: { commitChipEdit() },
                            onCancel: { cancelChipEdit() },
                            onPickColor: { colorEditorId = project.id },
                            onDelete: {
                                store.deleteProject(id: project.id)
                                if selectedProject == project.id { selectedProject = nil }
                                editingChipId = nil
                            }
                        )
                        .id(project.id)
                    } else {
                        ProjectChip(
                            title: project.name,
                            count: store.activeCount(project.id),
                            selected: selectedProject == project.id,
                            color: Color(hex: project.accent)
                        )
                        .id(project.id)
                        .gesture(
                            TapGesture(count: 2)
                                .onEnded { _ in beginChipEdit(project, proxy: proxy) }
                                .simultaneously(with: TapGesture(count: 1).onEnded { _ in
                                    if editingChipId != nil { commitChipEdit() }
                                    selectedProject = project.id
                                })
                        )
                    }
                }
                Button {
                    createProjectFromPlus(proxy: proxy)
                } label: {
                    Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(nextProjectColor.opacity(0.16)))
                }
                .id(plusAnchorID)
                .buttonStyle(.plain)
                .foregroundStyle(nextProjectColor)
                .help("新建项目（颜色就是这个加号的颜色）")
                // 末端锚点：滚到这里等于把整条内容推到最左，加号一定贴右内侧
                Color.clear.frame(width: 1, height: 1).id(scrollEndID)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        // 项目多到放不下时，始终把加号留在可视区最右侧
        .onAppear { scrollPlusIntoView(proxy: proxy, delay: 0.12) }
        .onChange(of: store.data.projects.count) { _ in scrollPlusIntoView(proxy: proxy, delay: 0.10) }
        }
    }

    /// 项目栏加号：用预览色建项目后立即进入编辑态（改名 / 改色 / 删除）
    private func createProjectFromPlus(proxy: ScrollViewProxy? = nil) {
        let id = store.addProject(name: "新项目", accent: nextProjectHex)
        selectedProject = id
        chipEditText = "新项目"
        editingChipId = id
        if let proxy { scrollPlusIntoView(proxy: proxy, delay: 0.10) }
    }

    /// 滚到内容最尽头：整条内容推到最左，加号贴在可视区最右侧（编辑态变宽后补一次）
    private func scrollPlusIntoView(proxy: ScrollViewProxy, delay: Double) {
        for d in [delay, delay + 0.26] {
            DispatchQueue.main.asyncAfter(deadline: .now() + d) {
                withAnimation(.easeOut(duration: 0.18)) {
                    proxy.scrollTo(scrollEndID, anchor: .trailing)
                }
            }
        }
    }

    /// 双击编辑时把该标签（含色点、叉号）滚到可视区中间
    private func scrollChipToCenter(proxy: ScrollViewProxy, id: UUID) {
        for d in [0.08, 0.30] {
            DispatchQueue.main.asyncAfter(deadline: .now() + d) {
                withAnimation(.easeOut(duration: 0.20)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
        }
    }

    // MARK: 快速录入

    private var inputBar: some View {
        HStack(spacing: 8) {
            Button {
                if let id = selectedProject { colorEditorId = id }
            } label: {
                ZStack {
                    Circle().fill(currentTabColor).frame(width: 16, height: 16)
                    Image(systemName: "plus")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(inputPlusGlyphColor)
                }
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(selectedProject == nil ? "「全部」没有自己的颜色；选中一个项目后可在这里改色" : "调整当前标签的颜色")
            TextField("添加事项，回车即可…", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($inputFocused)
                .onSubmit { commitDraft() }
            Button { showDuePicker = true } label: {
                HStack(spacing: 3) {
                    if let d = draftDue {
                        Image(systemName: "calendar").font(.system(size: 9))
                        Text(dueInfo(d).0).font(.system(size: 10, weight: .medium))
                    } else {
                        Image(systemName: "calendar.badge.plus").font(.system(size: 12))
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(Capsule().fill(draftDue == nil ? Color.clear : Theme.accent.opacity(0.14)))
                .foregroundStyle(draftDue == nil ? Color.secondary : Theme.accent)
            }
            .buttonStyle(.plain)
            .help("给接下来这条设置 ddl（可留空）")
            .popover(isPresented: $showDuePicker, arrowEdge: .bottom) {
                DuePicker(current: draftDue) { picked in
                    draftDue = picked
                    showDuePicker = false
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color.primary.opacity(0.035))
    }

    private var overdueBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill").font(.system(size: 10))
            Text("\(overdueCount) 项已逾期").font(.system(size: 11, weight: .medium))
            Spacer()
        }
        .foregroundStyle(Theme.danger)
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .background(Theme.danger.opacity(0.09))
    }

    private var emptyHint: some View {
        VStack(spacing: 7) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 22))
                .foregroundStyle(.tertiary)
            Text(done.isEmpty ? "没有待办，挺好。" : "待办都点掉了。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
    }

    // MARK: 底部

    private var footer: some View {
        HStack(spacing: 12) {
            Button { store.undo() } label: {
                Label("撤销", systemImage: "arrow.uturn.backward")
            }
            .disabled(!store.canUndo)
            .help("撤销上一步（⌘Z）")
            .keyboardShortcut("z", modifiers: .command)

            Spacer()

            Text("⌃⌥T 唤出")
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)

            Button { showDone.toggle() } label: {
                Label("已完成 \(done.count)", systemImage: "checkmark.circle")
            }
            .help(done.isEmpty ? "点掉的事会先待在这里" : "找回已完成的待办")
            .popover(isPresented: $showDone, arrowEdge: .bottom) {
                CompletedView(store: store, projectId: selectedProject)
            }

        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    // MARK: 动作

    private func commitDraft() {
        let title = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        // 「全部」下新增的事项归到兜底项目，它只在「全部」里出现，不占标签栏
        let projectId = selectedProject ?? store.ensureDefaultProject()
        store.addItem(title: title, projectId: projectId, dueAt: draftDue)
        draft = ""
        draftDue = nil
        inputFocused = true
    }

    private func beginChipEdit(_ project: Project, proxy: ScrollViewProxy? = nil) {
        selectedProject = project.id
        chipEditText = project.name
        editingChipId = project.id
        if let proxy { scrollChipToCenter(proxy: proxy, id: project.id) }
        DispatchQueue.main.async { chipEditFocused = true }
    }

    private func commitChipEdit() {
        guard let id = editingChipId else { return }
        store.renameProject(id: id, name: chipEditText)
        editingChipId = nil
        chipEditFocused = false
    }

    private func cancelChipEdit() {
        editingChipId = nil
        chipEditFocused = false
    }
}

// MARK: - 小组件

struct ProjectChip: View {
    let title: String
    let count: Int
    let selected: Bool
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Text(title).font(.system(size: 11, weight: selected ? .semibold : .regular))
            if count > 0 {
                Text("\(count)")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(selected ? Color.white.opacity(0.85) : color.opacity(0.8))
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Capsule().fill(selected ? color : color.opacity(0.13)))
        .foregroundStyle(selected ? Color.white : color)
        .contentShape(Capsule())
    }
}

/// 双击标签后的就地编辑态：改名 + 改色 + 删除
private struct ChipEditor: View {
    @Binding var text: String
    let color: Color
    let onCommit: () -> Void
    let onCancel: () -> Void
    let onPickColor: () -> Void
    let onDelete: () -> Void

    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 4) {
            TextField("", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: max(58, min(150, CGFloat(text.count) * 7 + 18)))
                .focused($focused)
                .onSubmit(onCommit)
                .onExitCommand(perform: onCancel)

            Button(action: onPickColor) {
                Circle()
                    .fill(color)
                    .frame(width: 13, height: 13)
                    .overlay(Circle().stroke(Color.primary.opacity(0.28), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help("改颜色")

            Button(action: onDelete) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 17, height: 17)
                    .background(Circle().fill(Color.primary.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("删除项目，其下事项一并删除（可撤销）")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(Capsule().fill(color.opacity(0.16)))
        .overlay(Capsule().stroke(color.opacity(0.55), lineWidth: 1))
        .onAppear { focused = true }
    }
}

/// 「全部」专用：随深浅色在黑底白字 / 白底黑字之间切换，和项目色明确区分
private struct AllChip: View {
    let count: Int
    let selected: Bool

    @Environment(\.colorScheme) private var scheme

    /// 浅色模式：黑；深色模式：白
    private var ink: Color { scheme == .dark ? .white : .black }
    private var paper: Color { scheme == .dark ? .black : .white }

    var body: some View {
        HStack(spacing: 5) {
            Text("全部").font(.system(size: 11, weight: selected ? .semibold : .regular))
            if count > 0 {
                Text("\(count)")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(selected ? paper.opacity(0.78) : ink.opacity(0.62))
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Capsule().fill(selected ? ink : ink.opacity(0.12)))
        .foregroundStyle(selected ? paper : ink)
        .contentShape(Capsule())
    }
}

// MARK: - 自定义颜色面板

private struct ColorEditor: View {
    let title: String
    let initialHex: String
    let onCancel: () -> Void
    let onPick: (String) -> Void

    @State private var hue: Double
    @State private var saturation: Double
    @State private var brightness: Double
    @State private var hexText: String

    init(title: String, initialHex: String, onCancel: @escaping () -> Void, onPick: @escaping (String) -> Void) {
        self.title = title
        self.initialHex = initialHex
        self.onCancel = onCancel
        self.onPick = onPick
        let (r, g, b) = Self.rgb(from: initialHex)
        var h: CGFloat = 0, s: CGFloat = 0, br: CGFloat = 0, a: CGFloat = 0
        NSColor(deviceRed: r, green: g, blue: b, alpha: 1).getHue(&h, saturation: &s, brightness: &br, alpha: &a)
        _hue = State(initialValue: Double(h))
        _saturation = State(initialValue: Double(s))
        _brightness = State(initialValue: Double(br))
        _hexText = State(initialValue: Self.clean(initialHex))
    }

    private var currentHex: String {
        let c = NSColor(
            deviceHue: CGFloat(hue),
            saturation: CGFloat(saturation),
            brightness: CGFloat(brightness),
            alpha: 1
        )
        guard let rgb = c.usingColorSpace(.deviceRGB) else { return Self.clean(initialHex) }
        return String(
            format: "%02X%02X%02X",
            Int((rgb.redComponent * 255).rounded()),
            Int((rgb.greenComponent * 255).rounded()),
            Int((rgb.blueComponent * 255).rounded())
        )
    }

    private var currentColor: Color { Color(hex: currentHex) }
    private var isReserved: Bool { ProjectPalette.isReserved(hex: currentHex) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("“\(title)” 的颜色").font(.system(size: 12, weight: .semibold))
                Spacer()
                Button {
                    onCancel()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("关闭")
            }

            HStack(spacing: 10) {
                colorSquare.frame(width: 126, height: 112)
                VStack(alignment: .leading, spacing: 8) {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(currentColor)
                        .frame(width: 36, height: 36)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.12)))
                    hueBar.frame(height: 14)
                    Text("方块：饱和度 / 明度\n横条：色相")
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                        .lineSpacing(2)
                }
                .frame(width: 92)
            }

            HStack(spacing: 6) {
                ForEach(ProjectPalette.entries) { option in
                    Button { apply(hex: option.hex) } label: {
                        Circle()
                            .fill(Color(hex: option.hex))
                            .frame(width: 14, height: 14)
                            .padding(2)
                            .overlay(
                                Circle().stroke(
                                    currentHex == option.hex ? Color.primary : Color.clear,
                                    lineWidth: 1.5
                                )
                            )
                            .overlay(Circle().stroke(Color.primary.opacity(0.12), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help(option.name)
                }
            }

            HStack(spacing: 6) {
                Text("#").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                TextField("5B6BF5", text: $hexText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11, design: .monospaced))
                    .frame(width: 84)
                    .onSubmit {
                        apply(hex: hexText)
                        hexText = currentHex
                    }
                Spacer(minLength: 2)
                Button("取消") { onCancel() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Button("使用") { onPick(currentHex) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .font(.system(size: 11))
                    .disabled(isReserved)
            }
            if isReserved {
                Text("纯黑/纯白留给「全部」标签，请换一个颜色")
                    .font(.system(size: 9))
                    .foregroundStyle(Theme.warn)
            }
        }
        .padding(13)
        .frame(width: 262)
        .background(RoundedRectangle(cornerRadius: 14).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.10)))
        .shadow(color: .black.opacity(0.24), radius: 12, y: 5)
        .onChange(of: hue) { _ in hexText = currentHex }
        .onChange(of: saturation) { _ in hexText = currentHex }
        .onChange(of: brightness) { _ in hexText = currentHex }
    }

    /// 饱和度（横）× 明度（纵）的二维取色方块
    private var colorSquare: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(
                        LinearGradient(
                            colors: [.white, Color(hue: hue, saturation: 1, brightness: 1)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                RoundedRectangle(cornerRadius: 6)
                    .fill(
                        LinearGradient(
                            colors: [Color.clear, Color.black],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                Circle()
                    .stroke(Color.white, lineWidth: 2)
                    .overlay(Circle().stroke(Color.black.opacity(0.35), lineWidth: 0.8))
                    .frame(width: 12, height: 12)
                    .offset(
                        x: saturation * geo.size.width - 6,
                        y: (1 - brightness) * geo.size.height - 6
                    )
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { value in
                    saturation = min(max(value.location.x / geo.size.width, 0), 1)
                    brightness = min(max(1 - value.location.y / geo.size.height, 0), 1)
                }
            )
        }
    }

    private var hueBar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 5)
                    .fill(
                        LinearGradient(
                            colors: (0...12).map { Color(hue: Double($0) / 12, saturation: 1, brightness: 1) }
                                + [Color(hue: 1, saturation: 1, brightness: 1)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.white)
                    .frame(width: 4, height: 14)
                    .shadow(color: .black.opacity(0.5), radius: 1)
                    .offset(x: hue * geo.size.width - 2)
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { value in
                    hue = min(max(value.location.x / geo.size.width, 0), 1)
                }
            )
        }
    }

    private func apply(hex: String) {
        let (r, g, b) = Self.rgb(from: hex)
        var h: CGFloat = 0, s: CGFloat = 0, br: CGFloat = 0, a: CGFloat = 0
        NSColor(deviceRed: r, green: g, blue: b, alpha: 1).getHue(&h, saturation: &s, brightness: &br, alpha: &a)
        hue = Double(h)
        saturation = Double(s)
        brightness = Double(br)
        hexText = currentHex
    }

    private static func clean(_ hex: String) -> String {
        let raw = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")).uppercased()
        return raw.count == 6 && UInt64(raw, radix: 16) != nil ? raw : "5B6BF5"
    }

    private static func rgb(from hex: String) -> (Double, Double, Double) {
        let raw = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard raw.count == 6, let v = UInt64(raw, radix: 16) else { return (0.33, 0.42, 0.95) }
        return (
            Double((v >> 16) & 0xFF) / 255,
            Double((v >> 8) & 0xFF) / 255,
            Double(v & 0xFF) / 255
        )
    }
}

struct ItemRow: View {
    let item: TodoItem
    @ObservedObject var store: TodoStore
    /// 把本行实际需要的高度回写给外层，外层再作为确定值传给滑动容器
    var reportHeight: ((CGFloat) -> Void)? = nil

    @State private var hovered = false
    @State private var editing = false
    @State private var editText = ""
    @State private var showDuePicker = false
    @State private var completing = false
    @FocusState private var editFocused: Bool

    private var badgeColor: Color {
        guard let due = item.dueAt else { return Color.secondary }
        return dueInfo(due).1
    }

    private var accentColor: Color { projectColor(item.projectId, store: store) }

    var body: some View {
        HStack(spacing: 8) {
            // 项目色条：承载颜色提示，圆圈恢复中性 symbol
            Capsule()
                .fill(accentColor)
                .frame(width: 3.5, height: 18)

            Button { complete() } label: {
                Image(systemName: completing ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14))
                    .foregroundStyle(completing ? accentColor : Color.secondary.opacity(0.85))
                    .scaleEffect(completing ? 1.18 : 1.0)
            }
            .buttonStyle(.plain)
            .help("点掉（完成）")
            .disabled(completing)

            if editing {
                TextField("", text: $editText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($editFocused)
                    .onSubmit { commitEdit() }
                    .onExitCommand { editing = false }
            } else {
                Text(item.title)
                    .font(.system(size: 13))
                    .foregroundStyle(completing ? Color.secondary : Color.primary)
                    .strikethrough(completing)
                    // 悬停时放开行数限制，在窗口宽度内换行完整展示；移开恢复 2 行
                    .lineLimit(hovered ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // 测量文字实际占用高度（GeometryReader 只读、不参与布局，不会反馈）
                    .background(GeometryReader { probe in
                        Color.clear
                            .preference(key: TextMeasuredHeightKey.self,
                                        value: probe.size.height)
                    })
                    .onPreferenceChange(TextMeasuredHeightKey.self) { h in
                        // 行内上下各 5pt padding + 2pt 余量
                        reportHeight?(max(swipeRowHeight, ceil(h) + 12))
                    }
                    .onTapGesture(count: 2) { beginEdit() }
            }

            Button { showDuePicker = true } label: {
                HStack(spacing: 3) {
                    Image(systemName: "calendar").font(.system(size: 9))
                    if let due = item.dueAt {
                        Text(dueInfo(due).0).font(.system(size: 10, weight: .medium))
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Capsule().fill(badgeColor.opacity(item.dueAt == nil ? 0 : 0.12)))
                .foregroundStyle(item.dueAt == nil ? Color.secondary.opacity(0.5) : badgeColor)
            }
            .buttonStyle(.plain)
            .help("设置 / 清除 ddl")
            .popover(isPresented: $showDuePicker, arrowEdge: .bottom) {
                DuePicker(current: item.dueAt) { picked in
                    store.setDue(id: item.id, dueAt: picked)
                    showDuePicker = false
                }
            }

            if hovered {
                Button { store.purge(item.id) } label: {
                    Image(systemName: "trash").font(.system(size: 10))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("彻底删除（可撤销）")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .opacity(completing ? 0.62 : 1)
        .scaleEffect(completing ? 0.985 : 1)
        .background(RoundedRectangle(cornerRadius: 8).fill(hovered ? Color.primary.opacity(0.045) : Color.clear))
        .onHover { hovered = $0 }
        .contextMenu {
            Button("编辑标题") { beginEdit() }
            Button("设置截止…") { showDuePicker = true }
            Menu("移到项目") {
                ForEach(store.data.projects) { project in
                    Button(project.name) { store.setProject(id: item.id, projectId: project.id) }
                }
            }
            Divider()
            Button("彻底删除", role: .destructive) { store.purge(item.id) }
        }
    }

    /// 点击圆圈与左右滑动共用：先给 0.18s 填充反馈，停 0.42s，再收进已完成
    private func complete() {
        guard !completing else { return }
        withAnimation(.easeInOut(duration: 0.18)) { completing = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) {
            withAnimation(.easeOut(duration: 0.22)) {
                self.store.toggleDone(self.item.id)
            }
            self.completing = false
        }
    }

    private func beginEdit() {
        editText = item.title
        editing = true
        DispatchQueue.main.async { [self] in
            self.editFocused = true
        }
    }

    private func commitEdit() {
        let title = editText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { store.setTitle(id: item.id, title: title) }
        editing = false
        editFocused = false
    }
}

struct DuePicker: View {
    let current: Date?
    let onPick: (Date?) -> Void

    @State private var custom = Date().addingTimeInterval(3600)
    @State private var showCustom = false

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("截止时间")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.bottom, 4)

            pickerButton("今天 23:59", "1.circle") { onPick(endOfDay(0)) }
            pickerButton("明天 23:59", "2.circle") { onPick(endOfDay(1)) }
            pickerButton("3 天后", "3.circle") { onPick(endOfDay(3)) }
            pickerButton("下周一", "calendar") { onPick(nextMonday()) }

            Divider().padding(.vertical, 4)

            if showCustom {
                DatePicker("", selection: $custom, displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden()
                    .datePickerStyle(.compact)
                HStack {
                    Button("取消") { showCustom = false }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("设定") { onPick(custom) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
            } else {
                pickerButton("自定义日期时间…", "clock") { showCustom = true }
            }

            if current != nil {
                Divider().padding(.vertical, 4)
                pickerButton("清除截止（不设 ddl）", "xmark.circle") { onPick(nil) }
            }
        }
        .padding(10)
        .frame(width: 216)
    }

    private func pickerButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon).font(.system(size: 11)).frame(width: 14)
                Text(title).font(.system(size: 11))
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 3)
    }
}

struct CompletedView: View {
    @ObservedObject var store: TodoStore
    let projectId: UUID?

    private var items: [TodoItem] { store.completedItems(projectId) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("已完成").font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("\(items.count) 项")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Divider()
            if items.isEmpty {
                Text("还没有已完成的事。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                ForEach(items) { item in
                    SwipeContainer(
                        content: AnyView(
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title)
                                    .font(.system(size: 11))
                                    .strikethrough()
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Text(store.projectName(item.projectId))
                                    .font(.system(size: 9))
                                    .foregroundStyle(.tertiary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        ),
                        resetKey: "done-\(item.id.uuidString)",
                        onSwipeRight: SwipeAction(
                            title: "删除", systemImage: "trash", color: .red
                        ) { store.purge(item.id) },
                        onSwipeLeft: SwipeAction(
                            title: "回列表", systemImage: "arrow.uturn.backward", color: .green
                        ) { store.toggleDone(item.id) },
                        exitStyle: store.data.settings.swipeExitStyle,
                        projectTint: projectColor(item.projectId, store: store),
                        rowHeight: swipeRowHeight
                    )
                    .frame(height: swipeRowHeight)
                }
            }
        }
        .padding(12)
        .frame(width: 250)
    }
}

