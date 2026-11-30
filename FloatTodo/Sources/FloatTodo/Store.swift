import Foundation
import Combine

final class TodoStore: ObservableObject {
    @Published var data: AppData
    @Published private(set) var canUndo = false

    private var undoStack: [AppData] = []
    private var saveCancellable: AnyCancellable?
    private let maxUndo = 50

    init() {
        data = Self.load()
        saveCancellable = $data
            .removeDuplicates()
            .debounce(for: .milliseconds(250), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.write() }
        // 每次启动都原子写一次：首次会建文件，顺带把老数据的颜色归一化结果落盘
        write()
    }

    // MARK: - 文件

    static func dataFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("FloatTodo", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("data.json", isDirectory: false)
    }

    /// 任何合法 #RRGGBB 都保留（含用户自定义色）；只有老数据里的 "blue" 这类值才补一个预设色
    private static func normalized(_ source: AppData) -> AppData {
        var data = source
        var used: [String] = []
        for i in data.projects.indices {
            let raw = data.projects[i].accent
                .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
                .uppercased()
            if raw.count == 6, UInt64(raw, radix: 16) != nil, !ProjectPalette.isReserved(hex: raw) {
                data.projects[i].accent = raw
            } else {
                let hex = ProjectPalette.nextHex(used: used)
                data.projects[i].accent = hex
            }
            used.append(data.projects[i].accent.lowercased())
        }
        // 老数据没有兜底项目时补一个；它不出现在标签栏，只在「全部」里收纳事项
        if !data.projects.contains(where: { $0.isDefault }) {
            data.projects.append(AppData.defaultProject)
        }
        return data
    }

