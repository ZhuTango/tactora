import Foundation

/// Small, switchable terminology packs supplement the public Rime dictionaries.
/// An item is either case-preserving Latin text or a code=surface pair.
struct InputLexicon {
    struct Suggestions {
        var first = [String]()
        var alternatives = [String]()
        var transient = Set<String>()
    }

    private static let common = """
        OK okk hello thanks thank please sorry check review test update email meeting report follow
        comment share download upload background backup online offline open close link file format
        export import debug build install preview design group version account client team project
        Apple Mac MacBook iPhone iPad AirPods macOS iOS Windows Android WeChat Google Chrome Safari
        Microsoft Office Excel Word PowerPoint PDF PPT URL VIP WiFi Bluetooth YouTube Twitter
        fangcun=方寸 fangcunshurufa=方寸输入法 fangcunpinyin=方寸拼音 feishu=飞书
        """
    private static let packs = [
        "engineering": """
            API SDK CLI HTTP HTTPS JSON YAML HTML CSS XML SQL URL REST RESTful GraphQL RPC DNS TCP UDP
            CPU GPU SSH Git GitHub GitLab GitOps Docker Kubernetes Swift SwiftUI Xcode Kotlin
            Python Java JavaScript TypeScript NodeJS React Vue Redis MySQL PostgreSQL Linux Shell Bash
            Codex VSCode Cursor Jira Slack Markdown npm Maven Gradle PR MR CI CD bug commit branch
            merge push pull clone remote deploy release rollback cache config server frontend backend
            code log crash token proxy async await plugin package fix feature script build main dev master
            qianduan=前端 houduan=后端 liantiao=联调 huitui=回退 huigun=回滚
            fabubanben=发布版本 daimapingshen=代码评审 hebingqingqiu=合并请求 huiguiceshi=回归测试
            chixujicheng=持续集成 shujuku=数据库 jiekouwendang=接口文档 kaifahuanjing=开发环境
            shengchanhuanjing=生产环境 ceshihuanjing=测试环境
            """,
        "product": """
            OKR KPI PRD MVP PM UI UX SaaS CRM ERP Figma Sketch Notion Roadmap sprint backlog
            deadline milestone prototype workflow feedback dashboard onboarding roadmap mockup beta
            chanpinjingli=产品经理 xuqiupingshen=需求评审
            chanpinxuqiu=产品需求 jiaohusheji=交互设计 yonghutiyan=用户体验
            yonghuyanjiu=用户研究 yonghufangtan=用户访谈 yonghuhuaxiang=用户画像
            duoweibiaoge=多维表格 banbendiedai=版本迭代 fupan=复盘
            """,
        "data": """
            OLAP OLTP ETL BI DAU WAU MAU UV PV ROI LTV ARPU ARPPU CTR CVR GMV
            CSV TSV KPI SQL ClickHouse Kafka Spark Hadoop Elasticsearch Tableau Python report metric
            cohort funnel retention analytics query dataset database warehouse tracking segment
            shujufenxi=数据分析 shujucangku=数据仓库 maidian=埋点 shijianfenxi=事件分析
            loudoufenxi=漏斗分析 liucunfenxi=留存分析 yonghufenqun=用户分群
            yonghuxingwei=用户行为 shujukanban=数据看板 zhuanhualv=转化率 liucunlv=留存率
            biaoqian=标签
            """,
        "ai": """
            AI LLM GPT ChatGPT Gemini Claude Codex OpenAI DeepSeek Qwen Copilot Ollama HuggingFace
            RAG MCP OCR NLP TTS ASR Agent Prompt Token Transformer Python PyTorch TensorFlow
            embeddings embedding inference reasoning context completion model system dataset
            damoxing=大模型 yuyanmoxing=语言模型 dayuyanmoxing=大语言模型
            zhinengti=智能体 duomotai=多模态 tishici=提示词
            shangxiawen=上下文 shenduxuexi=深度学习 jiqixuexi=机器学习
            shenjingwangluo=神经网络 zhishiku=知识库 rengongzhineng=人工智能
            """,
        "game": """
            Steam PlayStation Xbox Switch RPG FPS DPS PvP PvE Unreal Unity Minecraft
            mingchao=鸣潮 changli=长离 kuluo=库洛 jinxi=今汐 zhezhi=折枝
            shouanren=守岸人 yinlin=吟霖 kelaita=珂莱塔
            fuben=副本 shenghai=声骸 gongmingzhe=共鸣者 piaobozhe=漂泊者
            wangzherongyao=王者荣耀 yuanshen=原神 xingtie=星铁
            benghuaixingqiongtiedao=崩坏星穹铁道
            """,
        "photo": """
            ISO RAW JPEG HEIF HEIC DNG HDR EXIF RGB sRGB TIFF LUT DSLR Sony Canon Nikon Fujifilm
            Leica Hasselblad Sigma Tamron Zeiss GoPro DJI Lightroom Photoshop CaptureOne
            guangquan=光圈 kuaimen=快门 jiaoduan=焦段 jiaoju=焦距 baoguang=曝光
            baipingheng=白平衡 jingshen=景深 quanhuafu=全画幅
            dingjiao=定焦 bianjiao=变焦 duijiao=对焦 changjiao=长焦 guangjiao=广角
            ganguangdu=感光度 jingtou=镜头
            """
    ]
    private static let fragments = [
        "bangwo": "帮我", "gaixia": "改下", "gaiyixia": "改一下", "gaiyige": "改一个",
        "yixia": "一下", "yige": "一个", "yibian": "一遍", "wendang": "文档",
        "kankan": "看看", "zhege": "这个", "nage": "那个", "yong": "用", "fa": "发",
        "de": "的", "qu": "去", "le": "了", "ma": "吗", "geiwo": "给我", "ba": "把",
        "jiekou": "接口", "daima": "代码", "kaihui": "开会", "banben": "版本", "baocuo": "报错",
        "kanxia": "看下", "kanyixia": "看一下", "tijiao": "提交", "hebing": "合并",
        "moxing": "模型", "zhushou": "助手", "shengcheng": "生成", "duihua": "对话",
        "sheji": "设计", "jiemian": "界面", "gaiban": "改版", "tiyan": "体验", "shuju": "数据"
    ]

