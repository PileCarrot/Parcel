import SwiftUI

struct BranchView: View {
    @EnvironmentObject private var store: ParcelStore
    @State private var editNode: BranchNode?
    @State private var zoom = 1.0
    @State private var offset = CGSize.zero
    @GestureState private var magnification = 1.0
    @GestureState private var pan = CGSize.zero
    @GestureState private var move: CGSize? = nil
    @State private var moving: UUID?
    private let nodeSide = 78.0
    private let verticalSpacing = 1.4
    private let connectorColor = Orbital.ink.opacity(0.46)
    private let connectorStroke = StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round)

    var body: some View {
        GeometryReader { geometry in
            let nodes = visibleNodes
            let scale = min(4, max(0.01, zoom * magnification))
            ZStack(alignment: .topLeading) {
                Orbital.paper
                    .gesture(DragGesture().updating($pan) { value, state, _ in
                        state = value.translation
                    }.onEnded {
                        offset.width += $0.translation.width
                        offset.height += $0.translation.height
                    })
                dotGrid(scale: scale).allowsHitTesting(false).accessibilityHidden(true)
                connections(nodes, scale: scale).allowsHitTesting(false).accessibilityHidden(true)
                ForEach(nodes) { node in
                    let point = position(node, scale: scale)
                    tile(node, scale: scale)
                        .position(point)
                        .onTapGesture { editNode = node }
                        .gesture(nodeDrag(node, scale: scale))
                }
                if nodes.isEmpty {
                    ContentUnavailableView("还没有步骤", systemImage: "point.3.connected.trianglepath.dotted",
                                           description: Text("分支图显示必须做任务拆出来的二级任务。在任务详情里给任务加二级任务后，它们会出现在这里。"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity).allowsHitTesting(false)
                }
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Button("适配全图", systemImage: "arrow.up.left.and.arrow.down.right") { fit(nodes, size: geometry.size) }
                            .buttonStyle(.bordered).padding()
                    }
                }
            }
            .clipped()
            .simultaneousGesture(MagnifyGesture().updating($magnification) { value, state, _ in
                state = value.magnification
            }.onEnded { zoom = min(4, max(0.01, zoom * $0.magnification)) })
            .onAppear { fit(nodes, size: geometry.size) }
        }
        .sheet(item: $editNode) { NodeEditor(node: $0) }
    }

    private var visibleNodes: [BranchNode] {
        let childIDs = Set(store.data.tasks.filter { $0.parentTaskID != nil }.map(\.id))
        let byID = Dictionary(uniqueKeysWithValues: store.data.nodes.map { ($0.id, $0) })
        return store.data.nodes.filter { node in
            guard let id = node.taskID, childIDs.contains(id) else { return false }
            var parentID = node.parentID
            while let id = parentID, let parent = byID[id] {
                if parent.collapsed { return false }
                parentID = parent.parentID
            }
            return true
        }
    }

    private func tile(_ node: BranchNode, scale: Double) -> some View {
        let task = store.data.tasks.first { $0.id == node.taskID }
        let appearance: (fill: Color, text: Color, status: String)
        if let task {
            if task.status == .done {
                appearance = (Color(white: 0.85), Orbital.ink, "已完成")
            } else if task.isOptional == true {
                appearance = (Color(white: 0.12), .white, "可选任务")
            } else if store.isBlocked(task) || task.earliest.map({ $0 > .now }) == true {
                appearance = (Color(white: 0.36), .white, "暂不可做")
            } else {
                appearance = (Orbital.orange, Orbital.ink, "现在可做")
            }
        } else {
            appearance = (Orbital.mint, Orbital.ink, "项目")
        }
        let title = task?.displayTitle ?? node.title
        return Text(title)
            .font(.system(size: max(2, 13 * scale), weight: .semibold))
            .multilineTextAlignment(.center)
            .lineLimit(4)
            .minimumScaleFactor(0.7)
            .padding(6 * scale)
            .frame(width: nodeSide * scale, height: nodeSide * scale)
            .foregroundStyle(appearance.text)
            .background(appearance.fill, in: RoundedRectangle(cornerRadius: 4 * scale))
            .overlay(RoundedRectangle(cornerRadius: 4 * scale).strokeBorder(Orbital.ink.opacity(0.24)))
            .accessibilityLabel("\(title)，\(appearance.status)\(node.collapsed ? "，已折叠" : "")")
            .accessibilityAddTraits(.isButton)
    }

    private func dotGrid(scale: Double) -> some View {
        Canvas { context, size in
            let step = max(9, 17 * scale)
            let phaseX = (offset.width + pan.width).truncatingRemainder(dividingBy: step)
            let phaseY = (offset.height + pan.height).truncatingRemainder(dividingBy: step)
            let dots = Path { path in
                for x in stride(from: phaseX, to: size.width, by: step) {
                    for y in stride(from: phaseY, to: size.height, by: step) {
                        path.addEllipse(in: CGRect(x: x, y: y, width: 1.4, height: 1.4))
                    }
                }
            }
            context.fill(dots, with: .color(Orbital.ink.opacity(0.23)))
        }
    }

    private func position(_ node: BranchNode, scale: Double) -> CGPoint {
        let drag = moving == node.id ? move ?? .zero : .zero
        return CGPoint(x: node.x * scale + offset.width + pan.width + drag.width,
                       y: node.y * verticalSpacing * scale + offset.height + pan.height + drag.height)
    }

    private func connections(_ nodes: [BranchNode], scale: Double) -> some View {
        let byID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        let byTask = Dictionary(uniqueKeysWithValues: nodes.compactMap { node in node.taskID.map { ($0, node) } })
        let tasks = Dictionary(uniqueKeysWithValues: store.data.tasks.map { ($0.id, $0) })
        return Canvas { context, _ in
            var lines = Path()
            for node in nodes {
                if let id = node.parentID, let parent = byID[id], parent.taskID != nil {
                    lines.addPath(connector(from: parent, to: node, scale: scale))
                }
                if let id = node.taskID, let task = tasks[id] {
                    for dependency in task.dependencies {
                        if let from = byTask[dependency] {
                            lines.addPath(connector(from: from, to: node, scale: scale))
                        }
                    }
                }
            }
            context.stroke(lines, with: .color(connectorColor), style: connectorStroke)
        }
    }

    private func connector(from: BranchNode, to: BranchNode, scale: Double) -> Path {
        let source = position(from, scale: scale)
        let target = position(to, scale: scale)
        let horizontal = abs(target.x - source.x) > abs(target.y - source.y)
        let distance = horizontal ? target.x - source.x : target.y - source.y
        let edge = nodeSide * scale / 2
        let gap = abs(distance) - 2 * edge
        guard gap > 2 else { return Path() }
        let sign = distance > 0 ? 1.0 : -1.0
        let direction = horizontal ? CGVector(dx: sign, dy: 0) : CGVector(dx: 0, dy: sign)
        let start = CGPoint(x: source.x + direction.dx * edge, y: source.y + direction.dy * edge)
        let end = CGPoint(x: target.x - direction.dx * edge, y: target.y - direction.dy * edge)
        let midpoint = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        let head = 6.0
        let base = CGPoint(x: end.x - direction.dx * head, y: end.y - direction.dy * head)
        return Path { path in
            path.move(to: start)
            if start.x != end.x && start.y != end.y {
                let first = horizontal ? CGPoint(x: midpoint.x, y: start.y) : CGPoint(x: start.x, y: midpoint.y)
                let second = horizontal ? CGPoint(x: midpoint.x, y: end.y) : CGPoint(x: end.x, y: midpoint.y)
                let cross = horizontal ? abs(end.y - start.y) : abs(end.x - start.x)
                let radius = min(8, gap / 3, cross / 2)
                path.addArc(tangent1End: first, tangent2End: second, radius: radius)
                path.addArc(tangent1End: second, tangent2End: end, radius: radius)
            }
            path.addLine(to: end)
            path.move(to: CGPoint(x: base.x - direction.dy * head / 2, y: base.y + direction.dx * head / 2))
            path.addLine(to: end)
            path.addLine(to: CGPoint(x: base.x + direction.dy * head / 2, y: base.y - direction.dx * head / 2))
        }
    }

    private func nodeDrag(_ node: BranchNode, scale: Double) -> some Gesture {
        LongPressGesture(minimumDuration: 0.35).onEnded { _ in moving = node.id }
            .sequenced(before: DragGesture(minimumDistance: 0))
            .updating($move) { value, state, _ in
                if case .second(true, let drag) = value { state = drag?.translation }
            }
            .onEnded { value in
                defer { moving = nil }
                guard case .second(true, let drag?) = value else { return }
                store.change { data in
                    guard let index = data.nodes.firstIndex(where: { $0.id == node.id }) else { return }
                    data.nodes[index].x += drag.translation.width / scale
                    data.nodes[index].y += drag.translation.height / (scale * verticalSpacing)
                }
            }
    }

    private func fit(_ nodes: [BranchNode], size: CGSize) {
        guard let minX = nodes.map(\.x).min(), let maxX = nodes.map(\.x).max(),
              let minY = nodes.map(\.y).min(), let maxY = nodes.map(\.y).max() else { return }
        zoom = max(0.01, min(1.5, (size.width - 24) / (maxX - minX + nodeSide), (size.height - 72) / ((maxY - minY) * verticalSpacing + nodeSide)))
        offset = CGSize(width: size.width / 2 - (minX + maxX) / 2 * zoom,
                        height: (size.height - 48) / 2 - (minY + maxY) / 2 * verticalSpacing * zoom)
    }


}

