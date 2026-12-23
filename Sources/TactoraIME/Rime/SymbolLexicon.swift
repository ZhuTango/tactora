/// Curated alternatives for common conversation and symbol names. Each row
/// ends with a sequence of graphemes. The preceding keys are Chinese words
/// or unambiguous full-spelling aliases, never double-pinyin codes.
enum SymbolLexicon {
    static func suggestions(input: String, words: [String], flypy: Bool) -> [String] {
        guard input.utf8.count >= 2 else { return [] }
        // Prefer the actual conversion over homophones, e.g. 比耶 / 毕业.
        // Never let a secondary, unrelated conversion override the first word.
        if let word = words.first, word.count > 1, word.first?.isASCII == false, let values = entries[word] {
            return values
        }
        if !flypy, let values = entries[input] { return values }
        // Rime can put an incomplete syllable ahead of the complete phrase.
        if let first = words.first, first.count == 1 {
            if let word = words.dropFirst().first, word.count > 1,
               word.first?.isASCII == false, let values = entries[word] {
                return values
            }
            return entries[first] ?? []
        }
        return []
    }

    private static let entries: [String: [String]] = {
        var result: [String: [String]] = [:]
        for section in [chat, feelings, occasions, nature, food, animals, activities, work, symbols] {
            for row in section.split(whereSeparator: \.isNewline) {
                let fields = row.split(separator: " ")
                guard let glyphs = fields.last else { continue }
                var seen = Set<Character>()
                let values = glyphs.filter { seen.insert($0).inserted }.map(String.init)
                for key in fields.dropLast() {
                    result[String(key)] = values
                }
            }
        }
        return result
    }()

    private static let chat = """
    哈哈 哈哈哈 哈哈哈哈 haha hahaha hahahaha 😂🤣😄😆
    笑死 笑死了 笑死我了 xiaosi xiaosile xiaosiwole 🤣😂😆
    大笑 爆笑 狂笑 baoxiao 😂😆🤣
    笑哭 笑哭了 xiaoku 😂🤣🥹
    微笑 weixiao 🙂😊☺️
    笑脸 xiaolian 😄😃😁😊
    偷笑 窃笑 🤭😏😆
    嘿嘿 heihei 😁😏🤭
    呵呵 hehe 🙂🙃😅
    早安 早上好 zaoan zaoshanghao 🌞☀️🌅☕
    晚安 好梦 睡个好觉 wanan haomeng 🌙😴💤✨
    早呀 早啊 🌞☕🌅
    中午好 下午好 👋☕🌤️
    嗨 哈喽 哈罗 halou 👋😄🙋
    再见 拜拜 回见 明天见 zaijian baibai 👋🙋🙂
    挥手 👋🖐️
    谢谢 多谢 感谢 谢啦 xiexie ganxie 🙏🥰🌹
    拜托 求求了 baituo 🙏🥺🙇
    抱歉 对不起 不好意思 baoqian duibuqi 🙇🙏😔
    辛苦了 辛苦啦 xinkule 💐☕🙏
    不客气 没关系 bukeqi 😊🤝👌
    收到 已收到 shoudao ✅👌🫡
    好的 好哒 好嘞 好滴 haode 👌👍✅
    没问题 没毛病 meiwenti 👌✅👍
    同意 赞同 支持 👍🙋✅
    不行 拒绝 反对 🙅❌👎
    禁止 禁用 🚫⛔🛑
    没事 放心 🙂👌🤗
    在吗 在不在 zaima 👀🙋🤔
    等一下 稍等 dengyixia shaodeng ⏳✋🕐
    加油 冲鸭 冲啊 jiayou 💪🔥✊🚀
    祝贺 恭喜 恭喜恭喜 gongxi 🎉👏🥳🎊
    真棒 太棒了 厉害 牛逼 牛掰 太强了 👍👏🔥💯
    点赞 赞 大拇指 dianzan damuzhi 👍💯👏
    差评 点踩 👎😕❌
    鼓掌 掌声 guzhang zhangsheng 👏🙌🥳
    握手 合作愉快 woshou 🤝🫱🏻‍🫲🏽🙌
    击掌 🙌🖐️👏
    抱拳 作揖 baoquan 🙏🤝🫡
    敬礼 致敬 🫡🙋👏
    胜利 耶 比耶 shengli ✌️🙌🎉
    举手 jushou 🙋✋🙋‍♀️🙋‍♂️
    比心 bixin 🫶💕❤️🫰
    爱心 红心 aixin hongxin ❤️💕💗💖💓
    喜欢 爱了 爱啦 xihuan 🥰❤️😍
    爱你 我爱你 aini woaini ❤️😘🥰🫶
    想你 想念 xiangni 🥹💭💕
    亲亲 飞吻 么么哒 qinqin feiwen memeda 😘💋😚
    拥抱 抱抱 yongbao 🤗🫂🥰
    宝宝 婴儿 宝贝 👶🍼🧸
    心动 xindong 💓💘😍
    心碎 伤心 xinsui 💔😢🥀
    碎了 裂开 liekai 💔🫠😵
    玫瑰 玫瑰花 meigui 🌹💐🥀
    吃瓜 围观 chigua 🍉👀🍿
    路过 溜了 先走了 🏃💨👋
    看看 看一下 瞅瞅 👀🔍👁️
    祈祷 许愿 qidao xuyuan 🙏✨🕯️
    好运 幸运 祝你好运 haoyun 🍀🤞✨
    """

