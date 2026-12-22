import SwiftUI

private extension IMESkin {
    @MainActor var title: String {
        switch self {
        case .system: return imeText("随系统", "System")
        case .changli: return imeText("长离 · 焰羽", "Changli")
        case .bamboo: return imeText("竹露", "Bamboo")
        case .ocean: return imeText("晴海", "Sky")
        case .sakura: return imeText("樱雪", "Sakura")
        case .twilight: return imeText("星夜", "Dusk")
        }
    }
}

/// SwiftUI owns this wrapper's frame. Only an actual content change can
/// rebuild the AppKit buttons. Sizing must never mutate the live hierarchy.
private final class IMEPreviewHost: NSView {
    let candidate = IMECandidateView()
    var rendered: IMEPreviewContent?
    override var intrinsicContentSize: NSSize { candidate.frame.size }
}

private struct IMEPreviewContent: Equatable {
    let style: IMEAppearance
    let mode: IMEMode
    let selection: Int
    let english: Bool
    let width: CGFloat
}

private struct IMEPreview: NSViewRepresentable {
    let style: IMEAppearance
    let mode: IMEMode
    let width: CGFloat
    @Binding var selection: Int

    func makeNSView(context: Context) -> IMEPreviewHost {
        let host = IMEPreviewHost()
        host.addSubview(host.candidate)
        return host
    }

    func updateNSView(_ host: IMEPreviewHost, context: Context) {
        let view = host.candidate
        view.onSelect = { selection = $0 }
        let content = IMEPreviewContent(style: style, mode: mode, selection: selection,
                                        english: AppLanguage.english, width: width)
        guard host.rendered != content else { return }
        host.rendered = content
        let oldSize = view.frame.size
        let header: String
        switch mode {
        case .light: header = imeText("轻量 · 雾凇拼音", "Light · Rime Ice")
        case .smart: header = imeText("智能 · 万象拼音", "Smart · Wanxiang")
        case .ai: header = imeText("AI · 本地助手", "AI · Local assistant")
        }
        let samples = ["长离", "常理", "厂里", "昌黎", "常例", "常礼", "长立", "场里", "长利"]
        let newSize = view.render(words: Array(samples.prefix(style.pageSize)), highlighted: min(selection, style.pageSize - 1),
                           header: header, page: imeText("第 1 页", "Page 1"),
                           hint: mode == .ai ? style.aiShortcuts.hint(english: AppLanguage.english) : "",
                           style: style, available: NSSize(width: width, height: 600))
        if newSize != oldSize { host.invalidateIntrinsicContentSize() }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: IMEPreviewHost, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }
}

struct IMEAppearanceSettings: View {
    @Binding var style: IMEAppearance
    let mode: IMEMode
    @State private var highlighted = 0
    @State private var previewWidth: CGFloat = 650

    private var defaultLayout: IMEAppearance {
        var layout = IMEAppearance()
        layout.aiShortcuts = style.aiShortcuts
        return layout
    }