struct NodeEditor: View {
    @EnvironmentObject private var store: ParcelStore
    @Environment(\.dismiss) private var dismiss
    @State var node: BranchNode
    @State private var deleting = false
    @State private var taskDraft: WorkTask?

    var body: some View {
        NavigationStack {
            Form {
                if node.taskID == nil { TextField("项目名称", text: $node.title) }
                Picker("上级节点", selection: $node.parentID) {
                    Text("根节点").tag(UUID?.none)
                    ForEach(store.data.nodes.filter { $0.id != node.id }) { Text($0.title).tag(Optional($0.id)) }
                }
                Toggle("折叠分支", isOn: $node.collapsed)
                if let task = store.data.tasks.first(where: { $0.id == node.taskID }) {
                    Button("编辑任务") { taskDraft = task }
                }
                if node.taskID == nil, store.data.nodes.contains(where: { $0.id == node.id }) {
                    Button("删除项目", role: .destructive) { deleting = true }
                        .disabled(store.data.active?.projectID == node.id)
                }
            }
            .navigationTitle("节点详情").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        if store.change({
                            if let index = $0.nodes.firstIndex(where: { $0.id == node.id }) { $0.nodes[index] = node }
                            else { $0.nodes.append(node) }
                        }) { dismiss() }
                    }.disabled(node.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .sheet(item: $taskDraft) { TaskEditor(task: $0) }
            .confirmationDialog("删除项目？", isPresented: $deleting, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    if store.change({ data in
                        data.nodes.removeAll { $0.id == node.id }
                        for index in data.nodes.indices where data.nodes[index].parentID == node.id {
                            data.nodes[index].parentID = node.parentID
                        }
                        for index in data.tasks.indices where data.tasks[index].projectID == node.id {
                            data.tasks[index].projectID = nil
                        }
                    }) { dismiss() }
                }
            }
        }
    }
}