    private static let feelings = """
    开心 快乐 高兴 愉快 kaixin kuaile gaoxing 😊😄🥳😆
    幸福 甜蜜 xingfu 🥰😊💕
    满意 满足 manyi 😌☺️👌
    幸灾乐祸 坏笑 😏🤭😈
    得意 骄傲 自豪 😎😏😌
    调皮 淘气 tiaopi 😜😝🤪
    可爱 萌萌哒 keai 🥰😍🥺🐰
    害羞 脸红 haixiu lianhong ☺️😳🙈
    感动 gandong 🥹😭❤️
    期待 盼望 qidai 🤩🥳✨
    兴奋 激动 xingfen 🤩🥳🙌
    惊喜 🎁🤩😮
    惊讶 吃惊 震惊 惊呆了 jingya zhenjing 😲😮😱🤯
    天啊 天哪 我的天 哇塞 😱😲🤯
    羡慕 眼馋 🤩😍🥺
    流口水 好吃 美味 liukoushui haochi 🤤😋😍
    饥饿 饿了 🤤🍽️😋
    好奇 疑惑 不懂 问号脸 haoqi yihuo 🤔🧐❓
    思考 想想 sikao 🤔💭🧐
    无语 无奈 wuyu wunai 😑🙄😶
    翻白眼 白眼 fanbaiyan 🙄😒
    捂脸 扶额 wulian 🤦🙈🤦‍♀️🤦‍♂️
    尴尬 社死 ganga 😅😬🫠
    流汗 汗颜 liuhan 😅😓💦
    郁闷 不爽 yumen 😒😞😑
    生气 愤怒 气死了 发火 fennu 😠😡🤬💢
    抓狂 崩溃 zhuakuang bengkui 🤯😫😱
    委屈 可怜 weiqu kelian 🥺😢😿
    难过 悲伤 失落 nanguo beishang 😢😞☹️
    失望 shiwang 😞😔😢
    哭 哭哭 大哭 呜呜 难受 kuku daku wuwu 😭😢🥲
    流泪 眼泪 liulei 😢😭🥹💧
    叹气 唉 😮‍💨😔😞
    心疼 安慰 xinteng 😢🫂💗
    着急 焦虑 紧张 jiaolv jinzhang 😰😟😬
    害怕 恐惧 好怕 haipa 😨😱😰
    吓死了 吓人 😱😨👻
    疲惫 累了 好累 haolei 😩😮‍💨😵
    困了 好困 睡觉 睡了 kunle 😴🥱💤
    头晕 晕了 touyun 😵‍💫😵🌀
    生病 感冒 发烧 shengbing ganmao 🤒🤧😷
    恶心 呕吐 exin outu 🤢🤮
    冷死了 好冷 寒冷 haoleng 🥶❄️🧊
    热死了 好热 炎热 haore 🥵🔥☀️
    嘘 保密 秘密 🤫🤐🔒
    闭嘴 bizui 🤐🤫
    无聊 发呆 wuliao fadai 😐🥱😶
    摸鱼 偷懒 moyu 🐟🐠🤫
    酷 帅气 墨镜 😎🕶️🤘
    小丑 xiaochou 🤡🎭
    天使 😇👼🪽
    恶魔 小恶魔 😈👿👹
    幽灵 鬼脸 👻😜🤪
    表情 表情包 emoji biaoqing 😄😂🥹🥰😎🤔
    """

