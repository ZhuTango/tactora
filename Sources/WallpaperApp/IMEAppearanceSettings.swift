import SwiftUI

private extension IMESkin {
    var englishName: String {
        switch self {
        case .system: return "System"
        case .changli: return "Changli"
        case .bamboo: return "Kingfisher"
        case .ocean: return "Seabreeze"
        case .sakura: return "Sakura"
        case .twilight: return "Starfall"
        }
    }

    var symbol: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .changli: return "flame.fill"
        case .bamboo: return "leaf.fill"
        case .ocean: return "sailboat.fill"
        case .sakura: return "camera.macro"
        case .twilight: return "moon.stars.fill"
        }
    }

    @MainActor var title: String {
        if AppLanguage.english { return englishName }
        switch self {
        case .system: return "随系统"
        case .changli: return "长离"
        case .bamboo: return "竹露"
        case .ocean: return "晴海"
        case .sakura: return "樱雪"
        case .twilight: return "星夜"
        }
    }

    @MainActor var detail: String {
        switch self {
        case .system: return imeText("跟随 macOS 的外观与强调色", "Adapts to macOS appearance and accent color")
        case .changli: return imeText("鸣潮", "Wuthering Waves")
        case .bamboo: return imeText("水墨青竹，翠鸟停枝", "Ink on paper · a kingfisher among bamboo")
        case .ocean: return imeText("夏日木刻，白帆逐浪", "Woodblock print · a sail on summer waves")
        case .sakura: return imeText("和纸叠景，落樱如雪", "Layered paper · a flurry of petals")
        case .twilight: return imeText("星河之中，鲸跃新月", "Celestial illustration · a whale in flight")
        }
    }
}

private extension IMEChangli {
    @MainActor var title: String {
        switch self {
        case .portrait: return imeText("朱翎", "Vermilion")
        case .studio: return imeText("弈局", "Gambit")
        case .flame: return imeText("燎羽", "Phoenix")
        case .moon: return imeText("月下", "Moonlight")
        case .snow: return imeText("雪中", "First snow")
        }
    }
}

private final class IMEArtSurface: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    var art = IMEArtwork(.system, .flame)
    var banner = false

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let palette = IMEPalette(art.skin, art.variant)
        if !banner {
            palette.end.setFill()
            bounds.fill()
            art.draw(in: bounds, placement: .tile)
            return
        }
        let left = floor(bounds.width * 0.33)
        let rect = NSRect(x: left, y: 0, width: bounds.width - left, height: bounds.height)
        NSGradient(starting: palette.background, ending: palette.end)?.draw(
            from: .zero, to: NSPoint(x: left, y: 0), options: .drawsAfterEndingLocation)
        art.draw(in: rect, placement: .banner)
        let fade = NSGradient(colors: [palette.end, palette.end.withAlphaComponent(0.87),
                                       palette.end.withAlphaComponent(0)],
                              atLocations: [0, 0.24, 1], colorSpace: .sRGB)
        fade?.draw(in: NSRect(x: left - 1, y: 0, width: rect.width * 0.42, height: rect.height), angle: 0)
    }
}

private struct IMEArtImage: NSViewRepresentable {
    let art: IMEArtwork
    var banner = false
    func makeNSView(context: Context) -> IMEArtSurface { IMEArtSurface() }
    func updateNSView(_ view: IMEArtSurface, context: Context) {
        view.art = art
        view.banner = banner
        view.needsDisplay = true
    }
}