    // In isolation "ai" is usually Chinese. A narrow context on either
    // side allows short labels without splitting wo-ai-ni or kai-xin.
    private static let shortContexts: [String: Set<String>] = [
        "ai": ["moxing","damoxing","zhushou","shengcheng","duihua","huitu","gongju","zhinengti",
               "yingyong","jiqiren","zhaiyao","fanyi","fangan","sousuo","xiezuo","wenda"],
        "ui": ["sheji","jiemian","gaiban","tiyan","jiaohu","zujian","gaixia","tiaozheng","youhua"],
        "ux": ["sheji","tiyan","yanjiu","youhua"],
        "pr": ["kanxia","kanyixia","tijiao","hebing","chuangjian","shenhe","daima"],
        "mr": ["kanxia","kanyixia","tijiao","hebing","chuangjian","shenhe","daima"],
        "uv": ["shuju","tongji","fenxi","liuliang"],
        "pv": ["shuju","tongji","fenxi","liuliang"],
        "bi": ["kanban","xitong","baobiao","fenxi"]
    ]

    private var terms = [String: String]()
    private var names = [String: String]()
    private var byInitial = [Character: [String]]()
    private var initials = Set<String>()
    private static let secondary = Set(["jingshen", "zhezhi", "jinxi", "jiaoju", "jingtou", "fupan"])

    init(packs: Set<String>) {
        for list in [Self.common] + packs.sorted().compactMap({ Self.packs[$0] }) {
            for entry in list.split(whereSeparator: \.isWhitespace) {
                let pair = entry.split(separator: "=", maxSplits: 1)
                let key = pair[0].lowercased()
                if pair.count == 2 {
                    terms[key] = String(pair[1])
                } else {
                    names[key] = String(pair[0])
                }
            }
        }
        for key in names.keys.sorted(by: { ($0.count, $0) < ($1.count, $1) }) {
            if let initial = key.first { byInitial[initial, default: []].append(key) }
            if let word = names[key], key.count >= 3, word == word.uppercased() {
                initials.insert(key)
            }
        }
    }

    private func phrase(_ code: String) -> String? {
        if let word = terms[code] { return word }
        guard code.utf8.count >= 7 else { return nil }
        // Compose adjacent terms, e.g. a game title and any character name.
        for i in 3...code.utf8.count - 3 {
            if let left = terms[String(code.prefix(i))], let right = terms[String(code.dropFirst(i))] {
                return left + right
            }
        }
        return nil
    }

    /// Admit a Latin span only on valid Chinese syllable boundaries. A full
    /// Chinese spelling wins over a coincidental substring such as "ai" in kai.
    private func mixed(_ code: String, complete: Bool, model: SpellingModel,
                       lookup: (String) -> String?) -> String? {
        let bytes = Array(code.utf8)
        guard bytes.count >= 5 else { return nil }
        func convert(_ part: String) -> String? {
            if part.isEmpty { return "" }
            return phrase(part) ?? Self.fragments[part] ?? lookup(part)
        }
        for i in 0...bytes.count - 2 {
            let label = String(decoding: bytes[i..<i + 2], as: UTF8.self)
            guard let contexts = Self.shortContexts[label], let word = names[label] else { continue }
            let head = String(decoding: bytes.prefix(i), as: UTF8.self)
            let tail = String(decoding: bytes.dropFirst(i + 2), as: UTF8.self)
            guard contexts.contains(head) || contexts.contains(tail),
                  head.isEmpty || model.syllables(head) != nil,
                  tail.isEmpty || model.syllables(tail) != nil,
                  let left = convert(head), let right = convert(tail) else { continue }
            return left + word + right
        }
        if complete && !initials.contains(where: code.contains) { return nil }
        var best: (score: Int, head: String, token: String, tail: String)?
        for i in 0...(bytes.count - 3) {
            let head = String(decoding: bytes.prefix(i), as: UTF8.self)
            if i > 0 && model.syllables(head) == nil { continue }
            for j in stride(from: min(bytes.count, i + 20), through: i + 3, by: -1) {
                if i == 0 && j == bytes.count { continue }
                let key = String(decoding: bytes[i..<j], as: UTF8.self)
                let known = names[key]
                guard let word = known ?? model.english(key) else { continue }
                let acronym = known != nil && word == word.uppercased()
                if complete && !acronym { continue }
                if !acronym && (j - i < 4 || model.syllables(key) != nil) { continue }
                let tail = String(decoding: bytes.dropFirst(j), as: UTF8.self)
                guard tail.isEmpty || model.syllables(tail) != nil else { continue }
                let score = j - i + (known == nil ? 0 : 10)
                if score > best?.score ?? 0 { best = (score, head, word, tail) }
            }
        }
        guard let best, let head = convert(best.head), let tail = convert(best.tail) else { return nil }
        return head + best.token + tail
    }