    private static let occasions = """
    生日 生日快乐 庆生 shengri shengrikuaile 🎂🎉🎁🥳🎈
    生日蛋糕 蛋糕 dangao 🎂🍰🧁
    聚会 派对 欢聚 juhui 🥳🎉🎊🪩
    庆祝 欢呼 qingzhu 🎉🎊🥂🙌
    礼物 礼品 liwu 🎁💝💐
    气球 qiqiu 🎈🎊🎉
    烟花 烟火 放烟花 🎆🎇🧨
    新年 新年快乐 跨年 xinnian xinniankuaile kuanian 🎆🎉🧧🥂
    春节 过年 拜年 除夕 chunjie guonian 🧧🧨🏮🎆
    红包 发红包 恭喜发财 hongbao 🧧💰💸
    元宵 元宵节 灯笼 yuanxiao denglong 🏮🌕🥣
    情人节 七夕 qingrenjie 💝🌹💘💌
    妇女节 母亲节 女神节 muqinjie 💐🌷❤️
    清明 清明节 qingming 🌿🌧️🕯️
    劳动节 五一 laodongjie 🛠️💪🎉
    儿童节 六一 ertongjie 🎈🧸🍭
    端午 端午节 龙舟 duanwu duanwujie 🐉🛶🎋
    中秋 中秋节 月饼 zhongqiu zhongqiujie 🥮🌕🐇🏮
    国庆 国庆节 guoqing 🇨🇳🎆🎉
    万圣节 南瓜灯 wanshengjie 🎃👻🦇🕸️
    圣诞 圣诞节 圣诞快乐 平安夜 shengdan shengdanjie 🎄🎅🎁❄️
    圣诞树 shengdanshu 🎄🌲✨
    感恩节 ganenjie 🦃🙏❤️
    感恩 ganen 🙏❤️💐
    结婚 婚礼 婚纱 jiehun hunli 💍💒💐
    戒指 求婚 jiezhi qiuhun 💍💎🌹
    纪念日 jinianri 💕📅🥂
    毕业 毕业季 biye 🎓💐📸
    放假 假期 休假 周末 🏖️🌴🎉
    """

