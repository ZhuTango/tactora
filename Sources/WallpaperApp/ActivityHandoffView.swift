import SwiftUI

struct ActivityHandoffView: View {
    let en: Bool
    let enabled: Bool
    let tasks: [DevelopmentTask]
    let readings: [CodexReading]

    private func t(_ zh: String, _ english: String) -> String { en ? english : zh }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(t("Codex 交接与项目用量", "Codex handoff & project usage"), systemImage: "list.bullet.rectangle")
                .font(.headline)
            if !enabled {
                Text(t("在监控设置的「数据与隐私」中开启 Codex 本地日志，查看最近一轮结果和项目用量。",
                       "Enable local Codex logs in Data & Privacy to see recent turns and usage."))
                    .foregroundColor(.secondary)
            } else {
                let projects = ActivityHandoffProject.groups(readings)
                Text(t("最近 24 小时内最多 6 份日志的片段，每 30 秒刷新。只合计可核实的用量和完整时长，缓存已计入输入。端口按目录匹配，不代表由本轮启动。",
                       "Slices of up to 6 logs from the last 24h, refreshed every 30s. Known usage and complete durations only. Input includes cached tokens. Ports match the folder, not a specific turn."))
                    .foregroundColor(.secondary).font(.caption).fixedSize(horizontal: false, vertical: true)
                if projects.isEmpty {
                    Text(t("暂无可核实的本地事件。", "No verifiable local events yet.")).foregroundColor(.secondary)
                }
                ForEach(projects.prefix(12), id: \.directory) { project in
                    card(project)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
    }

    private func card(_ project: ActivityHandoffProject) -> some View {
        let durations = project.turns.compactMap(\.duration)
        let usages = project.turns.compactMap(\.usage)
        let total = usages.reduce(ActivityHandoffUsage(), +)
        let ports = project.ports(tasks)
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                if let directory = project.directory {
                    Button { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: directory) } label: {
                        Label((directory as NSString).abbreviatingWithTildeInPath, systemImage: "folder")
                            .lineLimit(1).truncationMode(.middle)
                    }.buttonStyle(.link).help(directory)
                } else {
                    Text(t("项目未知", "Unknown project")).foregroundColor(.secondary)
                }
                Spacer()
                if !durations.isEmpty {
                    Text(t("累计用时 ", "Total time ") + elapsed(durations.reduce(0, +)))
                }
            }
            if usages.isEmpty {
                Text(t("Token 用量未知", "Token usage unknown")).foregroundColor(.secondary)
            } else {
                Text(t("输入 ", "Input ") + total.input.formatted() + t("  ·  其中缓存 ", "  ·  Cached ") +
                     total.cached.formatted() + t("  ·  输出 ", "  ·  Output ") + total.output.formatted() + " tokens")
            }
            if !ports.isEmpty {
                Text(t("同目录监听端口  ", "Listening in this folder  ") + ports.prefix(8).map { ":\($0)" }.joined(separator: "  "))
                    .foregroundColor(.secondary)
            }
            Divider()
            if let latest = project.turns.first { row(latest) }
            if project.turns.count > 1 {
                DisclosureGroup(t("较早记录（最多 5 条）", "Earlier records (up to 5)")) {
                    ForEach(1..<min(project.turns.count, 6), id: \.self) { index in
                        row(project.turns[index])
                    }
                }.font(.callout)
            }
        }.monospacedDigit().padding(12).background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    }

    private func elapsed(_ seconds: TimeInterval) -> String {
        let value = Int(seconds)
        return String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
    }

    private func row(_ turn: ActivityHandoffTurn) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(turn.last, style: .time).foregroundColor(.secondary)
                switch turn.outcome {
                case .completed: Text(t("本轮已结束", "Turn ended"))
                case .aborted: Text(t("本轮已中止", "Turn aborted")).foregroundColor(.orange)
                case .open:
                    Text(turn.pendingQuestion ? t("有提问未见回复", "Question with no observed reply") :
                            t("未见结束事件", "No end event observed"))
                }
                if turn.partial { Text(t("片段", "Partial")).font(.caption).foregroundColor(.secondary) }
                if let duration = turn.duration { Text(elapsed(duration)).foregroundColor(.secondary) }
                Spacer()
                if let usage = turn.usage {
                    Text((usage.input + usage.output).formatted() + " tokens").foregroundColor(.secondary)
                }
            }
            if let wait = turn.questionWait {
                Text(t("提问等待合计 ", "Combined question wait ") + elapsed(wait)).font(.caption).foregroundColor(.secondary)
            }
            if turn.testsOK + turn.testsFailed > 0 {
                Text(t("测试命令退出码为 0 的有 \(turn.testsOK) 次，非 0 的有 \(turn.testsFailed) 次",
                       "Test commands with zero exit code \(turn.testsOK) · non-zero \(turn.testsFailed)"))
                    .font(.callout).foregroundColor(turn.testsFailed == 0 ? Color.secondary : Color.orange)
            } else {
                Text(t("测试结果未知", "Test result unknown")).font(.caption).foregroundColor(.secondary)
            }
            if turn.retry {
                Label(t("同一命令连续至少 3 次以相同非零码退出，建议检查重试原因。",
                        "The same command returned the same non-zero code at least 3 times in a row. Review retries."),
                      systemImage: "exclamationmark.triangle").foregroundColor(.orange).font(.callout)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
