import SwiftUI

struct ActivityWatchView: View {
    @ObservedObject var store: ActivityWatchStore
    let en: Bool
    @State private var selection: UUID?
    @State private var reference: UUID?
    @State private var comparing = false

    private func t(_ zh: String, _ english: String) -> String { en ? english : zh }

    private func duration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
    }

    private func peak(_ report: WatchReport) -> String {
        report.peak.map(memory) ?? "—"
    }

    private func memory(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .memory)
    }

    private func delta<T: Comparable & AdditiveArithmetic>(_ a: T, _ b: T, format: (T) -> String) -> String {
        guard a != b else { return "±0" }
        return b > a ? "+" + format(b - a) : "−" + format(a - b)
    }

    private func pressure(_ report: WatchReport) -> String {
        guard report.pressureCoverage > 0 else { return "—" }
        return duration(report.pressured)
    }

    private func outcome(_ report: WatchReport) -> String {
        switch report.end {
        case nil: return t("跟踪中", "Watching")
        case .exited: return t("进程已退出，结果未知", "Exited, result unknown")
        case .replaced: return t("PID 已被复用，结果未知", "PID reused, result unknown")
        case .unavailable: return t("失去访问权限或进程已退出", "Lost access or exited")
        case .stopped: return t("已手动停止跟踪", "Watch stopped")
        }
    }

    private func title(_ report: WatchReport) -> String {
        let time = report.began.formatted(date: .abbreviated, time: .standard)
        return "\(report.name) · PID \(report.root.pid) · \(time)"
    }

    private func summary(_ report: WatchReport) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 16) {
                Label(duration(report.elapsed), systemImage: "stopwatch")
                Label(t("峰值 ", "Peak ") + peak(report), systemImage: "memorychip")
                Label(t("内存压力偏高 ", "Elevated pressure ") + pressure(report), systemImage: "gauge.with.dots.needle.50percent")
            }.monospacedDigit().fontWeight(.medium)
            let count = String(report.samples)
            let time = duration(report.pressureCoverage)
            Text(outcome(report) + " · " + t("\(count) 次采样 · 压力观测覆盖 \(time)", "\(count) samples · Pressure observed for \(time)"))
                .font(.caption).foregroundStyle(.secondary)
            if report.partial || report.samples < 2 || report.elapsed - report.pressureCoverage > 4 {
                Text(t("部分进程或时段缺少数据，峰值与压力时长仅供参考。", "Limited sampling. Some processes or intervals may be missing."))
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func live(_ report: WatchReport) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(report.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Text("PID " + String(report.root.pid)).foregroundStyle(.secondary)
                Spacer()
                Toggle(t("防休眠", "Keep awake"), isOn: Binding(
                    get: { report.awakeUntil != nil },
                    set: { store.setAwake(report.id, enabled: $0) }
                )).toggleStyle(.switch).controlSize(.small)
                Button(t("停止跟踪", "Stop watching")) { store.stop(report.id) }.controlSize(.small)
            }
            summary(report)
            if report.quietSeconds >= 600 {
                Label(t("连续十分钟未观测到 CPU 或磁盘活动，可能在等待输入或网络响应。", "No observed CPU or disk activity for ten minutes. Check for input or network waits."),
                      systemImage: "hourglass").foregroundStyle(.orange).font(.callout)
            }
            if let deadline = report.awakeUntil {
                let time = deadline.formatted(date: .omitted, time: .shortened)
                Text(t("跟踪结束自动解除防休眠，最晚 \(time) 解除。", "Keep Awake ends with this watch or at \(time), whichever comes first."))
                    .foregroundStyle(.secondary).font(.caption)
            }
        }
    }

    @ViewBuilder private func ports(_ report: WatchReport) -> some View {
        if let residual = report.residual {
            let info = residual.keys.sorted().flatMap { pid in
                residual[pid, default: []].sorted().map { (pid: pid, port: $0) }
            }
            if info.isEmpty {
                Text(t("结束时未发现已观察到的子进程仍在监听新增端口。", "No new listeners found on observed children at the end."))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                let details = info.prefix(12).map { "PID \($0.pid) → \($0.port)" }.joined(separator: " · ")
                Text(t("结束时子进程仍在监听的新增端口  ", "New ports still open at the end  ") + details + (info.count > 12 ? " …" : ""))
                    .foregroundStyle(.orange).textSelection(.enabled).font(.callout)
                if let show = store.showPort {
                    Menu(t("查看当前占用", "Show current owner")) {
                        ForEach(Set(info.map(\.port)).sorted(), id: \.self) { port in
                            Button("TCP " + String(port)) { show(port) }
                        }
                    }.fixedSize().controlSize(.small)
                }
            }
        } else if report.end != .stopped {
            Text(t("端口信息不足。", "Listener data unavailable.")).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func choose(_ report: WatchReport, excluding other: UUID?, selection: Binding<UUID?>) -> some View {
        Menu {
            ForEach(store.reports.filter { $0.id != other }) { option in
                Button(title(option)) { selection.wrappedValue = option.id }
            }
        } label: {
            Text(title(report)).lineLimit(1).truncationMode(.middle)
        }.frame(maxWidth: .infinity)
    }

    private func comparison(_ a: WatchReport, _ b: WatchReport) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 6) {
            GridRow {
                Text(t("观测值", "Metric")).foregroundStyle(.secondary)
                Text("A").fontWeight(.semibold)
                Text("B").fontWeight(.semibold)
                Text("B − A").foregroundStyle(.secondary)
            }
            GridRow {
                Text(t("跟踪时长", "Observed")); Text(duration(a.elapsed)); Text(duration(b.elapsed))
                Text(delta(a.elapsed.rounded(), b.elapsed.rounded(), format: duration))
            }
            GridRow {
                Text(t("进程组内存峰值", "Peak memory")); Text(peak(a)); Text(peak(b))
                if let x = a.peak, let y = b.peak { Text(delta(x, y, format: memory)) } else { Text("—") }
            }
            GridRow {
                Text(t("整机压力偏高", "Elevated pressure")); Text(pressure(a)); Text(pressure(b))
                Text(a.pressureCoverage > 0 && b.pressureCoverage > 0
                     ? delta(a.pressured.rounded(), b.pressured.rounded(), format: duration) : "—")
            }
            GridRow { Text(t("压力观测覆盖", "Pressure coverage")); Text(duration(a.pressureCoverage)); Text(duration(b.pressureCoverage)) }
        }.monospacedDigit()
    }

    @ViewBuilder private var history: some View {
        if let a = store.reports.first(where: { $0.id == selection }) ?? store.reports.first {
            let remaining = store.reports.filter { $0.id != a.id }
            let b = remaining.first(where: { $0.id == reference }) ?? remaining.first
            HStack {
                Text(t("资源报告", "Reports")).fontWeight(.semibold)
                Text(String(store.reports.count) + "/12").foregroundStyle(.secondary)
                Spacer()
                if b != nil {
                    Toggle(t("对比", "Compare"), isOn: $comparing).toggleStyle(.button)
                        .onChange(of: comparing) { enabled in
                            if enabled { selection = a.id; reference = b?.id }
                        }
                }
                Button(t("清空报告", "Clear reports")) {
                    comparing = false
                    selection = nil
                    reference = nil
                    store.clear()
                }
            }.controlSize(.small)
            if comparing, let b {
                HStack { Text("A"); choose(a, excluding: nil, selection: $selection) }
                HStack { Text("B"); choose(b, excluding: a.id, selection: $reference) }
                comparison(a, b)
                Text(t("请对比同类任务。开始跟踪的时机、并发负载及缺失样本都会影响结果。", "Compare similar tasks. Start time, concurrent loads and missing samples affect results."))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                choose(a, excluding: nil, selection: $selection)
                summary(a)
                ports(a)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(t("任务跟踪", "Task watch"), systemImage: "stopwatch").font(.headline).foregroundStyle(.indigo)
            if let notice = store.notice { Text(notice).foregroundStyle(.orange) }
            ForEach(store.active) { report in
                Divider()
                live(report)
            }
            if !store.reports.isEmpty {
                Divider()
                history
            }
            Text(t("按进程跟踪，主进程退出即结束。关窗后继续每约 2 秒采样，防休眠最长 2 小时。最近 12 份报告仅保存在内存中。",
                   "Watches end on process exit. Sampling continues every ~2 s with the window closed. Keep Awake lasts up to 2 h. The last 12 reports stay in memory only."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.indigo.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
            .onChange(of: store.reports.first?.id) { _ in if !comparing { selection = nil } }
    }
}