    private static let nature = """
    天气 tianqi ☀️🌥️🌧️❄️
    太阳 阳光 晴天 taiyang yangguang qingtian ☀️🌞🌤️
    日出 清晨 朝阳 richu 🌅🌄☀️
    日落 夕阳 晚霞 黄昏 riluo xiyang 🌇🌅🌆
    月亮 月光 月牙 yueliang yueguang 🌙🌕🌛🌜
    满月 圆月 manyue 🌕🌝🌙
    新月 xinyue 🌑🌒🌙
    星空 夜空 银河 xingkong 🌌🌠✨
    星星 星光 xingxing xingguang ⭐🌟✨💫
    流星 许愿星 🌠💫🌟
    闪亮 闪耀 shanyao ✨🌟💫
    彩虹 caihong 🌈🌦️✨
    云 云朵 多云 阴天 yunduo duoyun ☁️🌥️⛅
    雨 下雨 雨天 小雨 xiayu yutian 🌧️☔💧
    暴雨 雷雨 打雷 leiyu ⛈️🌩️⚡
    闪电 shandian ⚡🌩️⛈️
    雨伞 yusan ☂️☔🌂
    下雪 雪花 雪天 xiaxue xuehua ❄️🌨️☃️
    雪人 xueren ☃️⛄❄️
    大风 刮风 guafeng 🌬️💨🍃
    台风 龙卷风 longjuanfeng 🌪️💨🌬️
    雾 大雾 雾霾 wumai 🌫️😶‍🌫️
    水滴 水珠 水花 shuidi 💧💦🌊
    火 火焰 烈火 大火 huoyan 🔥❤️‍🔥🧯
    爆炸 baozha 💥💣🧨
    炸弹 zhadan 💣💥🧨
    春天 chuntian 🌱🌷🌸🌿
    夏天 xiatian ☀️🍉🏖️🌻
    秋天 qiutian 🍂🍁🌾
    冬天 dongtian ❄️⛄🧣
    花 鲜花 花朵 花束 huaduo 💐🌸🌷🌹
    樱花 桃花 🌸🌺🌷
    向日葵 太阳花 xiangrikui 🌻☀️🌼
    荷花 莲花 hehua lianhua 🪷🌸🌿
    植物 绿植 小草 发芽 🌱🌿🪴
    叶子 树叶 shuye 🍃🍀🍂
    落叶 luoye 🍂🍁🍃
    枫叶 fengye 🍁🍂🍃
    四叶草 幸运草 siyecao 🍀☘️🌿
    三叶草 sanyecao ☘️🍀🌿
    树 大树 森林 senlin 🌳🌲🌴
    竹子 竹林 🎋🎍🐼
    山 高山 雪山 爬山 登山 pashan 🏔️⛰️🧗
    海 大海 海洋 海浪 dahai haiyang 🌊🐬🐚
    沙滩 海边 shatan haibian 🏖️🌊🌴
    海岛 小岛 haidao 🏝️🌴🏖️
    地球 世界 全球 diqiu 🌏🌍🌎🌐
    宇宙 太空 星球 yuzhou taikong 🪐🌌🚀
    """