private struct IMEArtButton: View {
    let art: IMEArtwork
    let selected: Bool
    let label: String
    let identifier: String
    var miniature = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: miniature ? 8 : 11, style: .continuous)
        let accent = Color(nsColor: IMEPalette(art.skin, art.variant).accent)
        return Button(action: action) {
            VStack(spacing: 3) {
                IMEArtImage(art: art).allowsHitTesting(false)
                    .frame(height: miniature ? 34 : 64)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(.white.opacity(hover ? 0.76 : 0.16), lineWidth: 1))
                    .padding(3)
                    .overlay(shape.strokeBorder(selected ? (miniature ? accent : Color.primary) : .clear, lineWidth: 2))
                    .overlay(alignment: .topLeading) {
                        if selected && !miniature {
                            Image(systemName: "checkmark.circle.fill")
                                .symbolRenderingMode(.palette).foregroundStyle(.black, .white)
                                .font(.system(size: 15, weight: .semibold))
                                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                                .padding(8)
                        }
                    }
                if !miniature {
                    Text(label).font(.system(size: 12, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected || hover ? Color.primary : .secondary)
                        .lineLimit(1)
                }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct IMEGallery: View {
    @Binding var style: IMEAppearance
    @State private var loading = false
    @State private var artworkError = false
    @State private var expanded = false
    @State private var official: [IMEChangli] = []

    private var variants: [IMEChangli] { official + [.flame, .moon, .snow] }
    private var variant: IMEChangli { variants.contains(style.changli) ? style.changli : .flame }
    private var art: IMEArtwork { IMEArtwork(style.skin, variant) }
    private var palette: IMEPalette { IMEPalette(style.skin, variant) }
    private var title: String {
        style.skin == .changli ? "\(style.skin.title) · \(variant.title)" : style.skin.title
    }
    private var source: String {
        variant.officialFile == nil ? imeText("同人插画", "Fan art") : imeText("官网原画", "Official art")
    }

    private func loadArt() {
        loading = true
        Task {
            defer { loading = false }
            do {
                try await IMEOfficialArtwork.fetch()
                official = [.portrait, .studio]
                if style.skin == .changli { style.changli = .portrait }
            } catch { artworkError = true }
        }
    }

    private var choices: some View {
        HStack(spacing: 5) {
            ForEach(variants, id: \.self) { choice in
                IMEArtButton(art: IMEArtwork(.changli, choice), selected: choice == variant,
                             label: choice.title, identifier: "ime.art." + choice.rawValue, miniature: true) {
                    style.changli = choice
                }
                .frame(width: 51)
            }
            if official.count < 2 {
                Button(action: loadArt) {
                    if loading { ProgressView().controlSize(.small) }
                    else {
                        Label(imeText("载入官网原画", "Get official art"), systemImage: "arrow.down.circle")
                            .font(.callout.weight(.medium))
                    }
                }
                .buttonStyle(.plain)
                .disabled(loading)
                .help(imeText("从《鸣潮》官网下载两幅原画，约 3.2 MB", "Download two images from the Wuthering Waves website (3.2 MB)"))
                .accessibilityIdentifier("ime.official")
            }
        }
    }

    private var banner: some View {
        ZStack(alignment: .leading) {
            IMEArtImage(art: art, banner: true)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: style.skin.symbol)
                    Text((AppLanguage.english ? "Tactora" :
                            style.skin.englishName).uppercased()).tracking(2)
                    Rectangle().frame(width: 26, height: 0.7)
                }
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(Color(nsColor: palette.secondary))
                Text(title).font(AppLanguage.english ? .system(size: 29, weight: .semibold, design: .serif)
                                : .custom("Songti SC Bold", size: 31))
                    .tracking(AppLanguage.english ? 0.2 : 2)
                    .lineLimit(1).minimumScaleFactor(0.76)
                Text(style.skin == .changli ? "\(style.skin.detail)  /  \(source)" : style.skin.detail)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(nsColor: palette.secondary))
                if style.skin == .changli { choices.padding(.top, 2).padding(.leading, -3) }
            }
            .foregroundStyle(Color(nsColor: palette.text))
            .frame(width: 317, alignment: .leading)
            .padding(.leading, 24)
        }
        .frame(height: 176)
        .overlay(alignment: .topTrailing) {
            Button { expanded = true } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 28, height: 28).background(.black.opacity(0.46), in: Circle())
            }
            .buttonStyle(.plain).padding(12)
            .help(imeText("查看完整插画", "View full artwork"))
            .accessibilityLabel(imeText("查看完整插画", "View full artwork"))
            .accessibilityIdentifier("ime.expandArt")
        }
        .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous)
            .strokeBorder(Color(nsColor: palette.accent).opacity(0.32)))
        .sheet(isPresented: $expanded) {
            VStack(spacing: 14) {
                if let image = art.image(for: .banner) {
                    Image(nsImage: image).resizable().scaledToFit()
                        .frame(width: 660, height: 338).clipShape(RoundedRectangle(cornerRadius: 10))
                }
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.headline)
                        if style.skin == .changli {
                            Text(variant.officialFile != nil ? "© KURO GAMES" : imeText("非官方同人插画", "Unofficial fan art"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if style.skin == .changli { choices }
                    Spacer()
                    Button(imeText("完成", "Done")) { expanded = false }.keyboardShortcut(.cancelAction)
                }
            }.padding(20).frame(width: 700)
        }
        .alert(imeText("没有载入官网原画", "Could not load official artwork"), isPresented: $artworkError) {
            Button(imeText("好", "OK"), role: .cancel) {}
        } message: {
            Text(imeText("官网连接失败或原图已变更。仍可使用内置插画。",
                         "The site is unreachable or the files have changed. The built-in artwork is still available."))
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            banner
            HStack(spacing: 7) {
                ForEach(IMESkin.allCases, id: \.self) { skin in
                    IMEArtButton(art: IMEArtwork(skin, variant), selected: skin == style.skin,
                                 label: skin.title, identifier: "ime.skin." + skin.rawValue) {
                        style.skin = skin
                    }
                }
            }.padding(.horizontal, -3)
        }
        .onAppear {
            official = IMEChangli.allCases.filter {
                $0.officialFile != nil && IMEArtwork(.changli, $0).image(for: .tile) != nil
            }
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
        let samples: [String]
        switch style.skin {
        case .changli: samples = ["长离", "常理", "厂里", "昌黎", "常例", "常礼", "长立", "场里", "长利"]
        case .system: samples = ["方寸", "方村", "方存", "放存", "访村", "房村", "防存", "方", "放"]
        case .bamboo: samples = ["竹林", "朱琳", "竹苓", "朱林", "竹邻", "竹", "主", "朱", "住"]
        case .ocean: samples = ["海风", "海峰", "海丰", "海锋", "海凤", "海枫", "还逢", "海", "还"]
        case .sakura: samples = ["樱花", "映花", "英华", "硬化", "莹华", "影画", "应化", "樱", "映"]
        case .twilight: samples = ["星河", "星合", "兴和", "行河", "星禾", "形核", "行", "星", "醒"]
        }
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
        VStack(alignment: .leading, spacing: 13) {
            IMEGallery(style: $style)
            HStack(spacing: 9) {
                Text(imeText("候选窗预览", "Candidate preview")).font(.headline)
                Text(imeText("点选候选词切换高亮", "Click a word to change selection"))
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                if style.skin != .system {
                    Toggle(imeText("显示插画", "Artwork"), isOn: $style.showPortrait)
                        .toggleStyle(.switch).controlSize(.small).accessibilityIdentifier("ime.portrait")
                }
                Button(imeText("恢复默认", "Reset")) { style = defaultLayout; highlighted = 0 }
                    .disabled(style == defaultLayout && highlighted == 0)
                    .accessibilityIdentifier("ime.resetAppearance")
                    .padding(.leading, 5)
            }
            IMEPreview(style: style, mode: mode, width: previewWidth, selection: $highlighted)
                .shadow(color: .black.opacity(0.22), radius: 6, y: 3)
                .padding(.vertical, 15).frame(maxWidth: .infinity, minHeight: 94)
                .background {
                    let tone = Color(nsColor: IMEPalette(style.skin, style.changli).end)
                    RoundedRectangle(cornerRadius: 13).fill(.primary.opacity(0.05))
                        .overlay(RoundedRectangle(cornerRadius: 13).fill(tone.opacity(0.09)))
                        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(.primary.opacity(0.07)))
                }
                .background {
                    GeometryReader { proxy in
                        let width = max(120, min(720, floor(proxy.size.width) - 24))
                        Color.clear.onAppear { previewWidth = width }
                            .onChange(of: width) { previewWidth = $0 }
                    }
                }
            geometry
            HStack(spacing: 18) {
                Toggle(imeText("显示序号", "Numbers"), isOn: $style.showNumbers)
                Toggle(imeText("显示模式和页码", "Mode and page"), isOn: $style.showHeader)
                Spacer()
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