    private static func makeEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return e
    }

    private static func load() -> AppData {
        let url = dataFileURL()
        guard let raw = try? Data(contentsOf: url) else { return .fresh }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let loaded = try? decoder.decode(AppData.self, from: raw) { return normalized(loaded) }
        // 文件损坏时绝不悄悄覆盖，先留一份再从头开始
        let backup = url.deletingLastPathComponent()
            .appendingPathComponent("data.corrupt-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.copyItem(at: url, to: backup)
        return .fresh
    }

    private func encoded() -> Data? { try? Self.makeEncoder().encode(data) }

    func write() {
        guard let raw = encoded() else { return }
        try? raw.write(to: Self.dataFileURL(), options: .atomic)
    }

    func saveNow() { write() }

    func writeBackup(to url: URL) {
        guard let raw = encoded() else { return }
        try? raw.write(to: url, options: .atomic)
    }

    // MARK: - 撤销

    private func mutate(_ block: () -> Void) {
        undoStack.append(data)
        if undoStack.count > maxUndo { undoStack.removeFirst() }
        block()
        canUndo = true
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        data = previous
        canUndo = !undoStack.isEmpty
        write()
    }

    // MARK: - 项目

    @discardableResult
    func addProject(name: String, accent: String? = nil) -> UUID {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = accent?.trimmingCharacters(in: CharacterSet(charactersIn: "#")).uppercased()
        let hex: String
        if let raw, raw.count == 6, UInt64(raw, radix: 16) != nil, !ProjectPalette.isReserved(hex: raw) {
            hex = raw
        } else {
            hex = ProjectPalette.randomHex(avoiding: data.projects.map { $0.accent })
        }
        let project = Project(name: clean.isEmpty ? "未命名" : clean, accent: hex)
        mutate { data.projects.append(project) }
        return project.id
    }

    func renameProject(id: UUID, name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty,
              let project = data.projects.first(where: { $0.id == id }),
              !project.isDefault else { return }
        mutate {
            if let i = data.projects.firstIndex(where: { $0.id == id }) {
                data.projects[i].name = clean
            }
        }
    }

    func setProjectColor(id: UUID, hex: String) {
        guard let project = data.projects.first(where: { $0.id == id }), !project.isDefault else { return }
        let raw = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")).uppercased()
        guard raw.count == 6, UInt64(raw, radix: 16) != nil, !ProjectPalette.isReserved(hex: raw) else { return }
        mutate {
            if let i = data.projects.firstIndex(where: { $0.id == id }) {
                data.projects[i].accent = raw
            }
        }
    }

    /// 兜底项目的 id；理论上启动归一化后一定存在，这里做一次防御性补齐
    @discardableResult
    func ensureDefaultProject() -> UUID {
        if let existing = data.projects.first(where: { $0.isDefault })?.id { return existing }
        let project = AppData.defaultProject
        mutate { data.projects.append(project) }
        return project.id
    }

    func deleteProject(id: UUID) {
        guard let project = data.projects.first(where: { $0.id == id }), !project.isDefault else { return }
        mutate {
            data.projects.removeAll { $0.id == id }
            let now = Date()
            for i in data.items.indices where data.items[i].projectId == id {
                data.items[i].trashedAt = now
            }
            if data.projects.isEmpty { data.projects.append(Project(name: "Inbox")) }
        }
    }

    func projectName(_ id: UUID) -> String {
        data.projects.first(where: { $0.id == id })?.name ?? "已删除"
    }

    // MARK: - 事项

    @discardableResult
    func addItem(title: String, projectId: UUID, dueAt: Date?) -> UUID? {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        let item = TodoItem(projectId: projectId, title: clean, dueAt: dueAt)
        mutate { data.items.append(item) }
        return item.id
    }

    func setTitle(id: UUID, title: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        mutate {
            if let i = data.items.firstIndex(where: { $0.id == id }) { data.items[i].title = clean }
        }
    }

    func setDue(id: UUID, dueAt: Date?) {
        mutate {
            if let i = data.items.firstIndex(where: { $0.id == id }) { data.items[i].dueAt = dueAt }
        }
    }

    func setProject(id: UUID, projectId: UUID) {
        mutate {
            if let i = data.items.firstIndex(where: { $0.id == id }) { data.items[i].projectId = projectId }
        }
    }

    func toggleDone(_ id: UUID) {
        mutate {
            if let i = data.items.firstIndex(where: { $0.id == id }) {
                data.items[i].doneAt = data.items[i].doneAt == nil ? Date() : nil
            }
        }
    }

    func trash(_ id: UUID) {
        mutate {
            if let i = data.items.firstIndex(where: { $0.id == id }) { data.items[i].trashedAt = Date() }
        }
    }

    func untrash(_ id: UUID) {
        mutate {
            if let i = data.items.firstIndex(where: { $0.id == id }) { data.items[i].trashedAt = nil }
        }
    }

    func purge(_ id: UUID) {
        mutate { data.items.removeAll { $0.id == id } }
    }

    func emptyTrash() {
        mutate { data.items.removeAll { $0.trashedAt != nil } }
    }

    // MARK: - 查询

    func activeItems(_ projectId: UUID?) -> [TodoItem] {
        data.items
            .filter { $0.doneAt == nil && $0.trashedAt == nil && (projectId == nil || $0.projectId == projectId) }
            .sorted { a, b in
                if let da = a.dueAt, let db = b.dueAt { return da < db }
                if a.dueAt != nil { return true }
                if b.dueAt != nil { return false }
                return a.createdAt > b.createdAt
            }
    }

    func completedItems(_ projectId: UUID?) -> [TodoItem] {
        data.items
            .filter { $0.doneAt != nil && $0.trashedAt == nil && (projectId == nil || $0.projectId == projectId) }
            .sorted { ($0.doneAt ?? .distantPast) > ($1.doneAt ?? .distantPast) }
    }

    func trashedItems() -> [TodoItem] {
        data.items
            .filter { $0.trashedAt != nil }
            .sorted { ($0.trashedAt ?? .distantPast) > ($1.trashedAt ?? .distantPast) }
    }

    func activeCount(_ projectId: UUID?) -> Int {
        data.items.filter { $0.doneAt == nil && $0.trashedAt == nil && (projectId == nil || $0.projectId == projectId) }.count
    }
}