    private static let food = """
    吃饭 开饭 干饭 chifan ganfan 🍚🍽️🥢😋
    早餐 早饭 zaocan 🍳🥐🥛☕
    午餐 午饭 晚餐 晚饭 wucan wancan 🍱🍚🥗
    夜宵 宵夜 yexiao 🍜🍢🍻
    米饭 mifan 🍚🍱🍙
    便当 盒饭 biandang 🍱🍙🍚
    面条 拉面 泡面 吃面 miantiao lamian 🍜🍝🥢
    火锅 吃火锅 huoguo 🍲🥘🌶️
    外卖 快餐 waimai 🥡🛵🍱
    饺子 水饺 包子 🥟🥢
    烧烤 烤肉 烤串 shaokao kaorou 🍢🍖🥩🔥
    汉堡 汉堡包 hanbao 🍔🍟🍗
    薯条 shutiao 🍟🍔🥤
    炸鸡 zhaji 🍗🍟🍔
    披萨 比萨 pisa 🍕🧀
    寿司 刺身 🍣🍱🥢
    海鲜 螃蟹 haixian pangxie 🦀🦞🦐
    龙虾 小龙虾 longxia 🦞🦐🦀
    虾 大虾 虾仁 🦐🍤🦞
    辣椒 麻辣 lajiao 🌶️🔥🥵
    面包 吐司 mianbao 🍞🥖🥐
    鸡蛋 jidan 🥚🍳
    煎蛋 荷包蛋 hebaodan 🍳🥚
    水果 shuiguo 🍎🍊🍇🍌🍒
    苹果 红苹果 pingguo 🍎🍏
    西瓜 xigua 🍉🍈
    草莓 caomei 🍓🍰
    橘子 橙子 🍊🍋
    柠檬 ningmeng 🍋🍊
    香蕉 xiangjiao 🍌🐒
    桃子 taozi 🍑🌸
    葡萄 putao 🍇🍷
    樱桃 yingtao 🍒🍓
    甜点 甜品 下午茶 tiandian tianpin 🍰🍩🧁🍮
    冰淇淋 冰激凌 雪糕 bingqilin 🍦🍨🍧
    糖果 糖 tangguo 🍬🍭🍫
    巧克力 qiaokeli 🍫🍬🍪
    咖啡 拿铁 美式 coffee kafei ☕🧊🥛
    茶 喝茶 绿茶 hecha 🍵🫖
    奶茶 珍珠奶茶 naicha 🧋🥤
    牛奶 niunai 🥛🍼
    饮料 汽水 yinliao 🥤🧃🍹
    果汁 🧃🍹🥤
    啤酒 喝酒 pijiu hejiu 🍺🍻🥂
    干杯 碰杯 ganbei 🥂🍻🍷
    红酒 葡萄酒 hongjiu 🍷🍾🥂
    香槟 xiangbin 🍾🥂🍷
    """

    private static let animals = """
    猫 猫咪 小猫 猫猫 喵喵 maomi xiaomao 🐱🐈😺🐈‍⬛
    狗 小狗 狗狗 狗子 小狗狗 xiaogou gougou 🐶🐕🐾
    熊猫 大熊猫 xiongmao 🐼🎋
    兔子 小兔 小兔子 tuzi 🐰🐇🥕
    熊 小熊 狗熊 xiaoxiong 🐻🧸
    狐狸 小狐狸 🦊🐾
    老虎 小老虎 laohu 🐯🐅
    狮子 小狮子 🦁🐾
    猴子 猴 houzi 🐵🐒🙈🙉🙊
    猪 小猪 猪猪 🐷🐖🐽
    老鼠 laoshu 🐭🐁🐀
    仓鼠 cangshu 🐹🐭
    牛 小牛 奶牛 🐮🐄🐂
    羊 小羊 绵羊 小绵羊 🐑🐏🐐
    马 小马 马匹 🐴🐎🦄
    龙 神龙 巨龙 🐲🐉
    鸡 小鸡 🐥🐣🐤
    鸟 小鸟 鸟儿 🐦🕊️🐥
    鸭子 小鸭 yazi 🦆🐥
    企鹅 🐧❄️
    袋鼠 🦘🐾
    考拉 树袋熊 kaola 🐨🌿
    大象 daxiang 🐘🐾
    长颈鹿 changjinglu 🦒🌿
    鱼 小鱼 金鱼 🐟🐠🐡
    鲸鱼 蓝鲸 🐋🐳🌊
    海豚 haitun 🐬🌊🐟
    青蛙 qingwa 🐸🌿
    乌龟 海龟 wugui 🐢🌊
    蝴蝶 hudie 🦋🌸
    蜜蜂 小蜜蜂 🐝🍯
    宠物 爪子 chongwu 🐾🐶🐱
    """

