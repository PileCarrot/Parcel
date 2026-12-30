import Foundation

/// Which 大类 a new task belongs in, worked out on the phone from its words: what 大类 are called, common words
/// per subject, and where the user filed similar tasks before. Nothing is sent anywhere.
private struct Subject {
    /// Found in the name of a 大类 that is about this.
    let names: [String]
    /// Found in the words of a task that is about this. Latin ones match whole words.
    let words: [String]

    static let all = [
        Subject(names: ["旅行", "旅游", "出行", "城市", "想去", "地方", "景点"],
                words: ["旅行", "旅游", "机票", "酒店", "民宿", "签证", "行程", "景点", "徒步", "海岛", "古镇", "城堡", "自由行", "短途游", "深度游", "一日游",
                        "flight", "hotel", "hostel", "visa", "trip", "travel", "airbnb"]),
        Subject(names: ["文化", "艺术", "展", "演出", "旅行"],
                words: ["博物馆", "美术馆", "展览", "看展", "画展", "音乐会", "演唱会", "话剧", "音乐剧", "歌剧", "剧院", "museum", "gallery", "musical", "exhibition"]),
        Subject(names: ["菜", "食谱", "做饭", "烹饪", "下厨", "美食", "料理", "厨房"],
                words: ["菜谱", "食谱", "做菜", "家常菜", "下饭菜", "红烧", "清蒸", "糖醋", "宫保", "麻婆", "凉拌", "鱼香", "水煮", "空气炸锅", "面条", "拌面", "炒面", "拉面",
                        "意面", "炒饭", "焖饭", "盖饭", "咖喱", "豆腐", "排骨", "鸡翅", "鸡腿", "牛腩", "牛排", "五花肉", "里脊", "蛋糕", "饼干", "面包", "红豆包", "甜品",
                        "布丁", "沙拉", "三明治", "饺子", "馄饨", "包子", "煎饼", "寿司", "寿喜", "火锅", "麻辣烫", "炖汤", "煲汤", "鸡汤", "炒蛋", "炒肉", "蛋羹", "鸡丁", "肉丝", "土豆丝",
                        "recipe", "pasta", "curry", "tiramisu", "brownie"]),
        Subject(names: ["餐厅", "探店", "美食", "想吃"],
                words: ["餐厅", "探店", "咖啡店", "咖啡馆", "下午茶", "早午餐", "小酒馆", "restaurant", "cafe", "brunch"]),
        Subject(names: ["电影", "影视", "剧", "动漫", "想看"],
                words: ["电影", "剧集", "追剧", "看剧", "美剧", "英剧", "韩剧", "日剧", "动漫", "动画片", "番剧", "新番", "纪录片", "综艺", "movie", "film", "netflix"]),
        Subject(names: ["看书", "读书", "书单", "阅读", "小说", "想读"],
                words: ["看书", "读书", "书单", "小说", "读完", "novel", "kindle"]),
        Subject(names: ["学业", "科研", "课", "作业", "学习", "复习", "考试"],
                words: ["作业", "复习", "考试", "论文", "课程", "上课", "课件", "课表", "网课", "录屏", "预习", "期末", "期中", "文献", "实验报告", "导师", "毕设", "小组作业",
                        "essay", "coursework", "lecture", "dissertation", "canvas", "exam"]),
        Subject(names: ["职业", "求职", "实习", "就业", "找工作"],
                words: ["简历", "求职", "实习", "面试", "秋招", "春招", "校招", "社招", "内推", "网申", "岗位", "投递", "作品集", "职业咨询",
                        "cv", "resume", "offer", "linkedin", "internship", "interview", "portfolio"]),
        Subject(names: ["项目", "开发", "软件", "编程", "创业"],
                words: ["开发", "代码", "编程", "原型", "上架", "修复", "部署", "app", "bug", "github", "agent", "api", "vibe", "demo"]),
        Subject(names: ["运动", "健身", "锻炼", "健康"],
                words: ["跑步", "健身", "瑜伽", "游泳", "拉伸", "运动", "减肥", "锻炼身体", "普拉提", "滑冰", "滑雪", "羽毛球", "网球", "攀岩", "gym", "yoga", "pilates"]),
        Subject(names: ["健康", "医疗", "看病"],
                words: ["看病", "医院", "体检", "牙医", "看牙", "挂号", "配药", "疫苗", "复诊", "gp", "dentist"]),
        Subject(names: ["社交", "朋友", "聚会", "人际"],
                words: ["聚会", "聚餐", "约饭", "朋友", "过生日", "派对", "见面", "party"]),
        Subject(names: ["家务", "生活", "日常", "杂事"],
                words: ["打扫", "洗衣", "洗碗", "收拾", "倒垃圾", "买菜", "枕套", "床单", "被套", "快递", "超市", "房租", "水电", "搬家", "理发", "剪头发", "寄件"]),
        Subject(names: ["购物", "想买", "买"], words: ["想买", "下单", "购物", "淘宝", "代购", "amazon"]),
        Subject(names: ["兴趣", "爱好"],
                words: ["摄影", "拍照", "画画", "手绘", "吉他", "钢琴", "手工", "观鸟", "拍鸟", "钓鱼", "乐器", "编织", "钩针"])
    ]

