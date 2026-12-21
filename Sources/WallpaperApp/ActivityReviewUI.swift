import SwiftUI

enum ReviewMode: Int, CaseIterable {
    case incident, change, tasks, question
    func title(_ en: Bool) -> String {
        (en ? ["Recent slowdown", "Before & after", "Watched tasks", "Ask about this Mac"] :
            ["卡顿回看", "观察效果", "任务报告", "本机问诊"])[rawValue]
    }
}

struct ReviewPanel: View {
    @ObservedObject var model: ActivityModel
    let en: Bool
    private func t(_ zh: String, _ english: String) -> String { en ? english : zh }
    private var review: ActivityReview { model.review }
    private func time(_ value: Date) -> String { value.formatted(date: .omitted, time: .standard) }
    private func percent(_ value: Double?) -> String { value.map { String(format: "%.1f%%", $0 * 100) } ?? "—" }
    private func temp(_ value: Double?) -> String { value.map { String(format: "%.1f °C", $0) } ?? "—" }
    private func pressure(_ raw: Int32) -> String {
        switch raw {
        case 1: return t("正常","Normal")
        case 2: return t("较高","High")
        case 4: return t("严重","Critical")
        default: return t("未知","Unknown")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("", selection: $model.reviewMode) {
                ForEach(ReviewMode.allCases, id: \.self) { mode in Text(mode.title(en)).tag(mode) }
            }.labelsHidden().pickerStyle(.segmented).fixedSize()
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch model.reviewMode {
                    case .tasks:
                        HStack {
                            Button(t("选择进程", "Choose process")) { model.query = ""; model.tab = .apps }
                            Button(t("从项目选择", "Choose from projects")) { model.query = ""; model.projectPage = 0; model.tab = .development }
                            Text(t("点进程旁的眼睛图标开始跟踪。", "Use the eye button next to a process.")).foregroundStyle(.secondary)
                        }
                        ActivityWatchView(store: model.watch, en: en)
                    case .question: questions
                    case .incident, .change:
                        if !model.recording {
                            Label(t("历史记录已关闭，无法回看或对比。", "History is off. Review and comparisons are unavailable."), systemImage: "clock.badge.exclamationmark")
                            Button(t("前往趋势", "Open Trends")) { model.tab = .history }
                        } else if model.reviewMode == .incident { incident } else { changes }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 8)
            }.id(model.reviewMode)
        }.padding(16)
    }

    @ViewBuilder private var incident: some View {
        HStack {
            Label(review.incident == nil ? t("最近两分钟", "Last two minutes") : t("标记前两分钟", "Before marker"), systemImage: "waveform.path.ecg").font(.headline)
            Spacer()
            Button(t("标记刚才卡了", "Mark a slowdown")) { model.review.mark(Date()) }
            if review.incident != nil {
                if let date = review.recovered { Text(t("恢复于 ", "Recovered ") + time(date)) }
                else { Button(t("已恢复", "Recovered")) { model.review.recover(Date()) } }
                Button(t("回到实时", "Live")) { model.review.unmark() }
            }
        }
        let pair = review.incident ?? ReviewPair(points: review.points, end: model.sampledAt ?? Date())
        comparison(pair)
        if review.incident == nil, let base = ReviewBaseline(model.records, now: Date()) {
            Label(t("本时段 CPU 峰值 ", "Current CPU peak ") + percent(base.current) +
                  t(" · 近期 ", " · Last ") + String(base.count) + t(" 个五分钟时段的峰值中位数 ", " five-minute peaks, median ") + percent(base.median) +
                  (base.elevated ? t(" · 明显偏高", " · Elevated") : ""), systemImage: "chart.line.uptrend.xyaxis")
                .foregroundStyle(base.elevated ? Color.orange : Color.secondary)
        }
        if review.incident == nil, let last = model.records.last, !pair.usable && Date().timeIntervalSince(last.date) < 300 {
            Text(t("补充参考 · 当前五分钟内的 CPU 峰值 ", "Context · Current five-minute CPU peak ") + percent(last.cpu) + " · " + (last.leader ?? "—"))
        }
    }

    @ViewBuilder private var changes: some View {
        if let start = review.observation {
            HStack {
                Label((review.target ?? t("整机", "System")) + " · " + time(start), systemImage: "timer").font(.headline)
                Spacer()
                Button(review.watching ? t("取消观察","Cancel") : t("清除结果","Clear")) { model.review.cancel() }
            }
            if let pair = review.comparison { comparison(pair) }
            else {
                let elapsed = min(60, max(0, (model.sampledAt ?? start).timeIntervalSince(start)))
                ProgressView(value: elapsed, total: 60)
                Text(t("请现在手动调整应用。将对比标记前后各一分钟，关窗后仍会采样。", "Make the change now. Sampling continues for one minute even if you close this window."))
                Text(String(format: "%.0f / 60 s", elapsed)).foregroundStyle(.secondary)
            }
        } else {
            Text(t("先观察一分钟，再点开始并手动调整应用。方寸会比较操作前后的整机指标。", "Let a minute of samples accumulate, then start and make your change. Compare system metrics before and after."))
            Button(t("开始观察 60 秒", "Observe for 60 seconds")) { model.review.observe(nil, now: Date()) }.buttonStyle(.borderedProminent)
            if !ReviewPair(points: review.points, end: Date()).second.continuous {
                Text(t("操作前的样本还不够连续，可先保持窗口打开一分钟。","Baseline incomplete. Keep this window open for a minute first.")).foregroundStyle(.orange)
            }
        }
    }

    private func column(_ value: ReviewInterval) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(time(value.start) + " – " + time(value.end)).font(.headline)
            HStack { Text(t("CPU 均值 / 峰值","CPU avg / peak")); Spacer(); Text(percent(value.cpu) + " / " + percent(value.peak?.cpu)) }
            HStack { Text(t("最高内存压力","Peak pressure")); Spacer(); Text(pressure(value.pressure)) }
            HStack { Text(t("最高温度","Peak temperature")); Spacer(); Text(temp(value.heat)) }
            HStack { Text(t("末次 Swap 占用","Last swap used")); Spacer(); Text(value.swap.map { monitorBytes(Double($0)) } ?? "—") }
            HStack { Text(t("交换读写","Swap I/O")); Spacer(); Text(value.swapRate.map { monitorBytes($0) + "/s" } ?? "—") }
            if let peak = value.peak, let name = peak.leader {
                Button { model.openApp(name) } label: {
                    Text(t("峰值时领先 · ", "Peak leader · ") + name + String(format: "  %.1f%%", peak.leaderCPU)).lineLimit(1)
                }.buttonStyle(.link)
            }
            if let (name, growth) = value.growth {
                Text(t("内存增长 · ", "Memory growth · ") + name + "  +" + monitorBytes(Double(growth))).lineLimit(1).help(t("首尾样本内存前 24 名中同名合计增长最多的应用", "Largest growth by name among apps in both top 24 samples"))
            }
            Text(String(value.points.count) + t(" 次采样", " samples")).foregroundStyle(.secondary).font(.caption)
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder private func comparison(_ pair: ReviewPair) -> some View {
        HStack(alignment: .top, spacing: 12) { column(pair.first); column(pair.second) }
        if pair.usable, let a = pair.first.cpu, let b = pair.second.cpu {
            let diff = (b - a) * 100
            Text(String(format: t("CPU 均值变化 %+.1f 个百分点", "Mean CPU change %+.1f percentage points"), diff)
                 + t(" · 内存压力 ", " · Pressure ") + pressure(pair.first.pressure) + " → " + pressure(pair.second.pressure)).font(.headline)
            if pair.second.pressure >= 2 {
                Text(t("内存压力偏高。查看增长中的应用，等当前任务结束后再观察一分钟。", "Memory pressure was elevated. Review growing apps and check again after the task finishes."))
            } else if (pair.second.peak?.cpu ?? 0) >= 0.85 {
                Text(t("出现高 CPU 样本，可点击峰值应用查看当前占用。", "High CPU sample. Open the peak leader to check its current load."))
            } else {
                Text(t("没有持续卡顿的充分证据。短时尖峰或未采样的时段仍可能影响体验。", "No conclusive evidence of a sustained slowdown. Brief spikes may be missed."))
            }
        } else {
            Label(t("采样不足或间隔过长，仅展示已有读数，无法判断变化。", "Sparse or missing samples. Readings only, no comparison."), systemImage: "clock").foregroundStyle(.orange)
        }
        Text(t("应用 CPU 每核 100%。内存增量取首尾均在前 24 名的同名应用。并发任务会影响结果，相关性不能证明原因。",
               "App CPU is per core. Memory growth compares names in both top 24 samples. Concurrent work can affect these readings.")).font(.caption).foregroundStyle(.secondary)
    }

    @State private var question = ""
    @State private var route: MonitorQuestion = .lag
    @State private var isAI = false
    @State private var request: UUID?
    @State private var pending: Task<Void,Never>?
    private func ask() {
        guard !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        pending?.cancel()
        let id = UUID(), input = question
        request = id
        pending = Task { @MainActor in
            let answer = await MonitorIntent.resolve(input)
            guard !Task.isCancelled, request == id else { return }
            route = answer.0; isAI = answer.1; request = nil
        }
    }
    private func cancel() { pending?.cancel(); pending = nil; request = nil }
    @ViewBuilder private var questions: some View {
        HStack {
            TextField(t("询问这台 Mac 的性能…", "Ask about this Mac…"), text: $question).textFieldStyle(.roundedBorder)
                .onSubmit { ask() }.onChange(of: question) { value in if value.count > 240 { question = String(value.prefix(240)) } }
            if request != nil { ProgressView().controlSize(.small); Button(t("取消","Cancel")) { cancel() } }
            else { Button(t("分析", "Analyze")) { ask() }.buttonStyle(.borderedProminent) }
        }.onDisappear { cancel() }
        HStack {
            ForEach(MonitorQuestion.allCases.filter { $0 != .unknown }, id: \.self) { kind in
                Button(kind.title(en)) { cancel(); route = kind; isAI = false }
            }
        }.controlSize(.small)
        Text(t("按需使用 Apple 设备端模型理解问题，不可用时使用本机规则。读数与建议由本机采样生成。", "Apple’s on-device model routes questions when available. Local rules provide the fallback and all evidence.")).font(.caption).foregroundStyle(.secondary)
        Divider()
        Label(route.title(en) + (isAI ? t(" · 设备端 AI", " · On-device AI") : t(" · 本机规则", " · Local rules")), systemImage: "sparkles").font(.headline)
        answer
    }
    @ViewBuilder private var answer: some View {
        let sample = model.latest
        switch route {
        case .unknown:
            Text(t("无法匹配这个问题，请选择上面的分析项。","Choose a supported question above."))
        case .project:
            let loads = ProjectLoad.grouped(sample.tasks)
            if loads.isEmpty { Text(t("暂未识别项目，等待下一次采样。","Waiting for project samples.")) }
            ForEach(loads.prefix(5)) { load in
                HStack {
                    Text((load.id as NSString).lastPathComponent).lineLimit(1).help(load.id)
                    Spacer()
                    Text(String(format:"CPU %.1f%%", load.cpu))
                    Text(monitorBytes(Double(load.memory)))
                    Text(String(load.agents) + " AI")
                }
            }
            Text(t("按当前工作目录汇总可识别的进程，按 CPU 排序。仅代表实时占用。","Live usage by known working directory, sorted by CPU."))
            Button(t("查看交接与消耗", "Handoff & usage")) { model.projectPage = 1; model.tab = .development }
        case .lag:
            if model.recording { incident }
            else { Text(t("未开启历史记录，无法回看。","History is off. No replay available.")) }
        case .memory, .model:
            let used = sample.memory.map { monitorBytes($0 * Double(ProcessInfo.processInfo.physicalMemory)) } ?? "—"
            Text(t("内存压力 ", "Pressure ") + pressure(sample.pressure) + t(" · 已用 ", " · Used ") + used + " · Swap " + (sample.hardware.swap.map { monitorBytes(Double($0)) } ?? "—"))
            if route == .memory {
                Text(t("macOS 可能保留缓存和换出页。观察压力与交换读写是否回落，比只看 Swap 占用更有用。","macOS can retain cache and swapped pages. Check pressure and swap I/O together."))
                Button(t("观察效果", "Before & after")) { model.reviewMode = .change }
            } else {
                Text(sample.pressure >= 2 ? t("压力偏高，建议等当前任务结束后再加载。","Pressure is high. Wait for the current work to finish.") :
                     t("仅凭剩余内存无法保证模型能运行。比较权重、上下文长度和实测峰值，先尝试小模型。","Free memory alone cannot guarantee a fit. Compare weights, context and observed peaks. Start small."))
                Button(t("本地模型实测","Local benchmark")) { model.projectPage = 2; model.tab = .development }
            }
        case .heat:
            let today = model.records.filter { Calendar.current.isDateInToday($0.date) && $0.temperature != nil }
            let hot = today.max { ($0.temperature ?? 0) < ($1.temperature ?? 0) }
            Text(t("当前 ", "Now ") + temp(sample.thermal.temperature) + t(" · 今日记录峰值 ", " · Recorded peak today ") + temp(hot?.temperature))
            if let hot {
                Text(time(hot.date) + t(" 起的五分钟内 CPU 峰值 ", " · Five-minute CPU peak ") + percent(hot.cpu) + " · " + (hot.leader ?? "—"))
            }
            Text(t("CPU 与温度峰值可能不同时发生。检查同一时段的负载，任务结束后再看温度。","CPU and temperature peaks may be at different times. Check load in Trends and recheck after the task."))
            Button(t("查看趋势", "Open Trends")) { model.tab = .history }
        }
    }
}