    private static let activities = """
    运动 健身 锻炼 yundong jianshen 💪🏋️🏃
    跑步 跑马拉松 paobu 🏃🏃‍♀️🏅
    骑车 骑行 🚴🚲
    游泳 🏊🏊‍♀️🌊
    篮球 lanqiu 🏀⛹️
    足球 zuqiu ⚽🥅
    羽毛球 yumaoqiu 🏸🏆
    网球 wangqiu 🎾🏆
    比赛 冠军 第一名 奖杯 guanjun 🏆🥇🎖️
    游戏 游戏机 打游戏 dayouxi 🎮🕹️👾
    骰子 随机 shaizi 🎲🎯
    扑克 扑克牌 ♠️♥️♣️♦️🃏
    音乐 yinyue 🎵🎶🎧
    听歌 听音乐 耳机 tingge 🎧🎵🎶
    唱歌 麦克风 话筒 changge 🎤🎵🎶
    音符 乐谱 yinfu ♪♫♬♩🎵🎶
    电影 电影院 看电影 dianying 🎬🎥🍿
    拍照 照片 相机 paizhao 📷📸🤳
    摄影 录像 录制 sheying 📹🎥📷
    画画 绘画 艺术 🎨🖌️🖼️
    旅行 旅游 出发 lvyou ✈️🧳🗺️
    飞机 航班 机场 feiji ✈️🛫🛬
    火车 高铁 动车 huoche gaotie 🚄🚅🚆
    地铁 ditie 🚇🚉🚈
    公交 公交车 巴士 公共汽车 gongjiao gongjiaoche 🚌🚍🚏
    汽车 开车 qiche kaiche 🚗🚙🚘
    打车 出租车 chuzuche 🚕🚖🚗
    堵车 红绿灯 duche 🚦🚗🚧
    自行车 单车 zixingche 🚲🚴
    船 轮船 游轮 🚢⛵🛳️
    火箭 发射 huojian 🚀🛰️
    回家 到家 房子 huijia 🏠🏡
    酒店 住宿 🏨🛏️
    购物 购物车 买买买 gouwu 🛒🛍️
    快递 包裹 发货 kuaidi 📦🚚
    医院 医生 看病 🏥🩺💊
    学校 上学 xuexiao 🏫🎒📚
    读书 学习 xuexi 📖📚📝
    书本 书籍 图书 📚📕📖
    笔记本 记事本 📓📒📔
    """

    private static let work = """
    上班 办公 shangban 🏢💼💻
    工作 gongzuo 💼💻🏢
    下班 收工 放工 xiaban 🏃🎉🏠
    加班 熬夜 jiaban aoye 💻🌙☕
    会议 开会 kaihui 📅🗓️📝
    时间 时钟 钟表 shizhong 🕒🕐⏰
    闹钟 提醒 定时 naozhong ⏰🔔⏱️
    等待 计时 沙漏 dengdai shalou ⏳⌛⏱️
    日历 日期 日程 rili riqi 📅🗓️📆
    计划 任务 待办 清单 📋📝✅
    完成 搞定 成功 通过 wancheng gaoding ✅✔️🎉
    失败 错误 取消 shibai cuowu ❌✖️🚫
    重点 重要 标记 📌⭐❗
    提示 注意 警告 风险 jinggao zhuyi ⚠️❗🚨
    小提示 💡ℹ️📝
    公告 通知 广播 📢📣🔔
    安静 静音 勿扰 jingyin 🔕🔇🤫
    目标 进度 mubiao 🎯📈✅
    数据 统计 图表 报表 📊📈📉
    上涨 增长 上升 shangzhang 📈⬆️↗️
    下跌 下降 下降趋势 xiadie 📉⬇️↘️
    灵感 想法 灯泡 linggan dengpao 💡✨🧠
    文档 文件 wenjian wendang 📄📃📝
    文件夹 目录 wenjianjia 📁📂🗂️
    写作 记录 笔记 编辑 备注 biji ✍️📝✏️
    附件 回形针 📎🖇️
    邮件 信封 邮箱 📧✉️📩
    消息 聊天 讨论 xiaoxi liaotian 💬🗨️💭
    电话 联系 打电话 dianhua 📞☎️📱
    手机 📱📲
    电脑 计算机 diannao 💻🖥️⌨️
    键盘 jianpan ⌨️🖥️
    鼠标 shubiao 🖱️🖲️
    电池 dianchi 🔋🪫⚡
    充电 chongdian 🔌🔋⚡
    网络 信号 wifi wangluo 📶🌐📡
    搜索 查询 放大镜 sousuo fangdajing 🔍🔎
    链接 网址 🔗🌐
    地址 定位 位置 地图 dingwei 📍🗺️🧭
    保存 存储 baocun 💾💿🗄️
    下载 接收 xiazai 📥⬇️⤵️
    上传 发送 shangchuan 📤⬆️⤴️
    删除 垃圾桶 shanchu 🗑️❌
    设置 shezhi ⚙️🛠️🔧
    工具 维修 gongju 🛠️🔧🔨
    安全 保护 上锁 密码 anquan 🔒🛡️🔑
    解锁 jiesuo 🔓🔑🗝️
    钥匙 🔑🗝️🔓
    漏洞 故障 bug 🐛🪲⚠️
    钱 赚钱 财富 工资 现金 zhuanqian 💰💵💸
    支付 付款 转账 fukuan 💳💸💰
    """