    /// Countries and cities say 旅行, but less than other words do: 「伦敦的实习」 is about work.
    static let places = [
        "伦敦", "巴黎", "爱丁堡", "剑桥", "牛津", "曼城", "曼彻斯特", "利物浦", "布里斯托", "约克", "巴斯", "布莱顿", "格拉斯哥", "贝尔法斯特", "都柏林",
        "威尔士", "苏格兰", "爱尔兰", "英格兰", "罗马", "米兰", "佛罗伦萨", "威尼斯", "那不勒斯", "西西里", "巴塞罗那", "马德里", "塞维利亚", "里斯本", "波尔图",
        "阿姆斯特丹", "鹿特丹", "布鲁塞尔", "柏林", "慕尼黑", "汉堡", "维也纳", "萨尔茨堡", "布拉格", "布达佩斯", "华沙", "苏黎世", "日内瓦", "雅典", "圣托里尼",
        "哥本哈根", "斯德哥尔摩", "奥斯陆", "赫尔辛基", "雷克雅未克", "伊斯坦布尔", "卡帕多奇亚", "开罗", "迪拜", "马拉喀什", "纽约", "波士顿", "旧金山", "洛杉矶",
        "西雅图", "芝加哥", "多伦多", "温哥华", "悉尼", "墨尔本", "东京", "大阪", "京都", "奈良", "北海道", "札幌", "冲绳", "首尔", "釜山", "济州", "曼谷", "清迈",
        "普吉", "新加坡", "吉隆坡", "巴厘岛", "河内", "岘港", "北京", "上海", "广州", "深圳", "杭州", "苏州", "南京", "成都", "重庆", "西安", "武汉", "长沙", "厦门",
        "青岛", "大理", "丽江", "昆明", "三亚", "桂林", "拉萨", "新疆", "西藏", "云南", "敦煌", "哈尔滨", "景德镇", "泉州", "香港", "澳门", "台北",
        "英国", "法国", "意大利", "西班牙", "葡萄牙", "德国", "荷兰", "比利时", "瑞士", "奥地利", "捷克", "匈牙利", "希腊", "冰岛", "挪威", "瑞典", "芬兰", "丹麦",
        "土耳其", "埃及", "摩洛哥", "非洲", "欧洲", "日本", "韩国", "泰国", "越南", "澳大利亚", "新西兰", "加拿大",
        "london", "paris", "edinburgh", "cambridge", "oxford", "rome", "berlin", "tokyo"
    ]
}

private struct Words {
    let text: String
    /// Whole Latin words: 「app」 isn't in 「apple」.
    let latin: Set<String>
    /// Pairs of Chinese characters and longer Latin words, to compare tasks by.
    let tokens: Set<String>

    private static let common: Set<String> = ["一下", "一个", "一次", "完成", "准备", "今天", "明天", "整理", "看看", "开始", "继续", "这个", "时间", "试试", "想要", "安排", "确认", "核实"]

    init(_ string: String) {
        text = string.lowercased()
        latin = Set(text.split { !($0.isASCII && $0.isLetter) }.map(String.init))
        var tokens = latin.filter { $0.count >= 3 }
        for run in text.split(whereSeparator: { $0.isASCII || !$0.isLetter }) {
            for pair in zip(run, run.dropFirst()) { tokens.insert(String([pair.0, pair.1])) }
        }
        self.tokens = tokens.subtracting(Self.common)
    }

    func has(_ word: String) -> Bool { word.first?.isASCII == true ? latin.contains(word) : text.contains(word) }
}

extension ParcelData {
    /// The 大类 a new task most likely goes in, nil when its words don't say. `list`: the open one, preferred when
    /// two fit alike. Notes only count when the title says nothing, e.g. a link shared from another app.
    func guessCategory(title: String, notes: String = "", list: UUID? = nil) -> String? {
        guess(Words(title), learning: true, list: list) ?? guess(Words(String(notes.prefix(300))), learning: false, list: list)
    }

    private func guess(_ words: Words, learning: Bool, list: UUID?) -> String? {
        guard !words.text.isEmpty else { return nil }
        let names = categoryGroups(current: nil).flatMap(\.names).filter { $0 != TaskCategory.unsorted && $0 != "其他" }
        var scores: [String: Double] = [:]

        for subject in Subject.all {
            let hits = subject.words.filter(words.has).count
            var score = hits == 0 ? 0 : 2 + 0.2 * Double(min(hits - 1, 3))
            if subject.names.contains("旅行"), Subject.places.contains(where: words.has) { score += 1 }
            guard score > 0 else { continue }
            for name in names where subject.names.contains(where: name.contains) { scores[name] = max(scores[name] ?? 0, score) }
        }
        // The title says the 大类 itself, or half of one like 「旅行与文化」.
        for name in names {
            let parts = name.lowercased().split { "与和及、/&· ！!".contains($0) }.map(String.init)
            if parts.contains(where: { $0.count >= 2 && words.has($0) }) { scores[name, default: 0] += 2 }
        }
        if learning {
            var seen: [String: [String: Int]] = [:]
            for task in tasks {
                guard let name = category(of: task), names.contains(name) else { continue }
                for token in Words(task.title).tokens.intersection(words.tokens) { seen[token, default: [:]][name, default: 0] += 1 }
            }
            var learned: [String: Double] = [:]
            for counts in seen.values {
                let total = Double(counts.values.reduce(0, +))
                // One earlier task alone counts half: it takes two words in common, or two tasks.
                for (name, count) in counts { learned[name, default: 0] += Double(count) / total * min(1, Double(count) / 2) }
            }
            for (name, score) in learned where score >= 1 { scores[name, default: 0] += min(score, 2.5) }
        }

        guard let best = scores.values.max(), best >= 1 else { return nil }
        let top = names.filter { best - (scores[$0] ?? 0) < 0.01 }
        return top.first { list != nil && info($0).listID == list } ?? top.first
    }
}
