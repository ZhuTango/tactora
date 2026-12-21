import SwiftUI

@MainActor
struct ProxyRecordingButton: View {
    @ObservedObject var activity: ProxyActivity
    let running: Bool
    @State private var failed = false
    @State private var showNotice = false

    private func t(_ zh: String, _ en: String) -> String { AppLanguage.english ? en : zh }

    var body: some View {
        HStack(spacing: 6) {
            if activity.storageError {
                Button { failed = true } label: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }.buttonStyle(.borderless).help(t("记录已停止", "Recording stopped"))
            }
            Button {
                if activity.saving { activity.endSaving() } else { showNotice = true }
            } label: {
                if activity.saving {
                    Label(t("停止记录", "Stop recording"), systemImage: "stop.circle.fill").foregroundStyle(.red)
                } else {
                    Label(t("记录明细…", "Record…"), systemImage: "record.circle")
                }
            }.disabled(!running && !activity.saving)
        }
        .alert(t("录制连接与日志明细？", "Record connection and log details?"), isPresented: $showNotice) {
            Button(t("选择新文件…", "Choose a new file…")) { save() }
            Button(t("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(t("仅记录接下来的活动。文件会包含应用名、主机、IP、节点和日志。请存放在安全位置。切换到其他页面后仍会记录，达到 10 MB 或停止内核时自动结束。",
                   "Future activity may contain app names, hosts, IP addresses, nodes and logs. Store it privately. Recording continues across pages until you stop it, the file reaches 10 MB, or the core stops."))
        }
        .alert(t("无法继续记录", "Recording unavailable"), isPresented: $failed) {
            Button(t("好", "OK")) {}
        } message: {
            Text(t("请检查磁盘空间和文件权限。文件达到 10 MB 时会自动停止，请选择新的文件名。",
                   "Check free space and permissions. Files stop at 10 MB. Choose a new filename to continue."))
        }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Tactora-activity-\(Int(Date().timeIntervalSince1970)).jsonl"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try activity.beginSaving(to: url) }
        catch { failed = true }
    }
}

@MainActor
struct ProxyLogsPage: View {
    @ObservedObject private var model: ProxyModel
    @ObservedObject private var activity: ProxyActivity
    @State private var query = ""
    @State private var level = ""
    @State private var frozen: [ProxyLog]?

    init(model: ProxyModel) {
        self.model = model
        self.activity = model.activity
    }

    private func t(_ zh: String, _ en: String) -> String { AppLanguage.english ? en : zh }

    var body: some View {
        let events = (frozen ?? activity.logs).filter { $0.matches(level: level, query: query) }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField(t("搜索日志", "Search logs"), text: $query).textFieldStyle(.roundedBorder)
                Picker("", selection: $level) {
                    Text(t("全部级别", "All levels")).tag("")
                    Text(t("错误", "Error")).tag("error")
                    Text(t("警告", "Warning")).tag("warning")
                    Text(t("信息", "Info")).tag("info")
                    Text(t("调试", "Debug")).tag("debug")
                }.labelsHidden().frame(width: 114)
                Button { frozen = frozen == nil ? activity.logs : nil } label: {
                    Image(systemName: frozen == nil ? "pause.fill" : "play.fill")
                }.help(frozen == nil ? t("暂停滚动", "Pause updates") : t("继续滚动", "Resume updates"))
                    .disabled(!model.running)
                Button { activity.clear(); frozen = nil } label: { Image(systemName: "trash") }
                    .help(t("清空内存日志", "Clear in-memory logs"))
                ProxyRecordingButton(activity: activity, running: model.running)
            }
            HStack {
                if !model.running {
                    Label(t("内核未运行", "Core stopped"), systemImage: "stop.circle")
                } else if frozen != nil {
                    Label(t("显示已暂停，后台继续接收", "Display paused, still receiving"), systemImage: "pause.circle")
                } else if activity.reconnecting {
                    Label(t("等待日志流重新连接", "Reconnecting to log stream"), systemImage: "arrow.clockwise")
                } else {
                    Label(t("实时日志", "Live logs"), systemImage: "waveform").foregroundStyle(.blue)
                }
                Spacer()
                Text(t("显示 \(events.count) 条", "\(events.count) shown")).monospacedDigit()
            }.font(.callout).foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(events.reversed()) { event in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(event.date, style: .time).foregroundStyle(.secondary).monospacedDigit()
                            Text(event.level.uppercased()).foregroundStyle(color(event.level))
                                .fontWeight(.semibold).frame(width: 58, alignment: .leading)
                            Text(verbatim: event.message).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }.font(.system(.callout, design: .monospaced)).padding(10)
                        Divider()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity)
            .overlay {
                if events.isEmpty {
                    Text(!model.running ? t("启动内核后可查看日志", "Start the core to see logs") :
                         (query.isEmpty && level.isEmpty ? t("等待新的内核日志", "Waiting for core events") :
                                                          t("没有匹配的日志", "No matching logs")))
                        .foregroundStyle(.secondary)
                }
            }
            .background(.background, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.primary.opacity(0.09)))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            Text(activity.saving ? t("正在保存连接和日志。停止记录后文件会保留。", "Saving connections and logs. The file remains after stopping.") :
                 t("最近 \(ProxyActivity.capacity) 条日志仅保存在内存中。清空不会删除已保存的文件。",
                   "Latest \(ProxyActivity.capacity) logs in memory only. Clearing them does not delete saved files."))
                .font(.caption).foregroundStyle(.secondary)
        }
        .onChange(of: model.api.map(ObjectIdentifier.init)) { _ in frozen = nil }
    }

    private func color(_ level: String) -> Color {
        switch level {
        case "error": return .red
        case "warning": return .orange
        case "info": return .blue
        default: return .secondary
        }
    }
}