    private static let symbols = """
    箭头 方向箭头 jiantou →←↑↓↔⇒
    右箭头 向右 右转 youjiantou →➡️⇒↗↘
    左箭头 向左 左转 zuojiantou xiangzuo ←⬅️⇐↖↙
    上箭头 向上 shangjiantou ↑⬆️⇧⇑
    下箭头 向下 xiajiantou xiangxia ↓⬇️⇩⇓
    双向箭头 双箭头 左右箭头 shuangxiangjiantou ↔⇔⇄⇌↕
    对号 打勾 勾号 正确 duihao gouhao ✅✓☑️✔️
    叉号 打叉 错号 chahao dacha ❌✗✘✖️
    方框 复选框 勾选框 fangkuang ☐☑☒□■
    问号 疑问号 wenhao ？❓❔⁇
    感叹号 叹号 惊叹号 gantanhao tanhao ！❗❕‼️⁉️
    省略号 shengluehao shenglvehao …⋯︙
    破折号 横线 连接号 pozhehao hengxian —–─－
    分隔符 分隔线 fengexian ─━│┄┈
    竖线 竖杠 shuxian │┃∣‖
    圆点 中点 项目符号 yuandian zhongdianhao •·●◦‧
    引号 双引号 yinhao shuangyinhao “”
    单引号 danyinhao ‘’
    直角引号 zhijiaoyinhao 「」『』
    括号 圆括号 小括号 kuohao xiaokuohao （）
    方括号 中括号 fangkuohao zhongkuohao 【】［］
    六角括号 liujiaokuohao 〔〕
    空心括号 kongxinkuohao 〖〗
    单书名号 danshuminghao 〈〉
    双书名号 shuangshuminghao 《》
    双直角引号 shuangzhijiaoyinhao 『』
    尖括号 jiankuohao 〈〉＜＞⟨⟩
    法式引号 fashiyinhao «»‹›
    大括号 dakuohao ｛｝
    书名号 shuminghao 《》〈〉
    斜杠 xiegang ／∕＼
    反斜杠 fanxiegang ＼⧵／
    波浪 波浪号 bolanghao ～≈∼〰️
    特殊符号 符号 teshufuhao fuhao ※★→✓◆♥
    星号 五角星 wujiaoxing ★☆✦✧✳︎✴︎
    爱心符号 桃心 taoxin ♥♡❥❤️
    圆圈 圆形 空心圆 yuanquan ○●◎◉⚪⚫
    正方形 方块 fangkuai □■◻︎◼︎▪︎▫︎
    三角 三角形 sanjiaoxing ▲△▼▽▶︎◀︎
    菱形 lingxing ◆◇◈♦︎
    男女 性别 xingbie ♂♀⚥
    男性 男性符号 男符号 ♂⚥
    女性 女性符号 女符号 ♀⚥
    无限 无穷 无穷大 wuqiong wuqiongda ∞♾️
    大于 大于号 dayuhao ＞≥≫
    小于 小于号 xiaoyuhao ＜≤≪
    大于等于 dayudengyu ≥≧⩾
    小于等于 xiaoyudengyu ≤≦⩽
    等于 等号 dengyu denghao ＝≈≡
    不等于 不等号 budengyu ≠≢≈
    约等于 近似 约等号 yuedengyu ≈≃≅
    加减 加减乘除 四则运算 jiajian jiajianchengchu ＋−×÷±
    加号 jiahao ＋➕⊕
    减号 jianhao −－➖
    乘号 乘以 chenghao ×✕✖️⋅
    除号 除以 chuhao chuyi ÷∕➗
    正负 正负号 zhengfuhao ±∓
    根号 平方根 genhao pingfanggen √∛∜
    平方 pingfang ²³⁴
    平方米 平米 pingfangmi ㎡㎠㎢
    平方厘米 pingfanglimi ㎠㎡㎟
    平方公里 平方千米 pingfanggongli ㎢㎡㎠
    立方 lifang ³²⁴
    立方米 lifangmi ㎥㎤㎣
    立方厘米 lifanglimi ㎤㎥㎣
    百分号 baifenhao ％‰‱
    千分号 qianfenhao ‰％‱
    万分号 wanfenhao ‱‰％
    分数 二分之一 erfenzhiyi ½⅓¼
    三分之一 sanfenzhiyi ⅓⅔½
    三分之二 sanfenzhier ⅔⅓½
    四分之一 sifenzhiyi ¼¾½
    四分之三 sifenzhisan ¾¼½
    圆周率 yuanzhoulv πΠ
    数学 公式 shuxue ∑∫√∞π≈
    积分 积分号 jifenhao ∫∬∭
    求和 求和符号 qiuhe qiuhefuhao ∑Σ∏
    微分 偏导 weifen ∂∆∇
    属于 ∈∉∋
    集合 ∪∩⊆
    空集 kongji ∅∈∉
    交集 ∩∪⊆
    并集 ∪∩⊇
    角度 度数 jiaodu °∠′
    直角 zhijiao ∟∠°
    温度 摄氏度 摄氏 sheshidu ℃℉°
    华氏度 华氏 huashidu ℉℃°
    货币 货币符号 huobi ¥$€£₩₹
    人民币 元符号 renminbi ￥¥
    美元 美金 meiyuan $＄💵
    欧元 ouyuan €💶£
    英镑 yingbang £💷€
    日元 riyuan ¥💴￥
    韩元 hanyuan ₩￦💵
    版权 banquan ©®™
    注册商标 zhuceshangbiao ®™©
    商标 shangbiao ™®©
    快捷键 修饰键 kuaijiejian ⌘⌥⌃⇧⎋⇥
    命令键 command cmd ⌘⌥⌃⇧
    选项键 option alt ⌥⌘⌃
    控制键 control ctrl ⌃⌥⌘
    换挡键 shift ⇧⇪⌘
    退出键 esc ⎋⌫⏏
    删除键 delete ⌫⌦⌧
    制表键 tab ⇥⇤↹
    回车 换行 huiche huanhang ↵⏎↩
    序号 编号 xuhao bianhao ①②③
    圈一 圆圈一 ①❶⑴
    圈二 圆圈二 quaner ②❷⑵
    圈三 圆圈三 quansan ③❸⑶
    圈四 圆圈四 quansi ④❹⑷
    圈五 圆圈五 ⑤❺⑸
    圈六 圆圈六 quanliu ⑥❻⑹
    圈七 圆圈七 ⑦❼⑺
    圈八 圆圈八 quanba ⑧❽⑻
    圈九 圆圈九 quanjiu ⑨❾⑼
    圈十 圆圈十 ⑩❿⑽
    罗马数字 luomashuzi ⅠⅡⅢⅣⅤⅥ
    """
}
