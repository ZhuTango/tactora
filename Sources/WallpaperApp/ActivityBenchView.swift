import SwiftUI
import UniformTypeIdentifiers

@MainActor final class BenchStore: ObservableObject {
    static let shared = BenchStore()
    @Published var models: [BenchModel] = []
    @Published var selected: BenchModel?
    @Published var results: [BenchResult] = []
    @Published var reference: UUID?
    @Published var issue: BenchIssue?
    @Published private(set) var loading = false
    private var task: Task<Void, Never>?

    func cancel() {
        task?.cancel()
        task = nil
        loading = false
    }

    func clear() {
        results = []
        reference = nil
        issue = nil
    }

    func add(_ result: BenchResult) {
        reference = results.first?.id
        results = [result] + results.prefix(5)
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !loading else { return }
        loading = true
        issue = nil
        task = Task {
            do {
                try await operation()
            } catch {
                guard !Task.isCancelled else { return }
                if let known = error as? BenchIssue { issue = known }
                else if let failure = error as? URLError { issue = failure.code == .timedOut ? .timeout : .unavailable }
                else { issue = .invalid }
            }
            guard !Task.isCancelled else { return }
            loading = false
            task = nil
        }
    }

    func reload() {
        perform {
            self.models = []
            self.selected = nil
            let items = try await BenchClient().models()
            try Task.checkCancellation()
            self.models = items
            self.selected = items.first
        }
    }

    func measure() {
        guard let model = selected else { return }
        perform {
            let result = try await BenchClient().run(model)
            try Task.checkCancellation()
            self.add(result)
        }
    }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            self.perform {
                let result: BenchResult
                do { result = try await BenchResult.readFile(url) }
                catch let issue as BenchIssue { throw issue }
                catch is DecodingError { throw BenchIssue.invalid }
                catch { throw BenchIssue.unreadable }
                try Task.checkCancellation()
                self.add(result)
            }
        }
    }
}

@MainActor struct ActivityBenchView: View {
    let en: Bool
    @ObservedObject private var store = BenchStore.shared

    private func t(_ zh: String, _ english: String) -> String { en ? english : zh }

    private func message(_ issue: BenchIssue) -> String {
        switch issue {
        case .noModels: return t("未找到本地 GGUF 模型。可导入已有结果。", "No local GGUF models found. You can import a previous result.")
        case .unavailable: return t("无法访问本机 Ollama 或请求被拒绝。请检查服务与模型。", "Local Ollama is unavailable or refused the request. Check the service and model.")
        case .invalid: return t("结果不完整或格式不符。需要 Ollama 的最终生成统计。", "Missing or invalid final Ollama generation metrics.")
        case .notLocal: return t("无法确认是选定的本地模型，已停止。", "Stopped because the selected local model could not be verified.")
        case .busy: return t("内存压力过高，已停止测试。", "Test stopped due to memory pressure.")
        case .timeout: return t("请求超时，已停止。", "Request timed out.")
        case .unreadable: return t("无法读取所选文件。", "Cannot read the selected file.")
        case .tooLarge: return t("数据超出 2 MB 限制。", "Data exceeds the 2 MB limit.")
        }
    }

    private func seconds(_ value: Double?) -> String {
        value.map { String(format: "%.2f s", $0) } ?? "—"
    }

    private func bytes(_ value: Double?) -> String {
        value.map { String(format: "%.2f GiB", $0 / 1_073_741_824) } ?? "—"
    }

    private func pressure(_ value: Int32?) -> String {
        switch value {
        case 1: return t("正常", "normal")
        case 2: return t("较高", "high")
        case 4: return t("严重", "critical")
        default: return "—"
        }
    }

