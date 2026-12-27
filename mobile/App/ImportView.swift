import SwiftUI
import UniformTypeIdentifiers

/// + › 导入: pick a JSON or CSV file, see what it holds, then add it. The format guide can be copied or
/// saved, to hand to the user's own AI.
struct ImportView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: ParcelStore
    @State private var picking = false
    @State private var fileName = ""
    @State private var result: TaskImport?
    @State private var failure: String?
    @State private var copied = false
    @State private var clearing = false
    @State private var cleared: String?
    @State private var undoing = false

    var body: some View {
        NavigationStack {
            Form {
                if let result {
                    preview(result)
                } else {
                    Section {
                        Button("选择文件（JSON 或 CSV）", systemImage: "doc.badge.plus") { picking = true }
                    } footer: {
                        Text("导入只会新增，不会删改已有内容。已经有的同名任务会跳过，同一个文件导入两次不会重复。")
                    }
                    if let failure {
                        Section("没能导入「\(fileName)」") {
                            Text(failure).foregroundStyle(Orbital.orange)
                        }
                    }
                    if let last = store.data.lastImport() {
                        Section {
                            Button("撤销上一次导入", systemImage: "arrow.uturn.backward") { undoing = true }
                        } footer: {
                            Text("上一次导入在 \(last.date.formatted(.dateTime.month().day().hour().minute().locale(Locale(identifier: "zh_CN"))))。会删掉那次加进来、之后没改过也没开始的 \(Self.counts(last))。改过、勾过或开始做的会保留。")
                        }
                        .confirmationDialog("撤销上一次导入？", isPresented: $undoing, titleVisibility: .visible) {
                            Button("删掉 \(Self.counts(last))", role: .destructive, action: undo)
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("删掉后不能恢复。")
                        }
                    }
                    Section {
                        let count = store.data.unstartedTasks().count
                        Button("清空未开始的任务", systemImage: "trash", role: .destructive) { clearing = true }
                            .disabled(count == 0 && (store.data.planItems ?? []).allSatisfy(\.done))
                    } footer: {
                        Text(cleared ?? "重新导入前用：删掉还没开始的任务（现在有 \(store.data.unstartedTasks().count) 个）。做过、计时过、留过言或已完成的任务会保留，项目里有一步做过，整个项目都保留。")
                    }
                    .confirmationDialog("清空未开始的任务？", isPresented: $clearing, titleVisibility: .visible) {
                        Button("只清空任务", role: .destructive) { clear(plans: false) }
                        Button("清空任务和没勾的计划、目标", role: .destructive) { clear(plans: true) }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("删掉后不能撤销。")
                    }
                    Section {
                        Button(copied ? "已复制" : "复制格式说明", systemImage: copied ? "checkmark" : "doc.on.doc") {
                            UIPasteboard.general.string = TaskImport.guide(for: store.data)
                            copied = true
                        }
                        if let guide = Self.file("Parcel 导入格式.md", TaskImport.guide(for: store.data)) {
                            ShareLink(item: guide) { Label("保存或发送格式说明", systemImage: "square.and.arrow.up") }
                        }
                        if let sample = Self.file("Parcel 示例.json", TaskImport.sample) {
                            ShareLink(item: sample) { Label("保存示例文件", systemImage: "curlybraces") }
                        }
                    } header: {
                        Text("让你的 AI 帮你生成")
                    } footer: {
                        Text("格式说明里带着你现在的列表和大类名字。把它发给 Claude、ChatGPT 等，再跟它说说你的待办、课表和目标，让它生成 JSON 文件，存到「文件」里再回来导入。")
                    }
                }
            }
            .navigationTitle("导入").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                if let result, !result.isEmpty {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("导入") { apply(result) }
                    }
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.json, .commaSeparatedText, .plainText]) { picked in
                switch picked {
                case .success(let url): read(url)
                case .failure(let error): failure = error.localizedDescription
                }
            }
        }
    }

    @ViewBuilder
    private func preview(_ result: TaskImport) -> some View {
        Section {
            LabeledContent("任务", value: "\(result.tasks.count) 个")
            LabeledContent("固定事件", value: "\(result.events.count) 个")
            LabeledContent("计划和目标", value: "\(result.plans.count) 条")
            if !result.categories.isEmpty { LabeledContent("新的大类", value: "\(result.categories.count) 个") }
        } header: {
            Text(fileName).textCase(nil)
        } footer: {
            if result.isEmpty { Text("文件里的内容 App 里都已经有了，没有要新增的。") }
            else { Text("确认没问题，点右上角「导入」。") }
        }
        if !result.categories.isEmpty {
            Section("新的大类") {
                ForEach(result.categories, id: \.info.name) { item in
                    LabeledContent(item.info.name, value: [item.list, item.info.type.label].compactMap { $0 }.joined(separator: " · "))
                }
            }
        }
        if !result.tasks.isEmpty {
            Section("任务") {
                ForEach(result.tasks) { task in
                    let isStep = task.parentTaskID != nil
                    VStack(alignment: .leading, spacing: 2) {
                        Text(task.title).font(isStep ? .subheadline : .body)
                        Text(detail(task)).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.leading, isStep ? 20 : 0)
                }
            }
        }
        if !result.events.isEmpty {
            Section("固定事件") {
                ForEach(result.events) { event in
                    LabeledContent(event.title, value: PlanEntry.dayTime(event.start))
                }
            }
        }
        if !result.plans.isEmpty {
            Section("计划和目标") {
                ForEach(Array(result.plans.enumerated()), id: \.offset) { _, plan in
                    LabeledContent(plan.text, value: plan.scope.label)
                }
            }
        }
        if !result.skipped.isEmpty {
            Section("已经有了，跳过") {
                Text(result.skipped.joined(separator: "、")).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        Section {
            Button("换一个文件") { self.result = nil; picking = true }
        }
    }

    static func counts(_ last: ParcelData.LastImport) -> String {
        var parts: [String] = []
        if !last.tasks.isEmpty { parts.append("\(last.tasks.count) 个任务") }
        if !last.events.isEmpty { parts.append("\(last.events.count) 个固定事件") }
        if !last.plans.isEmpty { parts.append("\(last.plans.count) 条计划和目标") }
        return parts.joined(separator: "、")
    }

    private func undo() {
        var removed: ParcelData.LastImport?
        guard store.change({ removed = $0.undoLastImport() }), let removed else { return }
        cleared = "已撤销：删掉了 \(Self.counts(removed))。"
    }

    private func clear(plans: Bool) {
        var removed = (tasks: 0, plans: 0)
        guard store.change({ removed = $0.clearUnstarted(plans: plans) }) else { return }
        cleared = plans ? "删掉了 \(removed.tasks) 个任务和 \(removed.plans) 条计划、目标。" : "删掉了 \(removed.tasks) 个任务。"
    }

    private func detail(_ task: WorkTask) -> String {
        var parts = [task.category ?? TaskCategory.unsorted, "\(task.plannedPomodoros(work: store.data.settings.work)) 个番茄"]
        if let due = task.due { parts.append("截止 " + due.formatted(.dateTime.month().day())) }
        if task.isOptional == true { parts.append("想做") }
        return parts.joined(separator: " · ")
    }

    private func read(_ url: URL) {
        fileName = url.lastPathComponent
        failure = nil
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            let bytes = try Data(contentsOf: url)
            result = try TaskImport.read(bytes, name: url.lastPathComponent, into: store.data)
        } catch {
            result = nil
            failure = error.localizedDescription
        }
    }

    private func apply(_ result: TaskImport) {
        var dropped = 0
        if store.change(source: .import, { dropped = $0.apply(result) }) {
            if dropped > 0 { store.error = "有 \(dropped) 条计划因为那段时间已经满了，没有加进去。" }
            dismiss()
        }
    }

    /// A text file in the temporary folder, for sharing.
    static func file(_ name: String, _ text: String) -> URL? {
        let url = URL.temporaryDirectory.appending(path: name)
        do { try Data(text.utf8).write(to: url, options: .atomic); return url } catch { return nil }
    }
}
