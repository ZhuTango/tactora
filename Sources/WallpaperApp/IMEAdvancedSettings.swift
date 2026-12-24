import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct IMEAdvancedSettings: View {
    @Environment(\.dismiss) private var dismiss
    @State private var options = IMEOptions.load()
    @State private var tab = 0
    @State private var message: String?
    @State private var failure = false
    @State private var query = ""
    @State private var entries = [ChoiceHistory.Entry]()
    @State private var span = 7
    @State private var totals = ChoiceHistory.Totals()
    @State private var confirm: Operation?
    private let history = ChoiceHistory.shared

    private enum Operation: String, Identifiable {
        case restore, clear, clearLinks
        var id: String { rawValue }
    }

    private var sections: [(String, String)] {
        [(imeText("输入增强","Typing"),"keyboard"),
         (imeText("专业词库","Vocabulary"),"books.vertical"),
         (imeText("选词与学习","Learning"),"text.badge.star"),
         (imeText("应用与隐私","Privacy"),"lock.shield"),
         (imeText("工具与 AI","Tools & AI"),"wand.and.stars"),
         (imeText("输入统计","Statistics"),"chart.bar")]
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                Text(imeText("方寸输入法", "Tactora Input")).font(.headline).padding(.leading,10).padding(.bottom,14)
                ForEach(sections.indices, id: \.self) { i in
                    Button {
                        tab = i
                        message = nil
                        refresh()
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: sections[i].1).frame(width: 18)
                            Text(sections[i].0).fontWeight(tab == i ? .semibold : .regular)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal,10).frame(height: 34).contentShape(Rectangle())
                        .background(tab == i ? Color.accentColor.opacity(0.20) : .clear, in: RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(.plain).accessibilityIdentifier("ime.advanced.\(i)")
                        .accessibilityAddTraits(tab == i ? .isSelected : [])
                }
                Spacer()
                Label(imeText("仅存本机","Local data"), systemImage: "internaldrive").foregroundStyle(.secondary)
                    .font(.callout).padding(.leading,10)
            }
            .padding(.vertical,24).padding(.horizontal,12).frame(width: 157)
            .background(.thinMaterial)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(sections[tab].0).font(.system(size: 20,weight: .semibold))
                    Spacer()
                    Button(imeText("完成","Done")) { dismiss() }
                        .keyboardShortcut(.cancelAction).buttonStyle(.borderedProminent)
                }.padding(.bottom,18)
                if let message {
                    Label(message, systemImage: failure ? "exclamationmark.triangle" : "checkmark.circle")
                        .foregroundStyle(failure ? Color.orange : Color.secondary).font(.callout)
                        .textSelection(.enabled).padding(.bottom,10)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        switch tab {
                        case 0: typing
                        case 1: vocabulary
                        case 2: learning
                        case 3: privacy
                        case 4: tools
                        default: statistics
                        }
                    }.padding(.trailing,4).frame(maxWidth:.infinity,alignment:.leading)
                }.id(tab)
            }.padding(22)
        }
        .frame(width: 724,height: 524)
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: options) { next in
            do { try next.save() }
            catch { report(error.localizedDescription, failed: true) }
        }
        .onChange(of: query) { _ in refresh() }
        .onChange(of: span) { _ in refresh() }
        .alert(item: $confirm) { operation in
            let title = operation == .restore ? imeText("从备份替换当前词库？","Replace your vocabulary?")
                : operation == .clear ? imeText("清空所有输入统计？","Clear statistics?")
                : imeText("清除学到的词语搭配？","Clear learned pairs?")
            let note = operation == .restore ? imeText("将先在本机保存当前词库副本，然后替换短语、排序、规则与联想。","A local snapshot will be saved before replacing phrases, ranking, rules and pairs.") : imeText("此操作无法撤销。","This cannot be undone.")
            return Alert(title: Text(title),message: Text(note),primaryButton: .destructive(Text(imeText("继续","Continue"))) {
                if operation == .restore { transfer(.restore) }
                else {
                    let success = operation == .clear ? history.clearStats() : history.clearLinks()
                    report(success ? imeText("已清空","Cleared") : imeText("无法写入","Write failed"), failed: !success)
                    refresh()
                }
            }, secondaryButton: .cancel(Text(imeText("取消","Cancel"))))
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) { content() }
            .frame(maxWidth:.infinity,alignment:.leading).padding(14)
            .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.08)))
    }

    private func line(_ title: String, _ detail: String, _ flag: Binding<Bool>) -> some View {
        HStack {
            VStack(alignment:.leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                if !detail.isEmpty { Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer()
            Toggle(title,isOn:flag).toggleStyle(.switch).labelsHidden().controlSize(.small)
        }
    }

    private func member(_ key: String, _ list: Binding<Set<String>>) -> Binding<Bool> {
        Binding(get: { list.wrappedValue.contains(key) }, set: { enabled in
            if enabled { list.wrappedValue.insert(key) } else { list.wrappedValue.remove(key) }
        })
    }

    @ViewBuilder private var typing: some View {
        card {
            line(imeText("中英文混输","Mixed input"),"gaixiaapi → 改下API", $options.mixed)
            line(imeText("拼写纠错","Typo correction"),"jintainxiawukaihui → 今天下午开会", $options.correction)
            line(imeText("简拼整句","Initials"),"jtxwkh → 今天下午开会", $options.abbreviation)
            line(imeText("英文补全","English completion"),
                 imeText("在本机记住已确认的标识符。输入 test_ 后按 Tab 补全 test_feature。",
                         "Learn confirmed identifiers on this Mac. Type test_ and press Tab to complete test_feature."), $options.completion)
            line(imeText("智能标点","Smart punctuation"),imeText("网址、邮箱和小数使用半角符号","Keep ASCII punctuation for URLs, email and decimals"), $options.punctuation)
            line(imeText("成对符号","Auto-pair punctuation"),imeText("中英文都自动补全括号和引号，光标停在中间。按右符号跳出。","Pair brackets and quotes in Chinese and English. Type the closing mark to skip it."), $options.autoPair)
            line(imeText("日期与时间","Date and time"),"rq  /  sj", $options.dynamicPhrases)
        }
        card {
            Text(imeText("模糊音 · 全拼","Fuzzy matches · Full Pinyin")).fontWeight(.semibold)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 4), spacing: 10) {
                ForEach(["z-zh","c-ch","s-sh","n-l","in-ing","en-eng","an-ang","f-h"],id: \.self) { key in
                    Toggle(key.replacingOccurrences(of: "-",with: " / "),isOn: member(key,$options.fuzzy))
                }
            }
        }
        Text(imeText("组词中按 ⌃B / ⌃F 移动拼音光标，方向键选词。","Use ⌃B / ⌃F to edit spelling and arrow keys to select."))
            .font(.callout).foregroundStyle(.secondary)
    }

    private var vocabulary: some View {
        let packs = [
            ("engineering",imeText("开发","Development"),"API · GitLab · SwiftUI · 回归测试"),
            ("product",imeText("产品","Product"),"OKR · Figma · 需求评审"),
            ("data",imeText("数据分析","Analytics"),"DAU · ClickHouse · 漏斗分析"),
            ("ai",imeText("人工智能","AI"),"LLM · Codex · Ollama · 大语言模型"),
            ("game",imeText("游戏","Games"),"鸣潮 · 长离 · 声骸 · 王者荣耀"),
            ("photo",imeText("摄影","Photography"),"Lightroom · ISO · 全画幅")
        ]
        return card {
            ForEach(packs, id: \.0) { item in
                line(item.1, item.2, member(item.0,$options.packs))
            }
            Divider()
            Text(imeText("只调整附加词的推荐。关闭后，基础词库和个人学习仍可能命中相同词。","Packs add suggestions. Base dictionaries and learned words remain available."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
    }

    @ViewBuilder private var learning: some View {
        card {
            line(imeText("上屏后联想","Next word"),imeText("明天 → 上午、下午、见。Tab 采用，继续打字收起。","Tab accepts. Keep typing to dismiss."),$options.predictive)
            HStack {
                Button(imeText("撤销上次选词学习","Undo last ranking")) {
                    let ok = history.undo()
                    report(ok ? imeText("已撤销","Undone") : imeText("没有可撤销的记录","Nothing to undo"))
                    IMEPreferences.notify()
                    refresh()
                }
                Button(imeText("清除联想记录…","Clear pairs…")) { confirm = .clearLinks }
            }
            Text(imeText("只学习连续选中的短词搭配。同一搭配出现两次后推荐。","Suggestions learn adjacent short words after two selections."))
                .font(.callout).foregroundStyle(.secondary)
        }
        card {
            HStack {
                Text(imeText("个人词库","Personal dictionary")).fontWeight(.semibold)
                Spacer()
                Button(imeText("导入短语","Import")) { transfer(.read) }
                Button(imeText("导出短语","Export")) { transfer(.write) }
                Button(imeText("备份","Backup")) { transfer(.backup) }
                Button(imeText("恢复","Restore")) { confirm = .restore }
            }
            Text(imeText("短语用 UTF-8 文本，每行 fc=方寸。JSON 备份含短语、排序、规则和联想，均不含 Rime 原生词库。","UTF-8 phrases, one fc=方寸 per line. JSON includes phrases, ranking, rules and pairs. Native Rime data is separate."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
        TextField(imeText("搜索选词和规则，输入词或拼音","Find a word or spelling"),text:$query)
            .textFieldStyle(.roundedBorder).accessibilityIdentifier("ime.learned.search")
        if entries.isEmpty {
            Text(imeText("暂无匹配。右键候选可置顶、降权、隐藏或加入短语。","No matches. Right-click candidates to pin, demote, hide or save."))
                .foregroundStyle(.secondary)
        }
        LazyVStack(spacing: 9) {
            ForEach(entries) { entry in
                HStack {
                    Text(entry.word).lineLimit(1).help(entry.word)
                    Text(entry.spelling.hasPrefix("identifier:") ? imeText("标识符", "Identifier") : entry.spelling).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Picker(imeText("排序","Order"), selection: Binding(get: { entry.action },set: { action in
                        changed(history.setRule(action,spelling:entry.spelling,word:entry.word))
                    })) {
                        Text(imeText("自动","Auto")).tag("")
                        Text(imeText("置顶","Pin")).tag("pin")
                        Text(imeText("降权","Demote")).tag("lower")
                        Text(imeText("隐藏","Hide")).tag("hide")
                    }.labelsHidden().frame(width: 100)
                    Button(imeText("忘记","Forget")) { changed(history.forget(entry.spelling,word:entry.word)) }
                }
            }
        }
    }

    private func changed(_ ok: Bool) {
        if !ok { report(imeText("无法保存规则","Unable to save"),failed:true) }
        IMEPreferences.notify()
        refresh()
    }

    private func report(_ text: String, failed: Bool = false) {
        message = text
        failure = failed
    }

    private func refresh() {
        if tab == 2 {
            do { entries = try history.entries(matching:query) }
            catch { report(error.localizedDescription,failed:true) }
        }
        if tab == 5 { totals = history.totals(days:span) }
    }

    private enum Transfer { case read, write, backup, restore }

    private func transfer(_ kind: Transfer) {
        let reading = kind == .read || kind == .restore
        let panel: NSSavePanel = reading ? NSOpenPanel() : NSSavePanel()
        let json = kind == .restore || kind == .backup
        panel.allowedContentTypes = json ? [.json] : [.plainText]
        if !reading { panel.nameFieldStringValue = json ? "Tactora.json" : "Phrases.txt" }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if reading, (try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0) > (json ? 64 : 2) * 1024 * 1024 {
                throw CocoaError(.fileReadTooLarge)
            }
            switch kind {
            case .read:
                let text = try String(contentsOf:url,encoding:.utf8)
                try IMEPreferences.savePhrases(try IMEPreferences.phraseList() + "\n" + text)
            case .write: try IMEPreferences.phraseList().write(to:url,atomically:true,encoding:.utf8)
            case .backup: try history.backup().write(to:url,options:.atomic)
            case .restore:
                let copy = try history.restore(Data(contentsOf:url))
                report(imeText("已恢复。原词库副本保存在 ","Restored. Previous data at ") + copy.path)
                refresh()
                return
            }
            report(imeText("已完成","Done"))
        } catch { report(imeText("读写失败，请检查文件格式和权限。","Check the file format and permissions."),failed:true) }
    }

    @ViewBuilder private var privacy: some View {
        card {
            line(imeText("按应用记忆中英文","Remember language by app"),
                 imeText("输入法运行期间记住每个应用的 Shift 切换状态。","Remember Shift choices while the input source is running."),$options.rememberApps)
            line(imeText("菜单栏显示中 / EN","Show 中 / EN in menu bar"),
                 imeText("◈ 表示当前使用隐私输入。","◈ indicates private input."),$options.status)
        }
        card {
            HStack {
                Text(imeText("应用规则","App rules")).fontWeight(.semibold)
                Spacer()
                Button(imeText("添加应用…","Add app…")) {
                    let panel = NSOpenPanel()
                    panel.directoryURL = URL(fileURLWithPath: "/Applications")
                    panel.allowedContentTypes = [.applicationBundle]
                    guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url:url)?.bundleIdentifier else { return }
                    if options.applications[id] == nil { options.applications[id] = .init() }
                }
            }
            Text(imeText("为应用指定进入时的语言，仍可用 Shift 临时切换。开启隐私后不使用个人词库、学习、统计、AI、汇率、剪贴板和文件搜索。系统安全输入会自动保护。","Choose a starting language. Shift still works. Private input disables personal vocabulary, learning, stats, AI, rates, clipboard and files. Secure input is protected automatically."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            ForEach(options.applications.keys.sorted(),id: \.self) { id in
                let rule = Binding(get: { options.applications[id] ?? IMEOptions.AppRule() },
                                   set: { options.applications[id] = $0 })
                HStack {
                    let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier:id)
                    if let url {
                        Image(nsImage:NSWorkspace.shared.icon(forFile:url.path)).resizable().frame(width:22,height:22)
                    }
                    Text(url?.deletingPathExtension().lastPathComponent ?? id).lineLimit(1).help(id)
                    Spacer()
                    Picker(imeText("进入时","When activated"),selection:rule.language) {
                        Text(imeText("默认","Default")).tag(IMEOptions.AppRule.Language.remember)
                        Text(imeText("中文","Chinese")).tag(IMEOptions.AppRule.Language.chinese)
                        Text(imeText("英文","English")).tag(IMEOptions.AppRule.Language.english)
                    }.labelsHidden().frame(width:100)
                    Toggle(imeText("隐私","Private"),isOn:rule.isPrivate)
                    Button { options.applications[id] = nil } label: { Image(systemName:"minus.circle") }
                        .buttonStyle(.plain).accessibilityLabel(imeText("移除规则","Remove rule"))
                }
            }
        }
        Text(imeText("也可在系统输入法菜单勾选「隐私输入」，再次点击即退出。","Use Private input in the input source menu to toggle it temporarily."))
            .font(.callout).foregroundStyle(.secondary)
    }

    @ViewBuilder private var tools: some View {
        card {
            line(imeText("快捷工具","Quick tools"),imeText("中文模式键入 /help，空格选用，回车保留原文。","Type /help, Space to choose, Return for raw input."),$options.quickTools)
            Grid(alignment:.leading,horizontalSpacing: 15, verticalSpacing: 7) {
                tip("v128*365   i123.45",imeText("计算、金额大写","Calculator, Chinese currency"))
                tip("umumu   /uhspn",imeText("拆字、笔画。双拼用 /u","Components, strokes. Flypy uses /u"))
                tip("/100usd   /100cmtom",imeText("汇率、单位换算","Currency, unit conversion"))
                tip("/date   /time",imeText("今天、当前时间","Date and time"))
                tip("/clip   /file",imeText("紧跟关键词搜索历史或路径","Append a query for clips or paths"))
            }
        }
        card {
            Text(imeText("本地 AI · 需要 AI 模式及可用模型","On-device AI · requires AI mode and model")).fontWeight(.semibold)
            Picker(imeText("停顿时预览","Preview on pause"),selection:Binding(get: {
                options.liveTranslation ? 1 : options.continuation ? 2 : 0
            },set: { value in
                options.liveTranslation = value == 1
                options.continuation = value == 2
            })) {
                Text(imeText("关闭","Off")).tag(0)
                Text(imeText("中英互译","Translate")).tag(1)
                Text(imeText("续写","Continue")).tag(2)
            }.pickerStyle(.segmented)
            Text(imeText("只处理当前候选，Tab 采用，空格照常选词。不读取聊天记录。组词时可用以下组合键，关闭 AI 快捷键后失效。","Only the selected candidate is processed. Tab accepts, Space selects as usual. No chats are read. The following shortcuts require AI shortcuts to be enabled."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Grid(alignment:.leading,horizontalSpacing:15,verticalSpacing:7) {
                tip("⌃⇧K",imeText("续写","Continue writing"))
                tip("⌃⇧U  /  I  /  O",imeText("简短、正式、委婉回复","Brief, formal or gentle reply"))
            }
        }
    }

    private func tip(_ code: String, _ hint: String) -> some View {
        GridRow {
            Text(code).font(.system(.callout,design:.monospaced).weight(.medium))
            Text(hint).font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var statistics: some View {
        HStack {
            Picker(imeText("范围","Range"),selection:$span) {
                Text(imeText("今天","Today")).tag(1)
                Text(imeText("近 7 天","7 days")).tag(7)
                Text(imeText("近 30 天","30 days")).tag(30)
            }.pickerStyle(.segmented).labelsHidden().frame(width:252)
            Spacer()
            Button(imeText("刷新","Refresh")) { refresh() }
        }
        LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:10) {
            metric(imeText("选词上屏字数","Characters"),"\(totals.characters)", "textformat.size")
            metric(imeText("首选率","First choice"),totals.commits == 0 ? "—" : "\(totals.rate)%","scope")
            metric(imeText("有效分钟字数","Chars / active minute"),"\(totals.speed)","speedometer")
            metric(imeText("估算节省按键","Est. keys saved"),"\(totals.saved)","keyboard")
        }
        card {
            line(imeText("记录本机统计","Local statistics"),imeText("只保存每日计数，可随时关闭。","Only daily aggregates are stored."),$options.statistics)
            Text(imeText("首选率按选中第一页第一项的次数计算。有效分钟指发生过选词的分钟。节省按键按全拼长度与输入长度的差值估算。","First choice means slot one on page one. Active minutes include at least one selection. Savings compare full Pinyin length with the keys typed."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Button(imeText("清空统计…","Clear statistics…")) { confirm = .clear }
        }
    }

    private func metric(_ label: String, _ value: String, _ icon: String) -> some View {
        card {
            Label(label,systemImage:icon).foregroundStyle(.secondary).font(.callout)
            Text(value).font(.system(size:25,weight:.semibold,design:.rounded)).monospacedDigit()
        }
    }
}