    private func skinButton(_ skin: IMESkin) -> some View {
        let palette = IMEPalette(skin)
        let selected = skin == style.skin
        return Button {
            style.skin = skin
        } label: {
            VStack(spacing: 5) {
                ZStack(alignment: .leading) {
                    LinearGradient(colors: [Color(nsColor: palette.background), Color(nsColor: palette.end)],
                                   startPoint: .leading, endPoint: .trailing)
                    if skin == .changli, let image = IMECandidateView.portrait {
                        Image(nsImage: image).resizable().scaledToFill()
                            .frame(width: 51, height: 40).clipped()
                            .mask(LinearGradient(colors: [.clear, .black, .black, .black],
                                                 startPoint: .leading, endPoint: .trailing))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    HStack(spacing: 5) {
                        Text("方").font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Color(nsColor: palette.selected))
                            .frame(width: 27, height: 26)
                            .background(Color(nsColor: palette.highlight), in: RoundedRectangle(cornerRadius: 6))
                        if skin != .changli {
                            Text("寸").foregroundStyle(Color(nsColor: palette.text)).font(.system(size: 15))
                        }
                    }.padding(.leading, 7)
                }
                .frame(height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.primary.opacity(0.14)))
                .padding(3)
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
                Text(skin.title).font(.callout.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.primary : .secondary).lineLimit(1)
            }.frame(maxWidth: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(skin.title)
        .accessibilityIdentifier("ime.skin." + skin.rawValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var geometry: some View {
        HStack(spacing: 15) {
            Picker(imeText("每页", "Per page"), selection: $style.pageSize) {
                ForEach(3...9, id: \.self) { Text(String($0)).tag($0) }
            }
            .fixedSize().accessibilityIdentifier("ime.pageSize")
            Picker(imeText("每行最多", "Per row"), selection: $style.perRow) {
                ForEach(1...style.pageSize, id: \.self) { Text(String($0)).tag($0) }
            }
            .fixedSize().accessibilityIdentifier("ime.perRow")
            Stepper(value: $style.fontSize, in: 13...26) {
                Text(imeText("字号 \(style.fontSize)", "Size \(style.fontSize)")).monospacedDigit()
            }
            .fixedSize().accessibilityIdentifier("ime.fontSize")
            Spacer(minLength: 0)
            Picker(imeText("间距", "Spacing"), selection: $style.spacing) {
                Text(imeText("紧凑", "Tight")).tag(IMESpacing.compact)
                Text(imeText("标准", "Normal")).tag(IMESpacing.regular)
                Text(imeText("宽松", "Wide")).tag(IMESpacing.spacious)
            }
            .fixedSize().accessibilityIdentifier("ime.spacing")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(imeText("候选窗", "Candidate window"), systemImage: "paintpalette").fontWeight(.semibold)
                Text(imeText("点选预览中的候选词可切换高亮", "Click a sample word to preview selection"))
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(imeText("恢复默认", "Reset")) { style = defaultLayout; highlighted = 0 }
                    .disabled(style == defaultLayout && highlighted == 0)
                    .accessibilityIdentifier("ime.resetAppearance")
            }
            HStack(spacing: 10) { ForEach(IMESkin.allCases, id: \.self) { skinButton($0) } }
            IMEPreview(style: style, mode: mode, width: previewWidth, selection: $highlighted)
                .shadow(color: .black.opacity(0.16), radius: 5, y: 2)
                .padding(.vertical, 12).frame(maxWidth: .infinity, minHeight: 88)
                .background(.black.opacity(0.065), in: RoundedRectangle(cornerRadius: 10))
                .background {
                    GeometryReader { proxy in
                        let width = max(120, min(700, floor(proxy.size.width) - 16))
                        Color.clear.onAppear { previewWidth = width }
                            .onChange(of: width) { previewWidth = $0 }
                    }
                }
            geometry
            HStack(spacing: 18) {
                Toggle(imeText("显示序号", "Numbers"), isOn: $style.showNumbers)
                Toggle(imeText("显示模式和页码", "Mode and page"), isOn: $style.showHeader)
                if style.skin == .changli {
                    Toggle(imeText("长离插画", "Changli artwork"), isOn: $style.showPortrait)
                        .accessibilityIdentifier("ime.portrait")
                }
            }
            Divider()
            HStack(spacing: 18) {
                Toggle(imeText("< > 换行", "< > Move by row"), isOn: $style.anglePaging)
                    .accessibilityIdentifier("ime.anglePaging")
                Toggle(imeText(", . 翻页", ", . Page"), isOn: $style.commaPaging)
                    .accessibilityIdentifier("ime.commaPaging")
                Toggle(imeText("- = 翻页", "- = Page"), isOn: $style.equalsPaging)
                    .accessibilityIdentifier("ime.equalsPaging")
            }
            Text(imeText("组词时按 Shift 加逗号或句号换行，越过首行或末行会翻页。长词会提前折行。",
                         "While composing, Shift with comma or period moves by row and across pages. Long words wrap early."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .toggleStyle(.checkbox)
    }
}
