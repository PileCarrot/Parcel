import SwiftUI
import UniformTypeIdentifiers

struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var bytes: Data
    init(bytes: Data) { self.bytes = bytes }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else {
            throw DataError.invalid("无法读取备份文件")
        }
        self.bytes = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}

struct SettingsView: View {
    @EnvironmentObject private var store: ParcelStore
    @State private var settings = Settings()
    @State private var exporting = false
    @State private var importing = false
    @State private var document: BackupDocument?
    @State private var backup: ParcelData?
    @State private var confirm = false

    var body: some View {
        Form {
            Section("番茄钟") {
                Stepper("专注 \(settings.work) 分钟", value: $settings.work, in: 1...180)
                Stepper("短休 \(settings.rest) 分钟", value: $settings.rest, in: 1...180)
                Stepper("长休 \(settings.longRest) 分钟", value: $settings.longRest, in: 1...180)
            }
            Section("排程") {
                DatePicker("每天开始", selection: time($settings.availableFrom), displayedComponents: .hourAndMinute)
                DatePicker("每天结束", selection: time($settings.availableUntil), displayedComponents: .hourAndMinute)
                Stepper("休息间隔 \(settings.breakMinutes) 分钟", value: $settings.breakMinutes, in: 0...120)
                Picker("优先匹配精力", selection: $settings.preferredEnergy) {
                    ForEach(Energy.allCases, id: \.self) { Text($0.rawValue) }
                }
                Button("保存设置") { store.change { $0.settings = settings } }
                    .disabled(settings == store.data.settings || settings.availableFrom >= settings.availableUntil)
            }
            Section("备份") {
                Button("导出备份") {
                    do {
                        document = BackupDocument(bytes: try store.data.encoded())
                        exporting = true
                    } catch { store.error = error.localizedDescription }
                }.disabled(!store.canEdit)
                Button("导入备份") { importing = true }
            }
        }
        .navigationTitle("设置")
        .onAppear { settings = store.data.settings }
        .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: "Parcel-Mobile") {
            if case .failure(let error) = $0 { store.error = error.localizedDescription }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) {
            switch $0 {
            case .success(let url):
                backup = store.readBackup(url)
                confirm = backup != nil
            case .failure(let error): store.error = error.localizedDescription
            }
        }
        .confirmationDialog("用备份替换当前数据？", isPresented: $confirm, titleVisibility: .visible) {
            Button("恢复备份", role: .destructive) {
                if let backup { store.restore(backup); settings = store.data.settings }
                backup = nil
            }
            Button("取消", role: .cancel) { backup = nil }
        } message: {
            if let backup {
                Text("\(backup.tasks.count) 项任务 · \(backup.events.count) 个事件 · \(backup.records.count) 条记录")
            }
        }
    }

    private func time(_ minutes: Binding<Int>) -> Binding<Date> {
        Binding(get: {
            Calendar.current.date(bySettingHour: minutes.wrappedValue / 60, minute: minutes.wrappedValue % 60,
                                  second: 0, of: .now) ?? .now
        }, set: {
            let components = Calendar.current.dateComponents([.hour, .minute], from: $0)
            minutes.wrappedValue = (components.hour ?? 0) * 60 + (components.minute ?? 0)
        })
    }
}
