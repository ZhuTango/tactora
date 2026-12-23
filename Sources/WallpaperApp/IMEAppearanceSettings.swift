import SwiftUI
import UniformTypeIdentifiers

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
        case .ink: return imeText("墨绯", "Nocturne")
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
        var style = IMEAppearance()
        style.skin = art.skin
        style.changli = art.variant
        style.artOptions = art.options
        let palette = IMEPalette(style, dark: effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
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
    @Environment(\.colorScheme) private var scheme

    private var variants: [IMEChangli] { official + [.flame, .moon, .snow] }
    private var variant: IMEChangli { variants.contains(style.changli) ? style.changli : .flame }
    private var art: IMEArtwork { IMEArtwork(style.skin, variant, options: style.artOptions) }
    private var palette: IMEPalette { IMEPalette(style, dark: scheme == .dark) }
    private var custom: Bool { style.artOptions.photo != nil }
    private var title: String {
        if custom { return imeText("我的插画", "My artwork") }
        return style.skin == .changli ? "\(style.skin.title) · \(variant.title)" : style.skin.title
    }
    private var source: String {
        if variant == .ink { return imeText("官网壁纸", "Official wallpaper") }
        return variant.officialFile == nil ? imeText("同人插画", "Fan art") : imeText("官网原画", "Official art")
    }

    private func loadArt(wallpaper: Bool = false) {
        loading = true
        Task {
            defer { loading = false }
            do {
                try await IMEOfficialArtwork.fetch(wallpaperOnly: wallpaper)
                official = IMEChangli.allCases.filter {
                    $0.officialFile != nil && IMEArtwork(.changli, $0).image(for: .tile) != nil
                }
                if style.skin == .changli && !custom { style.changli = wallpaper ? .ink : .portrait }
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
                .frame(width: variants.count == 6 ? 46 : 51)
            }
            if !official.contains(.portrait) || !official.contains(.studio) {
                Button { loadArt() } label: {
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
            } else if !official.contains(.ink) {
                Button { loadArt(wallpaper: true) } label: {
                    if loading { ProgressView().controlSize(.small) }
                    else { Image(systemName: "arrow.down.circle").font(.title2) }
                }
                .buttonStyle(.plain).disabled(loading)
                .help(imeText("下载官网壁纸「墨绯」，约 1 MB", "Download the official Nocturne wallpaper (1 MB)"))
                .accessibilityLabel(imeText("下载墨绯", "Download Nocturne"))
                .accessibilityIdentifier("ime.wallpaper")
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
                Text(custom ? imeText("本地图片", "Local photo") : style.skin == .changli ? "\(style.skin.detail)  /  \(source)" : style.skin.detail)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(nsColor: palette.secondary))
                if style.skin == .changli && !custom { choices.padding(.top, 2).padding(.leading, -3) }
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
                        if style.skin == .changli && !custom {
                            Text(variant.officialFile != nil ? "© KURO GAMES" : imeText("非官方同人插画", "Unofficial fan art"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if style.skin == .changli && !custom { choices }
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

    private func options(for skin: IMESkin) -> IMEArtOptions {
        var copy = style
        copy.skin = skin
        return copy.artOptions
    }

    var body: some View {
        VStack(spacing: 12) {
            banner
            HStack(spacing: 7) {
                ForEach(IMESkin.allCases, id: \.self) { skin in
                    let options = options(for: skin)
                    IMEArtButton(art: IMEArtwork(skin, variant, options: options), selected: skin == style.skin,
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
    let selection: Int
    let width: CGFloat
}

private struct IMEPreview: NSViewRepresentable {
    let style: IMEAppearance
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
        let content = IMEPreviewContent(style: style, selection: selection,
                                        width: width)
        guard host.rendered != content else { return }
        host.rendered = content
        let oldSize = view.frame.size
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
                           style: style, available: NSSize(width: width, height: 600))
        if newSize != oldSize { host.invalidateIntrinsicContentSize() }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: IMEPreviewHost, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }
}

private struct IMEStudio: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var style: IMEAppearance
    @State private var draft: IMEAppearance
    @State private var pending: IMEPhoto?
    @State private var loading = false
    @State private var error: String?
    @State private var selection = 0
    @State private var importTask: Task<Void, Never>?

    init(style: Binding<IMEAppearance>) {
        _style = style
        _draft = State(initialValue: style.wrappedValue)
    }

    private var available: Bool { draft.skin != .system || draft.artOptions.photo != nil }
    private var palette: IMEPalette { IMEPalette(draft, dark: scheme == .dark) }
    private var night: Bool {
        draft.artOptions.tone == .dark || (draft.artOptions.tone != .light && scheme == .dark)
    }

    private func color(_ key: WritableKeyPath<IMEColorPair, Int?>, default base: NSColor) -> Binding<Color> {
        Binding {
            let pair = night ? draft.artOptions.night : draft.artOptions.day
            return Color(nsColor: pair[keyPath: key].map(NSColor.imeRGB) ?? base)
        } set: { value in
            var options = draft.artOptions
            if options.tone == .original { options.tone = .automatic }
            let rgb = NSColor(value).imeRGB
            if night { options.night[keyPath: key] = rgb }
            else { options.day[keyPath: key] = rgb }
            draft.artOptions = options
        }
    }

    private func releaseDraft() {
        if let pending { IMEArtwork.drafts.removeValue(forKey: pending.id) }
        pending = nil
    }

    private func choosePhoto() {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .webP]
        panel.message = imeText("选一张本地图片，自动提取配色。最大 48 MB。", "Select a local image to sample its colors. Up to 48 MB.")
        importTask = Task { @MainActor in
            guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url, !Task.isCancelled else { return }
            loading = true
            defer { loading = false }
            do {
                let photo = try await Task.detached(priority: .userInitiated) { try IMEPhoto.read(url) }.value
                guard !Task.isCancelled else { return }
                guard let image = NSImage(data: photo.data) else { throw CocoaError(.fileReadCorruptFile) }
                releaseDraft()
                pending = photo
                IMEArtwork.drafts[photo.id] = image
                var options = IMEArtOptions()
                options.photo = photo.id
                options.sampledColor = photo.color
                options.tone = .automatic
                draft.artOptions = options
                draft.showPortrait = true
                draft.minimal = false
            } catch {
                self.error = imeText("图片无法读取或超过 48 MB，请换一张。", "Could not open this image. Try another file under 48 MB.")
            }
        }
    }

    private func apply() {
        do {
            if let pending, draft.artOptions.photo == pending.id { try pending.save() }
            var changed = style
            changed.skin = draft.skin
            changed.artOptions = draft.artOptions
            changed.showPortrait = draft.showPortrait
            changed.minimal = draft.minimal
            changed.motion = draft.motion
            style = changed
            dismiss()
        } catch {
            self.error = imeText("无法保存图片，请检查磁盘空间和文件权限。", "Could not save the image. Check disk space and permissions.")
        }
    }

    private func slider(_ name: String, _ binding: Binding<Int>, _ range: ClosedRange<Double>, percent: Bool = true) -> some View {
        HStack(spacing: 10) {
            Text(name).frame(width: 74, alignment: .leading)
            Slider(value: Binding(get: { Double(binding.wrappedValue) }, set: { binding.wrappedValue = Int($0.rounded()) }),
                   in: range).accessibilityLabel(name)
            Text(String(binding.wrappedValue) + (percent ? "%" : ""))
                .monospacedDigit().foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
        }
        .font(.callout)
    }

    private var imageControls: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Label(imeText("插画构图", "Artwork"), systemImage: "viewfinder").font(.headline)
                Spacer()
                if draft.artOptions.photo != nil {
                    Button(imeText("还原插画", "Restore")) {
                        releaseDraft()
                        draft.artOptions = IMEArtOptions()
                    }.controlSize(.small)
                }
                Button(action: choosePhoto) {
                    Label(imeText("选图取色", "Import image"), systemImage: "photo.badge.plus")
                }
                .disabled(loading).accessibilityIdentifier("ime.choosePhoto")
            }
            Divider()
            Group {
                slider(imeText("插画宽度", "Width"), $draft.artOptions.width, 60...150)
                slider(imeText("缩放", "Zoom"), $draft.artOptions.zoom, 65...240)
                slider(imeText("水平位置", "Horizontal"), $draft.artOptions.horizontal, -100...100, percent: false)
                slider(imeText("垂直位置", "Vertical"), $draft.artOptions.vertical, -100...100, percent: false)
                slider(imeText("不透明度", "Opacity"), $draft.artOptions.opacity, 0...100)
            }.disabled(!available || draft.minimal || !draft.showPortrait)
            Spacer(minLength: 0)
            Text(imeText("图片仅保存在这台 Mac 上，应用时会移除拍摄信息。",
                         "Photos stay on this Mac. Camera metadata is discarded."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var swatches: some View {
        let choices = [
            (imeText("琥珀", "Amber"), 0x291621, 0xffc177, 0xfff9ee, 0x9b3f18),
            (imeText("蔷薇", "Rose"), 0x301427, 0xffa5c1, 0xfff4f8, 0xa12759),
            (imeText("青瓷", "Jade"), 0x0d2828, 0x86e6c4, 0xf1fbf6, 0x0d705e),
            (imeText("霁蓝", "Azure"), 0x10233f, 0x91cbff, 0xf2f8ff, 0x155393),
            (imeText("紫藤", "Iris"), 0x20163b, 0xd2b7ff, 0xf7f3ff, 0x623e99),
            (imeText("石墨", "Graphite"), 0x1c2024, 0xe2e7f2, 0xf4f5f6, 0x31353c)
        ]
        return HStack(spacing: 9) {
            Text(imeText("日夜预设", "Day + night")).font(.callout)
            Spacer()
            ForEach(choices.indices, id: \.self) { index in
                let item = choices[index]
                let light = NSColor.imeRGB(item.2)
                let dark = NSColor.imeRGB(item.4)
                Button {
                    var options = draft.artOptions
                    options.day = IMEColorPair(background: item.3, highlight: item.4)
                    options.night = IMEColorPair(background: item.1, highlight: item.2)
                    if options.tone == .original { options.tone = .automatic }
                    draft.artOptions = options
                } label: {
                    Circle().fill(LinearGradient(colors: [Color(nsColor: light), Color(nsColor: dark)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                        .overlay(Circle().strokeBorder(.primary.opacity(0.25)))
                        .frame(width: 20, height: 20)
                        .padding(2)
                        .overlay(Circle().strokeBorder(draft.artOptions.tone != .original &&
                            draft.artOptions.day.highlight == item.4 && draft.artOptions.night.highlight == item.2
                            ? Color.primary : .clear, lineWidth: 1.5))
                }
                .buttonStyle(.plain).help(item.0).accessibilityLabel(item.0)
            }
        }
    }

    private var colorControls: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label(imeText("候选配色", "Colors"), systemImage: "paintpalette").font(.headline)
                Spacer()
                ForEach([palette.background, palette.end, palette.highlight, palette.text].indices, id: \.self) { i in
                    Circle().fill(Color(nsColor: [palette.background, palette.end, palette.highlight, palette.text][i]))
                        .overlay(Circle().strokeBorder(.primary.opacity(0.18))).frame(width: 17, height: 17)
                }
            }
            .frame(height: 22)
            Divider()
            Picker(imeText("外观", "Appearance"), selection: $draft.artOptions.tone) {
                Text(imeText("原色", "Original")).tag(IMETone.original)
                Text(imeText("随系统", "Auto")).tag(IMETone.automatic)
                Text(imeText("浅色", "Light")).tag(IMETone.light)
                Text(imeText("深色", "Dark")).tag(IMETone.dark)
            }
            .labelsHidden().pickerStyle(.segmented).accessibilityIdentifier("ime.tone")
            swatches
            HStack {
                ColorPicker(imeText("底色", "Base"), selection: color(\.background, default: palette.background), supportsOpacity: false)
                Spacer()
                ColorPicker(imeText("选中色", "Selection"), selection: color(\.highlight, default: palette.highlight), supportsOpacity: false)
            }
            Text(imeText("浅色和深色可分别调色，文字对比度自动调整。",
                         "Customize day and night separately. Text contrast is automatic."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            Toggle(imeText("切换选词时移动光晕", "Animate the selection glow"), isOn: $draft.motion)
                .disabled(reduceMotion || draft.minimal).accessibilityIdentifier("ime.motion")
            if reduceMotion {
                Text(imeText("系统已开启「减弱动态效果」", "Reduce Motion is enabled in macOS."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                Text(imeText("皮肤工坊", "Theme Studio")).font(.title2.weight(.semibold))
                Text(draft.skin.title).foregroundStyle(.secondary)
                Spacer()
                if available {
                    Toggle(imeText("显示插画", "Artwork"), isOn: $draft.showPortrait)
                        .disabled(draft.minimal).toggleStyle(.switch).controlSize(.small)
                }
                IMEPresentationPicker(minimal: $draft.minimal)
            }
            ScrollView(.vertical) {
                IMEPreview(style: draft, width: 640, selection: $selection)
                    .shadow(color: .black.opacity(0.22), radius: 7, y: 3)
                    .padding(.vertical, 12).frame(maxWidth: .infinity, minHeight: 106)
            }
            .frame(height: 106)
            .background(LinearGradient(colors: [Color(nsColor: palette.end).opacity(0.28),
                                                Color(nsColor: palette.highlight).opacity(0.12)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 14))
            HStack(alignment: .top, spacing: 18) {
                imageControls
                Divider()
                colorControls
            }
            .toggleStyle(.checkbox)
            .padding(16).frame(height: 262)
            .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 14))
            HStack {
                Button(imeText("重置本主题", "Reset this theme")) {
                    releaseDraft()
                    draft.artOptions = IMEArtOptions()
                    draft.showPortrait = true
                }
                if loading { ProgressView().controlSize(.small) }
                Spacer()
                Button(imeText("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(imeText("应用", "Apply"), action: apply)
                    .keyboardShortcut(.defaultAction).disabled(loading).accessibilityIdentifier("ime.applyTheme")
            }
        }
        .padding(22).frame(width: 712)
        .background(Color(nsColor: .windowBackgroundColor))
        .alert(imeText("图片处理失败", "Image error"),
               isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button(imeText("好", "OK"), role: .cancel) {}
        } message: { Text(error ?? "") }
        .onDisappear { importTask?.cancel(); releaseDraft() }
    }
}

private struct IMEPresentationPicker: View {
    @Binding var minimal: Bool
    var body: some View {
        Picker(imeText("展示方式", "Presentation"), selection: $minimal) {
            Text(imeText("极简", "Minimal")).tag(true)
            Text(imeText("沉浸", "Immersive")).tag(false)
        }
        .labelsHidden().pickerStyle(.segmented).frame(width: AppLanguage.english ? 165 : 120)
        .accessibilityIdentifier("ime.presentation")
    }
}

struct IMEAppearanceSettings: View {
    @Binding var style: IMEAppearance
    @State private var highlighted = 0
    @State private var editing = false
    @Environment(\.colorScheme) private var scheme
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
                Text(imeText("候选窗预览", "Preview")).font(.headline)
                IMEPresentationPicker(minimal: $style.minimal)
                Button { editing = true } label: {
                    Label(imeText("皮肤工坊", "Theme Studio"), systemImage: "paintpalette.fill")
                }
                .accessibilityIdentifier("ime.studio")
                .sheet(isPresented: $editing) { IMEStudio(style: $style) }
                Spacer()
                if style.skin != .system || style.artOptions.photo != nil {
                    Toggle(imeText("显示插画", "Artwork"), isOn: $style.showPortrait)
                        .disabled(style.minimal).toggleStyle(.switch).controlSize(.small).accessibilityIdentifier("ime.portrait")
                }
                Button(imeText("恢复默认", "Reset")) { style = defaultLayout; highlighted = 0 }
                    .disabled(style == defaultLayout && highlighted == 0)
                    .accessibilityIdentifier("ime.resetAppearance")
                    .padding(.leading, 5)
            }
            IMEPreview(style: style, width: previewWidth, selection: $highlighted)
                .shadow(color: .black.opacity(0.22), radius: 6, y: 3)
                .padding(.vertical, 15).frame(maxWidth: .infinity, minHeight: 94)
                .background {
                    let tone = Color(nsColor: IMEPalette(style, dark: scheme == .dark).end)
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
                Toggle(imeText("翻页后显示页码", "Page after first"), isOn: $style.showHeader)
                Spacer()
                Toggle(imeText("< > 换行", "< > Move by row"), isOn: $style.anglePaging)
                    .accessibilityIdentifier("ime.anglePaging")
                Toggle(imeText(", . 翻页", ", . Page"), isOn: $style.commaPaging)
                    .accessibilityIdentifier("ime.commaPaging")
                Toggle(imeText("- = 翻页", "- = Page"), isOn: $style.equalsPaging)
                    .accessibilityIdentifier("ime.equalsPaging")
            }
            Text(imeText("单按 Shift 切换中英文。组词时按 Shift 加逗号或句号换行，越过首末行会翻页。",
                         "Tap Shift for English or Chinese. Shift with comma or period moves by row and across pages."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .toggleStyle(.checkbox)
    }
}
