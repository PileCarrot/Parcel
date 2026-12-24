import SwiftUI

extension TaskScope {
    /// How the task page remembers what was open.
    var key: String {
        switch self {
        case .today: "today"
        case .due: "due"
        case .all: "all"
        case .list(let id): "list:" + id.uuidString
        case .category(let name): "category:" + name
        }
    }

    init?(_ key: String) {
        switch key {
        case "today": self = .today
        case "due": self = .due
        case "all": self = .all
        case let key where key.hasPrefix("list:"):
            guard let id = UUID(uuidString: String(key.dropFirst(5))) else { return nil }
            self = .list(id)
        case let key where key.hasPrefix("category:"): self = .category(String(key.dropFirst(9)))
        default: return nil
        }
    }
}

/// Lists and 大类. `slim` is the strip: short names, and only what isn't inside a list.
struct TaskSidebar: View, Equatable {
    @EnvironmentObject private var store: ParcelStore
    let slim: Bool
    let scope: TaskScope
    let select: (TaskScope) -> Void
    @Binding var sheet: TaskSheet?

    nonisolated static func == (a: Self, b: Self) -> Bool { a.slim == b.slim && a.scope == b.scope }

    static let background = Color(red: 0.92, green: 0.90, blue: 0.85)

    var body: some View {
        let data = store.data
        let rows = data.sidebarRows(folded: slim)
        List {
            line(.today, "今天", short: "今天")
            line(.due, "有截止的", short: "截止")
            line(.all, "全部", short: "全部")
            if slim {
                Rectangle().fill(Orbital.ink.opacity(0.15)).frame(width: 34, height: 1).frame(maxWidth: .infinity).modifier(SidebarLine())
            } else {
                Text("列表和大类").font(.caption).foregroundStyle(.secondary).padding(.leading, 10).padding(.top, 6).modifier(SidebarLine())
            }
            ForEach(rows, id: \.self) { row in
                switch row {
                case .list(let id):
                    let first = data.categories?.first { $0.listID == id }
                    let name = data.lists?.first { $0.id == id }?.name ?? ""
                    line(.list(id), name, short: name.railLabel, colour: first.map { data.settings.color(for: $0.name) } ?? .gray, bold: true)
                case .category(let name):
                    line(.category(name), name, short: name.railLabel, colour: data.settings.color(for: name),
                         inside: data.info(name).listID != nil)
                }
            }
            // Long-press and drag. A 大类 joins the list it lands under.
            .onMove { source, destination in
                guard let from = source.first else { return }
                store.change { $0.moveSidebar(folded: slim, from: from, to: destination) }
            }
            if !slim {
                addButton("新增大类") {
                    var list: UUID?
                    switch scope {
                    case .list(let id): list = id
                    case .category(let name): list = data.info(name).listID
                    default: break
                    }
                    sheet = .category(nil, list: list)
                }
                addButton("新增列表") { sheet = .list(nil) }
            }
            Button { sheet = .done } label: { label("已完成", short: "完成", colour: nil, count: 0) }
                .buttonStyle(.plain).modifier(SidebarLine())
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollIndicators(.hidden)
        .environment(\.defaultMinListRowHeight, 10)
        .contentMargins(.vertical, 6, for: .scrollContent)
        .contentMargins(.bottom, 40, for: .scrollContent)
        .background(Self.background)
    }

    private func addButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: "plus").font(.subheadline).frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                .padding(.leading, 10).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(.secondary).modifier(SidebarLine())
    }

    private func line(_ target: TaskScope, _ name: String, short: String, colour: CategoryColor? = nil,
                      bold: Bool = false, inside: Bool = false) -> some View {
        // The strip shows no numbers, so it needn't count.
        let count = slim ? 0 : store.data.sections(target).reduce(0) { $0 + $1.tasks.filter { !store.data.isDone($0) }.count }
        return Button { select(target) } label: {
            label(name, short: short, colour: colour, count: count, bold: bold, inside: inside)
                .background(scope == target ? Color.white : .clear, in: RoundedRectangle(cornerRadius: 13))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(scope == target ? .isSelected : [])
        .modifier(SidebarLine())
    }

    private func label(_ name: String, short: String, colour: CategoryColor?, count: Int, bold: Bool = false, inside: Bool = false) -> some View {
        HStack(spacing: 8) {
            if inside {
                Circle().fill(colour?.accent ?? .gray).frame(width: 10, height: 10).padding(.leading, 12)
            } else {
                Text(short).font(.system(size: 15, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                    .frame(width: 44, height: 32)
                    .background(colour?.tint ?? Color.white.opacity(0.7), in: RoundedRectangle(cornerRadius: 10))
            }
            if !slim {
                // The tile already says a two-character name.
                Text(name == short && !inside ? "" : name).font(bold ? .subheadline.weight(.semibold) : .subheadline).lineLimit(1)
                Spacer(minLength: 0)
                if count > 0 { Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            }
        }
        .padding(.horizontal, slim ? 0 : 8)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: slim ? .center : .leading)
        .contentShape(Rectangle())
    }
}

private struct SidebarLine: ViewModifier {
    func body(content: Content) -> some View {
        content
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 1, leading: 4, bottom: 1, trailing: 4))
    }
}

/// Slides the sidebar out (to the right) and back. It only begins on a sideways pull that can do something, so
/// scrolling and, while the sidebar is in, swiping a task left for 编辑 / 删除 work as usual.
struct SidePan: UIGestureRecognizerRepresentable {
    let isOpen: Bool
    let changed: (CGFloat) -> Void
    let ended: (CGFloat) -> Void

    init(isOpen: Bool, changed: @escaping (CGFloat) -> Void, ended: @escaping (CGFloat) -> Void) {
        self.isOpen = isOpen
        self.changed = changed
        self.ended = ended
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isOpen = false

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y) * 1.2 && (isOpen ? velocity.x < 0 : velocity.x > 0)
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        context.coordinator.isOpen = isOpen
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.isOpen = isOpen
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed: changed(recognizer.translation(in: recognizer.view).x)
        case .ended: ended(recognizer.velocity(in: recognizer.view).x)
        case .cancelled, .failed: ended(0)
        default: break
        }
    }
}
