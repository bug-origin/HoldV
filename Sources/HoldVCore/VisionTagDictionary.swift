import Foundation

/// Curated Apple Vision (`VNClassifyImageRequest`) identifier → Chinese & English search dictionary.
/// Converts raw Vision taxonomy labels (e.g. `domestic_cat`, `laptop_computer`, `bar_chart`) into
/// crisp Chinese display tags plus bilingual search keywords so users can search naturally in Chinese or English.
public enum VisionTagDictionary {

    public struct TagExpansion: Equatable, Sendable {
        /// Short human-readable Chinese tags suitable for UI display (e.g. ["猫", "室内", "宠物"]).
        public let displayTags: [String]
        /// Full deduplicated bilingual searchable string stored in `visual_tags`.
        public let searchableText: String

        public init(displayTags: [String], searchableText: String) {
            self.displayTags = displayTags
            self.searchableText = searchableText
        }
    }

    /// Expands ranked Vision identifiers (highest confidence first) into compact display tags + searchable text.
    public static func expand(identifiers: [String], maxDisplayTags: Int = 5) -> TagExpansion {
        var displayTags: [String] = []
        var displaySeen = Set<String>()
        var searchTokens: [String] = []
        var tokenSeen = Set<String>()

        func addToken(_ token: String) {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let key = trimmed.lowercased()
            if tokenSeen.insert(key).inserted {
                searchTokens.append(trimmed)
            }
        }

        func addDisplay(_ tag: String) {
            guard displayTags.count < maxDisplayTags else { return }
            if displaySeen.insert(tag).inserted {
                displayTags.append(tag)
            }
        }

        for raw in identifiers {
            let normalized = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalized.isEmpty, !ignoredGenericIdentifiers.contains(normalized) else { continue }

            let cleanedEnglish = normalized.replacingOccurrences(of: "_", with: " ")

            if let entry = exactMap[normalized] {
                let displayTag = L10n.resolved == .zhHans ? entry.primary : englishLabel(forPrimary: entry.primary, fallback: cleanedEnglish)
                addDisplay(displayTag)
                addToken(entry.primary)
                for alias in entry.aliases {
                    addToken(alias)
                }
                addToken(cleanedEnglish)
                continue
            }

            // Sub-token fallback matching (e.g., "tabby_cat" -> "cat", "sports_car" -> "car")
            let parts = normalized.split(separator: "_").map(String.init)
            var matchedSubtoken = false
            for part in parts.reversed() {
                if let entry = exactMap[part] {
                    let displayTag = L10n.resolved == .zhHans ? entry.primary : englishLabel(forPrimary: entry.primary, fallback: part)
                    addDisplay(displayTag)
                    addToken(entry.primary)
                    for alias in entry.aliases {
                        addToken(alias)
                    }
                    matchedSubtoken = true
                    break
                }
            }
            addToken(cleanedEnglish)
            if !matchedSubtoken, parts.count == 1, normalized.count >= 3 {
                addToken(normalized)
            }
        }

        return TagExpansion(
            displayTags: displayTags,
            searchableText: searchTokens.joined(separator: " ")
        )
    }

