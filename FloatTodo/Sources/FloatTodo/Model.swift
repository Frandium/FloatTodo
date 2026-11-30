import Foundation

// MARK: - 数据模型
//
// 约定：
//   doneAt    != nil  -> 已完成（点掉），清空即可找回
//   trashedAt != nil  -> 旧版回收站残留字段；加载时统一清空，仅保留兼容解码
//   dueAt     == nil  -> 没有 ddl（完全允许缺省）
//
// 所有模型都手写 init(from:)，新字段一律 decodeIfPresent + 默认值，
// 这样以后加功能时老 data.json 不会解码失败。

struct Project: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var accent: String
    var createdAt: Date
    /// 兜底默认项目：只在「全部」里收纳事项，不出现在标签栏，也不允许改色/删除
    var isDefault: Bool

    init(
        id: UUID = UUID(),
        name: String,
        accent: String = "5B6BF5",
        createdAt: Date = Date(),
        isDefault: Bool = false
    ) {
        self.id = id
        self.name = name
        self.accent = accent
        self.createdAt = createdAt
        self.isDefault = isDefault
    }

    private enum Keys: String, CodingKey { case id, name, accent, createdAt, isDefault }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "未命名"
        accent = try c.decodeIfPresent(String.self, forKey: .accent) ?? "5B6BF5"
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        isDefault = try c.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false
    }
}

struct TodoItem: Identifiable, Codable, Hashable {
    let id: UUID
    var projectId: UUID
    var title: String
    var dueAt: Date?
    var doneAt: Date?
    var trashedAt: Date?
    var createdAt: Date
    var note: String

    init(
        id: UUID = UUID(),
        projectId: UUID,
        title: String,
        dueAt: Date? = nil,
        doneAt: Date? = nil,
        trashedAt: Date? = nil,
        createdAt: Date = Date(),
        note: String = ""
    ) {
        self.id = id
        self.projectId = projectId
        self.title = title
        self.dueAt = dueAt
        self.doneAt = doneAt
        self.trashedAt = trashedAt
        self.createdAt = createdAt
        self.note = note
    }

    private enum Keys: String, CodingKey {
        case id, projectId, title, dueAt, doneAt, trashedAt, createdAt, note
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        projectId = try c.decodeIfPresent(UUID.self, forKey: .projectId) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        dueAt = try c.decodeIfPresent(Date.self, forKey: .dueAt)
        doneAt = try c.decodeIfPresent(Date.self, forKey: .doneAt)
        trashedAt = try c.decodeIfPresent(Date.self, forKey: .trashedAt)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }
}

/// 滑动到底后 item 的消失动画
enum SwipeExitStyle: String, CaseIterable, Identifiable {
    case slideOut, fadeOut, bounce, wipe

    var id: String { rawValue }

    var label: String {
        switch self {
        case .slideOut: return "顺势滑出"
        case .fadeOut: return "原地淡出"
        case .bounce:  return "弹性回弹"
        case .wipe:    return "色块擦除"
        }
    }
}

struct Settings: Codable, Hashable {
    var showCompleted: Bool
    var alwaysOnTop: Bool
    var hotKeyEnabled: Bool
    var panelVisible: Bool
    /// 鼠标不在面板上时半透明（能透出后面的屏幕内容），悬停时恢复不透明
    var idleTranslucent: Bool
    /// 滑动到底后 item 的消失动画：slideOut / fadeOut / bounce / wipe
    var swipeExitStyle: String

    init(
        showCompleted: Bool = true,
        alwaysOnTop: Bool = true,
        hotKeyEnabled: Bool = true,
        panelVisible: Bool = true,
        idleTranslucent: Bool = true,
        swipeExitStyle: String = "slideOut"
    ) {
        self.showCompleted = showCompleted
        self.alwaysOnTop = alwaysOnTop
        self.hotKeyEnabled = hotKeyEnabled
        self.panelVisible = panelVisible
        self.idleTranslucent = idleTranslucent
        self.swipeExitStyle = swipeExitStyle
    }

    private enum Keys: String, CodingKey {
        case showCompleted, alwaysOnTop, hotKeyEnabled, panelVisible, idleTranslucent, swipeExitStyle
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        showCompleted = try c.decodeIfPresent(Bool.self, forKey: .showCompleted) ?? true
        alwaysOnTop = try c.decodeIfPresent(Bool.self, forKey: .alwaysOnTop) ?? true
        hotKeyEnabled = try c.decodeIfPresent(Bool.self, forKey: .hotKeyEnabled) ?? true
        panelVisible = try c.decodeIfPresent(Bool.self, forKey: .panelVisible) ?? true
        idleTranslucent = try c.decodeIfPresent(Bool.self, forKey: .idleTranslucent) ?? true
        swipeExitStyle = try c.decodeIfPresent(String.self, forKey: .swipeExitStyle) ?? "slideOut"
    }
}