    private static let dates = ["jt": "今天", "mt": "明天", "ht": "后天", "zt": "昨天",
                                "bz": "本周", "xz": "下周", "zm": "周末"]
    private static let times = ["sw": "上午", "xw": "下午", "ws": "晚上", "zs": "早上", "zw": "中午"]
    private static let actions = [
        "kh": "开会", "jm": "见面", "hf": "回复", "fb": "发布", "sx": "上线",
        "cs": "测试", "tj": "提交", "gx": "更新", "xc": "下次", "tl": "讨论", "gt": "沟通",
        "qd": "确定", "yj": "研究", "cf": "吃饭", "xb": "下班", "sb": "上班",
        "fh": "发货", "qr": "确认", "ps": "评审", "fp": "复盘", "hy": "会议", "yk": "有空"
    ]

    private func abbreviated(_ code: String) -> String? {
        if code == "sf" { return "是否" }
        guard code.count == 4 || code.count == 6 else { return nil }
        let date = Self.dates[String(code.prefix(2))]
        let time = Self.times[String(code.dropFirst(code.count - 4).prefix(2))]
        let action = Self.actions[String(code.suffix(2))]
        if code.count == 6, let date, let time, let action { return date + time + action }
        if code.count == 4 {
            if let date, let time = Self.times[String(code.suffix(2))] { return date + time }
            if let start = date ?? time, let action { return start + action }
        }
        return nil
    }

    private static func dynamic(_ code: String) -> [String] {
        let formats: [String]
        switch code {
        case "rq", "riqi": formats = ["yyyy-MM-dd", "yyyy年M月d日"]
        case "sj", "shijian": formats = ["HH:mm", "HH:mm:ss"]
        case "rqsj", "sjrq": formats = ["yyyy-MM-dd HH:mm", "yyyy年M月d日 HH:mm"]
        case "xq", "xingqi": formats = ["EEEE"]
        default: return []
        }
        let now = Date()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = Calendar(identifier: .gregorian)
        return formats.map {
            formatter.dateFormat = $0
            return formatter.string(from: now)
        }
    }

    func suggest(_ input: String, options: IMEOptions, flypy: Bool,
                 lookup: (String) -> String?) -> Suggestions {
        var result = Suggestions()
        if options.dynamicPhrases {
            let values = Self.dynamic(input)
            result.alternatives += values
            result.transient.formUnion(values)
        }
        guard input.count >= 2, !flypy, let model = SpellingModel.shared else { return result }
        if let term = phrase(input) {
            if Self.secondary.contains(input) { result.alternatives.append(term) }
            else { result.first.append(term) }
            return result
        }
        let syllables = model.syllables(input)
        if options.mixed {
            if let word = names[input] ?? model.english(input) {
                if syllables == nil || (names[input] != nil && word == word.uppercased() && input.count >= 3) {
                    result.first.append(word)
                } else if names[input] != nil {
                    result.alternatives.append(word)
                }
            }
            if let word = model.mixed(input) {
                result.first.append(word)
            } else if result.first.isEmpty,
                      let word = mixed(input, complete: syllables != nil, model: model, lookup: lookup) {
                result.first.append(word)
            }
        }
        if options.abbreviation, syllables == nil, result.first.isEmpty {
            if let word = abbreviated(input) { result.first.append(word) }
            if let word = model.abbreviation(input) { result.alternatives.append(word) }
        }
        if options.completion, input.count >= 3, syllables == nil, names[input] == nil,
           let initial = input.first {
            let primary = byInitial[initial, default: []]
                .filter { $0 != input && $0.hasPrefix(input) }.compactMap { names[$0] }
            result.alternatives += (primary + model.completions(input)).prefix(2)
        }
        if options.correction, result.first.isEmpty,
           let repair = model.correction(input, valid: syllables),
           let word = phrase(repair.code) ?? lookup(repair.code) {
            if repair.confident { result.first.append(word) }
            else { result.alternatives.append(word) }
        }
        if !options.fuzzy.isEmpty, let syllables {
            for variant in model.fuzzy(syllables, groups: options.fuzzy) {
                if let word = phrase(variant) ?? lookup(variant) { result.alternatives.append(word) }
            }
        }
        return result
    }
}