    private func details(_ result: BenchResult) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(result.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                if let quantization = result.quantization { Text(quantization).foregroundStyle(.secondary) }
                Spacer()
                if result.imported { Text(t("导入", "Imported")) }
                if let warm = result.warm {
                    Text(warm ? t("运行前已加载", "Already loaded") : t("运行前未加载", "Not loaded before run"))
                }
                Text(String(format: "%.2f tok/s", result.rate)).monospacedDigit().fontWeight(.semibold)
            }
            Text(t("首个输出 ", "First output ") + seconds(result.first) +
                 t(" · 加载 ", " · Load ") + seconds(result.load) +
                 t(" · 输入 / 生成 ", " · Input / generated ") +
                 (result.promptTokens.map(String.init) ?? "—") + " / \(result.tokens) tokens")
            if let metrics = result.memory {
                Text(t("整机内存 起始 → 峰值 ", "Mac memory start → peak ") + bytes(metrics.initial) + " → " +
                     bytes(metrics.peak) + t(" · 最高压力 ", " · Worst pressure ") + pressure(metrics.pressure) +
                     t(" · \(metrics.samples) 次采样", " · \(metrics.samples) samples"))
            }
        }.font(.callout).padding(10).background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private var comparison: some View {
        if let current = store.results.first {
            details(current)
            if store.results.count > 1 {
                Picker(t("对比", "Compare with"), selection: $store.reference) {
                    ForEach(Array(store.results.dropFirst().enumerated()), id: \.element.id) { offset, item in
                        Text("#\(store.results.count - offset - 1)  " + item.name + String(format: " · %.2f tok/s", item.rate))
                            .tag(Optional(item.id))
                    }
                }
                if let other = store.results.first(where: { $0.id == store.reference }) {
                    details(other)
                    Text(t("本次相对对照组 ", "Current vs reference ") +
                         String(format: "%+.2f tok/s", current.rate - other.rate))
                        .fontWeight(.medium)
                    Text(t("模型、输入长度、加载状态或后台负载不同会影响对比。整机内存包含其他应用。", "Model, input length, loading and background activity affect comparisons. Memory includes other apps."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Text(t("仅在内存中保留最近 6 次统计。", "Only the latest 6 results are kept in memory."))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(t("清空结果", "Clear results")) { store.clear() }.disabled(store.loading)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(t("本地模型性能对比", "Local model benchmarks"), systemImage: "speedometer").font(.headline)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Button(t("读取本地模型", "List local models")) { store.reload() }.disabled(store.loading)
                    Text("Ollama · 127.0.0.1:11434").foregroundStyle(.secondary)
                    Spacer()
                    if store.loading {
                        ProgressView().controlSize(.small)
                        Button(t("取消", "Cancel")) { store.cancel() }
                    }
                }
                Text(t("只连接本机 Ollama。测试会加载模型，用固定数数提示生成最多 64 个 token。模型可能在测试后继续占用内存。", "Uses local Ollama. The test loads a model and generates up to 64 tokens with a fixed counting prompt. The model may remain in memory."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !store.models.isEmpty {
                    HStack {
                        Picker(t("模型", "Model"), selection: $store.selected) {
                            ForEach(store.models) { model in
                                Text(model.name + " · " + model.quantization + " · " + bytes(Double(model.size)))
                                    .lineLimit(1).truncationMode(.middle).tag(Optional(model))
                            }
                        }
                        Button(t("开始测试", "Run test")) { store.measure() }
                            .disabled(store.selected == nil)
                    }.disabled(store.loading)
                }
                Divider()
                HStack(spacing: 12) {
                    Button(t("导入结果…", "Import result…")) { store.chooseFile() }.disabled(store.loading)
                    Text(t("可导入 Ollama /api/generate 返回的单条最终 JSON（最大 2 MB）。仅提取模型名和统计，缺失数据以横线显示。", "Import one final JSON object from Ollama /api/generate (2 MB max). Only the model name and metrics are retained. Dashes indicate missing data."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.padding(12).background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            if let issue = store.issue {
                Text(message(issue)).font(.callout).foregroundStyle(.orange)
            }
            if store.results.isEmpty {
                Label(t("运行两次测试，比较首个输出延迟、生成速度、整机内存与压力。", "Run twice to compare first output, speed, Mac memory and pressure."), systemImage: "chart.bar")
                    .foregroundStyle(.secondary)
            } else {
                comparison
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
        .onDisappear { store.cancel() }
    }
}