struct AppData: Codable, Hashable {
    var projects: [Project]
    var items: [TodoItem]
    var settings: Settings

    init(projects: [Project], items: [TodoItem], settings: Settings) {
        self.projects = projects
        self.items = items
        self.settings = settings
    }

    private enum Keys: String, CodingKey { case projects, items, settings }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        projects = try c.decodeIfPresent([Project].self, forKey: .projects) ?? []
        items = try c.decodeIfPresent([TodoItem].self, forKey: .items) ?? []
        settings = try c.decodeIfPresent(Settings.self, forKey: .settings) ?? Settings()
        if projects.isEmpty { projects = [Project(name: "Inbox"), Self.defaultProject] }
    }

    /// 兜底项目：固定存在，不参与标签栏和改色
    static var defaultProject: Project {
        Project(name: "未分类", accent: "64748B", isDefault: true)
    }

    static var fresh: AppData {
        AppData(projects: [Project(name: "Inbox"), Self.defaultProject], items: [], settings: Settings())
    }
}

/// 项目标记色。存 hex 而不是 SwiftUI Color：JSON 可读、跨机器迁移稳定。
struct ProjectColorOption: Identifiable, Hashable {
    var id: String { hex }
    let name: String
    let hex: String
}

enum ProjectPalette {
    static let entries: [ProjectColorOption] = [
        ProjectColorOption(name: "靛蓝", hex: "5B6BF5"),
        ProjectColorOption(name: "青绿", hex: "16A34A"),
        ProjectColorOption(name: "橙色", hex: "EA8C13"),
        ProjectColorOption(name: "紫色", hex: "8B5CF6"),
        ProjectColorOption(name: "粉色", hex: "DB4B8B"),
        ProjectColorOption(name: "青色", hex: "0E9AA7"),
        ProjectColorOption(name: "红色", hex: "DC4C4C"),
        ProjectColorOption(name: "石板", hex: "64748B")
    ]

    /// 优先挑一个还没被占用的颜色；都用过就按顺序轮。
    static func nextHex(used: [String]) -> String {
        let lowered = used.map { $0.lowercased() }
        for entry in entries where !lowered.contains(entry.hex.lowercased()) {
            return entry.hex
        }
        return entries[used.count % entries.count].hex
    }

    /// 新建项目用：随机生成一个与现有项目不同、且不会和「全部」标签撞色的颜色
    static func randomHex(avoiding used: [String]) -> String {
        let taken = Set(used.map { $0.uppercased() })
        for _ in 0..<128 {
            let h = Double.random(in: 0..<1)
            let s = Double.random(in: 0.42...0.88)
            let b = Double.random(in: 0.55...0.94)
            let (r, g, blue) = rgb(hue: h, saturation: s, brightness: b)
            let hex = String(
                format: "%02X%02X%02X",
                Int((r * 255).rounded()),
                Int((g * 255).rounded()),
                Int((blue * 255).rounded())
            )
            if !taken.contains(hex), !isReserved(hex: hex) { return hex }
        }
        return nextHex(used: used)
    }

    /// 纯黑 / 纯白（以及非常接近的灰）留给「全部」标签
    static func isReserved(hex: String) -> Bool {
        guard let (r, g, b) = components(hex) else { return false }
        return max(r, g, b) < 0.12 || min(r, g, b) > 0.88
    }

    static func components(_ hex: String) -> (Double, Double, Double)? {
        let raw = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard raw.count == 6, let v = UInt64(raw, radix: 16) else { return nil }
        return (
            Double((v >> 16) & 0xFF) / 255,
            Double((v >> 8) & 0xFF) / 255,
            Double(v & 0xFF) / 255
        )
    }

    private static func rgb(hue: Double, saturation: Double, brightness: Double) -> (Double, Double, Double) {
        let sector = hue * 6
        let i = Int(sector) % 6
        let f = sector - floor(sector)
        let p = brightness * (1 - saturation)
        let q = brightness * (1 - f * saturation)
        let t = brightness * (1 - (1 - f) * saturation)
        switch i {
        case 0: return (brightness, t, p)
        case 1: return (q, brightness, p)
        case 2: return (p, brightness, t)
        case 3: return (p, q, brightness)
        case 4: return (t, p, brightness)
        default: return (brightness, p, q)
        }
    }
}