    /// Extracts up to `limit` distinct display tags from stored bilingual `visualTags`,
    /// deduplicating synonyms of already-picked concepts and adapting to the active UI language.
    public static func displayTags(fromSearchableText raw: String?, limit: Int = 3) -> [String] {
        guard let raw, !raw.isEmpty else { return [] }
        let tokens = raw
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
            .filter { !$0.hasPrefix(ImageCapabilityTag.tokenPrefix) }
        var picked: [String] = []
        var seen = Set<String>()
        var suppressedChineseAliases = Set<String>()

        func suppressAliases(forPrimary zhPrimary: String) {
            if let aliases = aliasesByChinesePrimary[zhPrimary] {
                suppressedChineseAliases.formUnion(aliases)
            }
        }

        if L10n.resolved == .zhHans {
            // Prefer distinct Chinese primary concepts first, skipping synonym aliases of already-picked tags
            for token in tokens where token.unicodeScalars.contains(where: { $0.value >= 0x4E00 && $0.value <= 0x9FFF }) {
                if suppressedChineseAliases.contains(token) { continue }
                if seen.insert(token).inserted {
                    picked.append(token)
                    suppressAliases(forPrimary: token)
                    if picked.count >= limit { return picked }
                }
            }
            if picked.isEmpty {
                for token in tokens {
                    if seen.insert(token.lowercased()).inserted {
                        picked.append(token)
                        if picked.count >= limit { break }
                    }
                }
            }
            return picked
        }

        // For non-Chinese UI languages, map distinct canonical Chinese primary tags back to crisp English taxonomy labels
        // (e.g. "猫" -> "Cat", "笔记本电脑" -> "Laptop") while skipping synonyms of already-picked concepts.
        for token in tokens {
            if suppressedChineseAliases.contains(token) { continue }
            if let mapped = chinesePrimaryToEnglish[token] {
                if seen.insert(mapped.lowercased()).inserted {
                    picked.append(mapped)
                    suppressAliases(forPrimary: token)
                    if picked.count >= limit { return picked }
                }
            }
        }
        if picked.count < limit {
            for token in tokens where !token.unicodeScalars.contains(where: { $0.value >= 0x4E00 && $0.value <= 0x9FFF }) {
                let clean = token.prefix(1).uppercased() + token.dropFirst()
                if seen.insert(clean.lowercased()).inserted {
                    picked.append(clean)
                    if picked.count >= limit { break }
                }
            }
        }
        return picked
    }

    private static let aliasesByChinesePrimary: [String: Set<String>] = {
        var map: [String: Set<String>] = [:]
        for entry in exactMap.values {
            map[entry.primary, default: []].formUnion(entry.aliases)
        }
        return map
    }()

    private static let chinesePrimaryToEnglish: [String: String] = {
        var map: [String: String] = [:]
        for (key, entry) in exactMap {
            let formatted = key
                .replacingOccurrences(of: "_", with: " ")
                .split(separator: " ")
                .map { word in
                    let s = String(word)
                    return s == "qr" ? "QR" : (s.prefix(1).uppercased() + s.dropFirst())
                }
                .joined(separator: " ")
            if let existing = map[entry.primary] {
                if formatted.count < existing.count {
                    map[entry.primary] = formatted
                }
            } else {
                map[entry.primary] = formatted
            }
        }
        return map
    }()

    private static func englishLabel(forPrimary primary: String, fallback: String) -> String {
        if let canonical = chinesePrimaryToEnglish[primary] {
            return canonical
        }
        return fallback
            .split(separator: " ")
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }

    // MARK: - Curated Taxonomy Map (220+ high-frequency Vision classes)

    private struct TagEntry {
        let primary: String
        let aliases: [String]
    }

    private static let ignoredGenericIdentifiers: Set<String> = [
        "other", "unknown", "structure", "material", "object", "thing", "adult", "machine"
    ]

    private static let exactMap: [String: TagEntry] = [
        // Animals & Pets
        "cat": TagEntry(primary: "猫", aliases: ["猫咪", "小猫", "宠物", "动物"]),
        "domestic_cat": TagEntry(primary: "猫", aliases: ["猫咪", "小猫", "宠物"]),
        "kitten": TagEntry(primary: "小猫", aliases: ["猫", "猫咪", "宠物"]),
        "dog": TagEntry(primary: "狗", aliases: ["小狗", "狗狗", "宠物", "动物"]),
        "puppy": TagEntry(primary: "小狗", aliases: ["狗", "狗狗", "宠物"]),
        "pet": TagEntry(primary: "宠物", aliases: ["动物"]),
        "animal": TagEntry(primary: "动物", aliases: []),
        "bird": TagEntry(primary: "鸟", aliases: ["小鸟", "动物"]),
        "fish": TagEntry(primary: "鱼", aliases: ["动物", "海洋"]),
        "horse": TagEntry(primary: "马", aliases: ["动物"]),
        "bear": TagEntry(primary: "熊", aliases: ["动物"]),
        "panda": TagEntry(primary: "熊猫", aliases: ["动物"]),
        "rabbit": TagEntry(primary: "兔子", aliases: ["宠物", "动物"]),
        "deer": TagEntry(primary: "鹿", aliases: ["动物"]),
        "tiger": TagEntry(primary: "老虎", aliases: ["动物"]),
        "lion": TagEntry(primary: "狮子", aliases: ["动物"]),
        "elephant": TagEntry(primary: "大象", aliases: ["动物"]),
        "monkey": TagEntry(primary: "猴子", aliases: ["动物"]),
        "butterfly": TagEntry(primary: "蝴蝶", aliases: ["昆虫"]),
        "insect": TagEntry(primary: "昆虫", aliases: []),

        // People & Portraits
        "person": TagEntry(primary: "人物", aliases: ["人", "人像"]),
        "people": TagEntry(primary: "人物", aliases: ["人群", "合影"]),
        "portrait": TagEntry(primary: "人像", aliases: ["人物", "照片", "自拍"]),
        "face": TagEntry(primary: "人脸", aliases: ["人像", "人物"]),
        "selfie": TagEntry(primary: "自拍", aliases: ["人像", "人物"]),
        "crowd": TagEntry(primary: "人群", aliases: ["人物", "聚会"]),
        "child": TagEntry(primary: "儿童", aliases: ["小孩", "人物"]),
        "baby": TagEntry(primary: "婴儿", aliases: ["宝宝", "小孩"]),
        "smile": TagEntry(primary: "微笑", aliases: ["人物", "开心"]),
        "hand": TagEntry(primary: "手", aliases: ["手势"]),
        "wedding": TagEntry(primary: "婚礼", aliases: ["婚纱", "庆祝"]),
        "meeting": TagEntry(primary: "会议", aliases: ["办公", "讨论"]),

        // Screens, Documents, UI & Work
        "screenshot": TagEntry(primary: "截图", aliases: ["屏幕", "界面", "软件"]),
        "document": TagEntry(primary: "文档", aliases: ["文件", "纸张", "文字"]),
        "text": TagEntry(primary: "文字", aliases: ["文本", "文档"]),
        "receipt": TagEntry(primary: "小票", aliases: ["发票", "账单", "收据"]),
        "invoice": TagEntry(primary: "发票", aliases: ["账单", "收据"]),
        "chart": TagEntry(primary: "图表", aliases: ["数据", "统计", "报表"]),
        "graph": TagEntry(primary: "图表", aliases: ["曲线", "数据", "报表"]),
        "diagram": TagEntry(primary: "示意图", aliases: ["流程图", "架构图", "图表"]),
        "map": TagEntry(primary: "地图", aliases: ["导航", "路线"]),
        "book": TagEntry(primary: "书籍", aliases: ["书", "阅读"]),
        "newspaper": TagEntry(primary: "报纸", aliases: ["新闻", "文字"]),
        "magazine": TagEntry(primary: "杂志", aliases: ["封面", "阅读"]),
        "handwriting": TagEntry(primary: "手写", aliases: ["笔记", "文字"]),
        "whiteboard": TagEntry(primary: "白板", aliases: ["笔记", "会议"]),
        "blackboard": TagEntry(primary: "黑板", aliases: ["教学", "文字"]),
        "poster": TagEntry(primary: "海报", aliases: ["宣传", "设计"]),
        "sign": TagEntry(primary: "标志", aliases: ["路牌", "标识"]),
        "logo": TagEntry(primary: "Logo", aliases: ["标志", "商标", "图标"]),
        "qr_code": TagEntry(primary: "二维码", aliases: ["扫码", "qr"]),
        "barcode": TagEntry(primary: "条形码", aliases: ["扫码"]),
        "card": TagEntry(primary: "卡片", aliases: ["名片", "证件"]),
        "envelope": TagEntry(primary: "信封", aliases: ["邮件"]),
        "money": TagEntry(primary: "货币", aliases: ["钞票", "现金"]),
        "calendar": TagEntry(primary: "日历", aliases: ["日程"]),
        "clock": TagEntry(primary: "时钟", aliases: ["时间", "表"]),
        "watch": TagEntry(primary: "手表", aliases: ["腕表"]),

        // Tech & Electronics
        "computer": TagEntry(primary: "电脑", aliases: ["计算机", "屏幕", "办公"]),
        "laptop": TagEntry(primary: "笔记本电脑", aliases: ["电脑", "MacBook", "办公"]),
        "desktop_computer": TagEntry(primary: "台式电脑", aliases: ["电脑", "显示器"]),
        "monitor": TagEntry(primary: "显示器", aliases: ["屏幕", "电脑"]),
        "screen": TagEntry(primary: "屏幕", aliases: ["显示器", "界面"]),
        "keyboard": TagEntry(primary: "键盘", aliases: ["电脑", "外设"]),
        "mouse": TagEntry(primary: "鼠标", aliases: ["电脑", "外设"]),
        "phone": TagEntry(primary: "手机", aliases: ["移动设备", "iPhone"]),
        "mobile_phone": TagEntry(primary: "手机", aliases: ["iPhone", "屏幕"]),
        "smartphone": TagEntry(primary: "手机", aliases: ["智能手机"]),
        "tablet": TagEntry(primary: "平板", aliases: ["iPad"]),
        "camera": TagEntry(primary: "相机", aliases: ["摄影", "镜头"]),
        "headphones": TagEntry(primary: "耳机", aliases: ["音频", "音乐"]),
        "speaker": TagEntry(primary: "音箱", aliases: ["扬声器"]),
        "television": TagEntry(primary: "电视", aliases: ["屏幕"]),
        "electronics": TagEntry(primary: "电子产品", aliases: ["数码", "设备"]),
        "circuit": TagEntry(primary: "电路板", aliases: ["PCB", "芯片", "硬件"]),
        "robot": TagEntry(primary: "机器人", aliases: ["科技", "AI"]),

        // Food & Drink
        "food": TagEntry(primary: "美食", aliases: ["食物", "餐饮", "吃的"]),
        "meal": TagEntry(primary: "餐食", aliases: ["美食", "食物", "饭"]),
        "dish": TagEntry(primary: "菜肴", aliases: ["美食", "食物"]),
        "coffee": TagEntry(primary: "咖啡", aliases: ["饮品", "拿铁"]),
        "tea": TagEntry(primary: "茶", aliases: ["饮品", "奶茶"]),
        "drink": TagEntry(primary: "饮品", aliases: ["饮料", "喝的"]),
        "beverage": TagEntry(primary: "饮料", aliases: ["饮品"]),
        "wine": TagEntry(primary: "红酒", aliases: ["酒", "饮品"]),
        "beer": TagEntry(primary: "啤酒", aliases: ["酒", "饮品"]),
        "cake": TagEntry(primary: "蛋糕", aliases: ["甜品", "美食"]),
        "dessert": TagEntry(primary: "甜品", aliases: ["甜点", "美食"]),
        "bread": TagEntry(primary: "面包", aliases: ["烘焙", "食物"]),
        "pizza": TagEntry(primary: "披萨", aliases: ["美食", "西餐"]),
        "burger": TagEntry(primary: "汉堡", aliases: ["快餐", "美食"]),
        "sushi": TagEntry(primary: "寿司", aliases: ["日料", "美食"]),
        "noodles": TagEntry(primary: "面条", aliases: ["拉面", "美食"]),
        "rice": TagEntry(primary: "米饭", aliases: ["主食", "美食"]),
        "meat": TagEntry(primary: "肉类", aliases: ["美食", "烧烤"]),
        "seafood": TagEntry(primary: "海鲜", aliases: ["美食"]),
        "salad": TagEntry(primary: "沙拉", aliases: ["轻食", "蔬菜"]),
        "fruit": TagEntry(primary: "水果", aliases: ["食物"]),
        "apple": TagEntry(primary: "苹果", aliases: ["水果"]),
        "vegetable": TagEntry(primary: "蔬菜", aliases: ["食材"]),
        "ice_cream": TagEntry(primary: "冰淇淋", aliases: ["甜品"]),
        "restaurant": TagEntry(primary: "餐厅", aliases: ["美食", "探店"]),

        // Vehicles & Transport
        "car": TagEntry(primary: "汽车", aliases: ["车", "轿车", "交通"]),
        "automobile": TagEntry(primary: "汽车", aliases: ["车"]),
        "vehicle": TagEntry(primary: "车辆", aliases: ["汽车", "交通"]),
        "truck": TagEntry(primary: "卡车", aliases: ["货车", "车"]),
        "bus": TagEntry(primary: "公交车", aliases: ["大巴", "交通"]),
        "train": TagEntry(primary: "火车", aliases: ["高铁", "地铁", "交通"]),
        "subway": TagEntry(primary: "地铁", aliases: ["轨道交通"]),
        "bicycle": TagEntry(primary: "自行车", aliases: ["单车", "骑行"]),
        "motorcycle": TagEntry(primary: "摩托车", aliases: ["机车"]),
        "airplane": TagEntry(primary: "飞机", aliases: ["航空", "旅行"]),
        "aircraft": TagEntry(primary: "飞机", aliases: ["航空"]),
        "boat": TagEntry(primary: "船", aliases: ["游艇", "航海"]),
        "ship": TagEntry(primary: "轮船", aliases: ["船", "海运"]),
        "road": TagEntry(primary: "道路", aliases: ["公路", "街道"]),
        "street": TagEntry(primary: "街道", aliases: ["街景", "城市"]),
        "bridge": TagEntry(primary: "桥梁", aliases: ["大桥", "建筑"]),

        // Nature, Scenery & Weather
        "nature": TagEntry(primary: "自然", aliases: ["风景"]),
        "landscape": TagEntry(primary: "风景", aliases: ["自然", "山水"]),
        "sky": TagEntry(primary: "天空", aliases: ["蓝天", "云"]),
        "cloud": TagEntry(primary: "云", aliases: ["天空"]),
        "sunset": TagEntry(primary: "日落", aliases: ["夕阳", "晚霞", "黄昏"]),
        "sunrise": TagEntry(primary: "日出", aliases: ["朝霞", "清晨"]),
        "night": TagEntry(primary: "夜景", aliases: ["夜晚", "星空"]),
        "beach": TagEntry(primary: "海滩", aliases: ["海边", "沙滩", "度假"]),
        "ocean": TagEntry(primary: "大海", aliases: ["海洋", "海边"]),
        "sea": TagEntry(primary: "大海", aliases: ["海边"]),
        "water": TagEntry(primary: "水", aliases: ["水面", "湖泊"]),
        "lake": TagEntry(primary: "湖泊", aliases: ["湖", "风景"]),
        "river": TagEntry(primary: "河流", aliases: ["江河", "水"]),
        "waterfall": TagEntry(primary: "瀑布", aliases: ["风景"]),
        "mountain": TagEntry(primary: "山", aliases: ["山脉", "风景", "户外"]),
        "forest": TagEntry(primary: "森林", aliases: ["树林", "自然"]),
        "tree": TagEntry(primary: "树木", aliases: ["树", "植物"]),
        "plant": TagEntry(primary: "植物", aliases: ["绿植", "盆栽"]),
        "flower": TagEntry(primary: "花朵", aliases: ["鲜花", "花", "植物"]),
        "grass": TagEntry(primary: "草地", aliases: ["草坪", "公园"]),
        "park": TagEntry(primary: "公园", aliases: ["户外", "风景"]),
        "snow": TagEntry(primary: "雪", aliases: ["雪景", "冬天"]),
        "rain": TagEntry(primary: "雨", aliases: ["雨天"]),
        "fire": TagEntry(primary: "火焰", aliases: ["火"]),
        "fireworks": TagEntry(primary: "烟花", aliases: ["夜景", "节日"]),

        // Places, Architecture & Interiors
        "building": TagEntry(primary: "建筑", aliases: ["大楼", "城市"]),
        "architecture": TagEntry(primary: "建筑", aliases: ["设计", "大楼"]),
        "city": TagEntry(primary: "城市", aliases: ["都市", "街景"]),
        "cityscape": TagEntry(primary: "城市风光", aliases: ["城市", "天际线"]),
        "skyscraper": TagEntry(primary: "摩天大楼", aliases: ["高楼", "城市"]),
        "house": TagEntry(primary: "房屋", aliases: ["房子", "住宅"]),
        "home": TagEntry(primary: "家居", aliases: ["室内", "家"]),
        "indoor": TagEntry(primary: "室内", aliases: ["房间"]),
        "outdoor": TagEntry(primary: "户外", aliases: ["室外"]),
        "room": TagEntry(primary: "房间", aliases: ["室内"]),
        "office": TagEntry(primary: "办公室", aliases: ["办公", "工位"]),
        "desk": TagEntry(primary: "书桌", aliases: ["办公桌", "桌面"]),
        "table": TagEntry(primary: "桌子", aliases: ["家具"]),
        "chair": TagEntry(primary: "椅子", aliases: ["家具"]),
        "sofa": TagEntry(primary: "沙发", aliases: ["客厅", "家具"]),
        "bed": TagEntry(primary: "床", aliases: ["卧室", "家具"]),
        "bedroom": TagEntry(primary: "卧室", aliases: ["室内", "家居"]),
        "kitchen": TagEntry(primary: "厨房", aliases: ["室内", "家居"]),
        "bathroom": TagEntry(primary: "浴室", aliases: ["卫生间"]),
        "furniture": TagEntry(primary: "家具", aliases: ["室内", "家居"]),
        "window": TagEntry(primary: "窗户", aliases: ["室内"]),
        "door": TagEntry(primary: "门", aliases: ["建筑"]),
        "shop": TagEntry(primary: "商店", aliases: ["店铺"]),
        "store": TagEntry(primary: "商店", aliases: ["超市", "购物"]),

        // Art, Design, Fashion & Entertainment
        "art": TagEntry(primary: "艺术", aliases: ["画作", "设计"]),
        "painting": TagEntry(primary: "绘画", aliases: ["油画", "艺术"]),
        "drawing": TagEntry(primary: "手绘", aliases: ["插画", "素描"]),
        "illustration": TagEntry(primary: "插画", aliases: ["漫画", "设计"]),
        "cartoon": TagEntry(primary: "卡通", aliases: ["动漫", "二次元", "插画"]),
        "anime": TagEntry(primary: "动漫", aliases: ["二次元", "卡通"]),
        "sculpture": TagEntry(primary: "雕塑", aliases: ["艺术"]),
        "clothing": TagEntry(primary: "服装", aliases: ["衣服", "穿搭"]),
        "shirt": TagEntry(primary: "衬衫", aliases: ["上衣", "衣服"]),
        "dress": TagEntry(primary: "连衣裙", aliases: ["裙子", "服装"]),
        "jacket": TagEntry(primary: "外套", aliases: ["夹克", "衣服"]),
        "shoe": TagEntry(primary: "鞋子", aliases: ["球鞋", "穿搭"]),
        "footwear": TagEntry(primary: "鞋履", aliases: ["鞋子"]),
        "hat": TagEntry(primary: "帽子", aliases: ["配饰"]),
        "glasses": TagEntry(primary: "眼镜", aliases: ["墨镜", "配饰"]),
        "bag": TagEntry(primary: "包", aliases: ["背包", "手提包"]),
        "jewelry": TagEntry(primary: "首饰", aliases: ["珠宝"]),
        "toy": TagEntry(primary: "玩具", aliases: ["手办"]),
        "game": TagEntry(primary: "游戏", aliases: ["电竞", "娱乐"]),
        "sport": TagEntry(primary: "运动", aliases: ["体育", "健身"]),
        "basketball": TagEntry(primary: "篮球", aliases: ["运动"]),
        "football": TagEntry(primary: "足球", aliases: ["运动"]),
        "soccer": TagEntry(primary: "足球", aliases: ["运动"]),
        "tennis": TagEntry(primary: "网球", aliases: ["运动"]),
        "swimming": TagEntry(primary: "游泳", aliases: ["运动"]),
        "music": TagEntry(primary: "音乐", aliases: ["乐器", "演出"]),
        "guitar": TagEntry(primary: "吉他", aliases: ["乐器", "音乐"]),
        "piano": TagEntry(primary: "钢琴", aliases: ["乐器", "音乐"]),
        "concert": TagEntry(primary: "演唱会", aliases: ["音乐", "舞台"]),
        "stage": TagEntry(primary: "舞台", aliases: ["演出", "发布会"])
    ]
}
