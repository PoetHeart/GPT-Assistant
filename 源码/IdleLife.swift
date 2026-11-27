import AppKit

// Draw each item once per cycle, including across the cycle boundary.
struct ShuffleBag<Element: Equatable> {
    let choices: [Element]
    private var remaining: [Element] = []
    private var last: Element?
    init(_ choices: [Element]) { precondition(!choices.isEmpty); self.choices = choices }
    mutating func next() -> Element {
        if remaining.isEmpty {
            remaining = choices.shuffled()
            if remaining.count > 1 && remaining.last == last { remaining.swapAt(0, remaining.count - 1) }
        }
        let value = remaining.removeLast()
        last = value
        return value
    }
}

final class IdleLife {
    // Classic 3-action bag preserved for deterministic unit test coverage.
    private var actions = ShuffleBag(["reading", "stretching", "napping"])
    private var richDayActions = ShuffleBag([
        "reading", "stretching", "napping",
        "tea", "butterfly", "cheek-rest", "yawning", "tail-hug", "tail-groom"
    ])
    private var richNightActions = ShuffleBag([
        "yawning", "napping", "cheek-rest", "tea", "tail-hug", "reading", "yawning", "napping"
    ])
    private var perchActions = ShuffleBag(["perch-read", "perch-dangle"])

    private var lines: [String: ShuffleBag<String>] = [
        "reading": ShuffleBag([
            "咦？这页什么时候夹了片龙鳞？",
            "别翻过去，我还差最后一行。",
            "这只龙的台词，我来念最合适。",
            "记住啦，下次从这页开始。",
            "书里的龙也会晕船呀。",
            "这幅地图得倒过来看……哦！",
            "小字好多，我把书拿近一点。",
            "纸页沙沙响，听着真舒服。",
            "这行诗，轻轻念一遍就记住了。",
            "我猜门后面藏着一只小猫。",
            "原来上一章那把钥匙用在这里。",
            "这页的月亮，画得像我的角。"
        ]),
        "stretching": ShuffleBag([
            "左边翅膀……右边翅膀……好啦。",
            "再伸一点，就能碰到云了。",
            "尾巴也得跟着舒展一下。",
            "这下肩膀轻多了。",
            "一、二、三，指尖再往上。",
            "翅尖碰到头发了，好痒。",
            "嗯——这个懒腰伸得刚刚好。",
            "尾尖画个圈，换个方向。",
            "呼，袖口都滑下来了。",
            "站直的时候，我好像高了一点。",
            "把翅膀展开，比刚才宽这么多。",
            "脚跟落地，慢慢呼口气。"
        ]),
        "napping": ShuffleBag([
            "就眯一下。尾巴借我当枕头。",
            "翅膀收好，尾尖盖好。",
            "梦里那朵云，一定很软。",
            "唔……书签先替我值班。",
            "尾巴好暖，难怪舍不得松手。",
            "给梦里的小船留个座位……",
            "再数一颗星星就好。",
            "我把哈欠藏在袖子里了。",
            "嘘，梦里的面包快烤好了。",
            "把角挪一点，这样枕着舒服。",
            "刚刚梦见一本会自己翻页的书。",
            "要是云有口袋，我就睡在里面。"
        ]),
        "idle": ShuffleBag([
            "我在这儿，慢慢来。",
            "刚才好像有朵云飘过去了。",
            "你忙你的，我陪一会儿。",
            "今天的尾巴特别蓬松。",
            "我的发饰歪了吗？好像还挺正。",
            "你猜，龙会给尾巴起名字吗？",
            "我在练习只动一边的耳朵。",
            "如果桌角开家书店，我想坐窗边。",
            "刚想到一个笑话……自己先笑了。",
            "这儿刚好放得下我和我的尾巴。",
            "今天想喝一小杯桂花茶。",
            "你说，龙鳞能不能当拨片？"
        ]),
        "tap": ShuffleBag([
            "嗯？我在。",
            "看见啦，给你挥挥手。",
            "尾巴也跟你打个招呼。",
            "找我呀？",
            "嘿，接住这一下击掌！",
            "我往这边看啦。",
            "差点以为是只小蝴蝶落下来。",
            "喏，分你一个笑容。",
            "收到一个戳戳，还你一个招手。",
            "是你呀，我认得这个招呼。",
            "等我捋好刘海……好啦！",
            "今天也跟你碰个拳。"
        ]),
        "tapReading": ShuffleBag([
            "等一下，我先夹好书签。",
            "来得正好，这张插画给你看。",
            "嘘，主角刚推开那扇门。",
            "我读到哪儿了？哦，这一段。",
            "想听故事吗？先坐我旁边。",
            "你也猜是小猫偷走了钥匙？",
            "等我念完这个句号就抬头。",
            "这页太好笑了，我给你留着。",
            "你的手指刚好可以指给我看。",
            "我用尾尖压住书页啦，说吧。",
            "要一起看吗？我把书转过来。",
            "你一来，故事就多了一位读者。"
        ]),
        "tapStretching": ShuffleBag([
            "来，跟我一起伸个懒腰。",
            "等我把翅膀收一点，别蹭到你。",
            "你也试试，肩膀轻轻转一圈。",
            "哎呀，数到几了？就当是三！",
            "击掌？好，手已经举起来啦。",
            "刚好够到你，碰个指尖。",
            "你当裁判，两边翅尖齐了吗？",
            "被发现了，我在偷偷踮脚。",
            "给我的伸展动作打几分？",
            "来得巧，陪我做最后一下。",
            "慢一点，我的袖子还挂在角上。",
            "我伸左边，你伸右边，好不好？"
        ]),
        "tapNapping": ShuffleBag([
            "我醒着呢。刚才是尾巴睡着了。",
            "嗯？小面包……啊，是你呀。",
            "让我把眼睛慢慢睁开。",
            "你来得巧，我刚从云上下来。",
            "唔，给我半秒钟收好尾巴。",
            "星星数到一半，你替我记着。",
            "刚才那声哈欠，你听见了吗？",
            "睡醒第一眼就看到你啦。",
            "我的书签呢？哦，还在梦里。",
            "没有赖床，只是枕头太暖。",
            "给你挪个位子，一起歇会儿？",
            "我醒啦，发梢是不是翘起来了？"
        ]),
        "tea": ShuffleBag([
            "桂花刚泡开，热气香香的。",
            "呼——先吹凉一点再喝。",
            "你也记得喝口水润润嗓子呀。",
            "杯底沉着两朵小金桂。",
            "捧着热茶杯，手心都暖起来了。",
            "抿一小口，甜丝丝的刚刚好。",
            "茶香飘到龙角尖上啦。",
            "这杯桂花茶，留了一半香气给你。"
        ]),
        "tapTea": ShuffleBag([
            "小心烫，我先替你吹吹热气。",
            "想尝一口桂花茶吗？给你递过来。",
            "差点把茶杯晃洒啦，还好接得稳！",
            "闻到了吗？是秋天的桂花香。",
            "干杯！用我的小茶杯碰一下。",
            "喝完这口茶，精神又满格啦。"
        ]),
        "butterfly": ShuffleBag([
            "咦，有只发光的小蝴蝶飞过来了！",
            "别动别动……它快停到我鼻尖上了。",
            "轻轻伸手，别吓跑它。",
            "它的翅膀颜色，和我的龙翼好像呀。",
            "扑空啦，它飞得好轻巧。",
            "再见小蝴蝶，替我向云朵问好。"
        ]),
        "tapButterfly": ShuffleBag([
            "嘘——你看，小蝴蝶绕着你手指转呢！",
            "差点就接住它啦，都是你戳我一下。",
            "你也看见那点紫色的微光了对不对？",
            "它飞走啦，不过你留下来陪我就好。"
        ]),
        "cheek-rest": ShuffleBag([
            "就这样托着腮看你忙，也挺有意思的。",
            "你认真想事情的时候，眉头会动一下哦。",
            "不用管我，我就安安静静看着你。",
            "尾巴在后面替我打节拍呢。",
            "托着下巴，脑袋好像没那么重了。",
            "猜猜我刚刚盯了你几秒钟？"
        ]),
        "tapCheekRest": ShuffleBag([
            "嘿嘿，被你发现我在偷看你啦。",
            "手心暖暖的，脸颊也暖暖的。",
            "视线对上啦，分你一个弯弯眼！",
            "戳我脸颊的话，我可要歪头躲开咯。"
        ]),
        "yawning": ShuffleBag([
            "哈啊……眼角蹭到一点困意。",
            "揉揉眼睛，把瞌睡虫赶走。",
            "要是夜深了，你也早点休息呀。",
            "连尾巴尖都跟着打了个小哈欠。",
            "眨眨眼，精神又回来一点啦。",
            "困困的时候，连龙角都想往后靠。"
        ]),
        "tapYawning": ShuffleBag([
            "唔……被你抓到打哈欠啦，不算不算！",
            "揉完眼睛看你，好像更清楚了一点。",
            "我没困，只是替你试一下枕头软不软。",
            "要是一起熬夜的话，记得歇歇眼睛哦。"
        ]),
        "tail-hug": ShuffleBag([
            "把尾巴抱在怀里，安全感满满。",
            "唔……让我在尾巴后面藏一小会儿。",
            "抱紧自己的大尾巴，暖呼呼的。",
            "才没有害羞，只是尾巴刚好路过手边！",
            "下巴垫在尾巴绒毛上，刚刚好。",
            "尾巴尖偷偷翘一下，看你发现没。"
        ]),
        "tapTailHug": ShuffleBag([
            "诶？想摸摸尾巴吗……轻一点就可以哦。",
            "把尾巴分你抱一角，不许拽鳞片呀。",
            "被你一戳，我就不委屈啦。",
            "好啦好啦，把脸从尾巴后面露出来给你看。"
        ]),
        "tail-groom": ShuffleBag([
            "顺着鳞片拍一拍，尾巴就更蓬松啦。",
            "这片小鳞翘起来了，按平它。",
            "把发梢和尾尖一起理顺。",
            "日常保养龙尾，可是很重要的功课！",
            "拍掉一点小灰尘，亮晶晶的。",
            "好啦，从头顶到尾尖都整整齐齐。"
        ]),
        "tapTailGroom": ShuffleBag([
            "你看，刚理好的尾巴是不是超顺滑？",
            "正好差最后一下，你帮我顺顺尾尖吧。",
            "别闹别闹，刚梳整齐的呆毛又翘起来啦！",
            "保养完毕，随时可以陪你开工。"
        ]),
        "perch-dangle": ShuffleBag([
            "坐在窗口边晃晃小腿，视野真不错。",
            "左脚晃一下，右脚晃一下～",
            "从上面往下看你的代码，排得真整齐。",
            "这扇窗沿宽度刚刚好够我和尾巴坐稳。"
        ]),
        "perch-read": ShuffleBag([
            "坐在窗沿上看书，像在屋顶吹风一样。",
            "你在下面忙，我在窗框上面陪你读两页。",
            "小心压好书页，别让风吹跑了。",
            "高处的灯光照在书页上刚刚好。"
        ]),
        "tapPerch": ShuffleBag([
            "坐得稳稳的，不会掉下去放心吧！",
            "抬头就能看到我，是不是很方便？",
            "晃小腿的时候碰到你的光标啦？",
            "这扇窗口借我当小板凳坐一会儿嘛。"
        ]),
        "tapPeek": ShuffleBag([
            "哇！躲在屏幕边偷看也被你发现了！",
            "探出半个脑袋打招呼——嗨！",
            "屏幕外面凉快，借边框扒一会儿～",
            "戳我的话，我就再往外探一点点！"
        ])
    ]

    enum WorkMoment {
        case start, finish, interruption
    }
    private var workLines: [WorkMoment: ShuffleBag<String>] = [
        .start: ShuffleBag([
            "让我托着脸想一想。",
            "收到，尾巴收好，开始干活！",
            "我准备好了，这就开始。",
            "嗯，从哪里想起好呢？",
            "我把书签夹好啦，来干活。",
            "我把翅膀拢好，陪你想。",
            "这一轮我陪你，从第一步开始。",
            "袖口卷好了，动手吧。",
            "有点头绪了，让我再想想。",
            "刚好精神着呢，这就来。",
            "尾巴别晃，我在想事情呢。",
            "好，咱们一件一件来。"
        ]),
        .finish: ShuffleBag([
            "这轮做完啦，来看看结果吧。",
            "收工！刚才的思路理顺啦。",
            "忙完啦，翅膀也伸一下。",
            "最后一点也想清楚啦。",
            "这段告一段落，给你挥个手。",
            "完成啦，我可以松开尾巴了。",
            "好啦，这一轮到这里。",
            "想好了，结果请你过目。",
            "呼，刚才想得好投入。",
            "我先伸伸爪，你慢慢看。",
            "这一轮落笔啦。",
            "做完了！给你一个小小的击掌。"
        ]),
        .interruption: ShuffleBag([
            "这轮先停一下，我在这儿。",
            "好，先歇歇脑袋。",
            "收到，思路就停在这儿。",
            "这段先按个暂停。",
            "我先歇一会儿，等你安排。",
            "停下啦，尾巴也安静了。",
            "咱们歇口气再说。",
            "好，听你的，先到这里。",
            "你慢慢想，我在旁边。",
            "我先坐好，等下一步。",
            "这一轮停住了，叫我我就在。",
            "把翅膀拢起来，先陪你待会儿。"
        ])
    ]

    enum SpatialMoment {
        case perched, slipped, peeked, landed
    }
    private var spatialLines: [SpatialMoment: ShuffleBag<String>] = [
        .perched: ShuffleBag([
            "嘿咻——稳稳坐上窗沿啦！",
            "这扇窗口顶上视野真好，我坐这儿陪你。",
            "找到一个小座位，晃晃靴子歇会儿。",
            "借你的窗口标题栏当观景台啦。"
        ]),
        .slipped: ShuffleBag([
            "呀，窗户挪走啦——要滑下去咯！",
            "诶诶？座位收起来了，我跳下来啦！",
            "呼，小翅膀扑腾一下稳稳落回下面。"
        ]),
        .peeked: ShuffleBag([
            "扒住屏幕边，偷偷探头看你。",
            "藏好一半身子，只露龙角和眼睛！",
            "躲在边边角角，完全不挡你视线哦。"
        ]),
        .landed: ShuffleBag([
            "哒！安全着陆，靴子踩稳啦。",
            "落地满分，裙摆都没乱！",
            "呼——稳稳接住自己啦。"
        ])
    ]

    func workLine(_ moment: WorkMoment) -> String {
        lastSpeech = now()
        return workLines[moment]!.next()
    }

    func spatialLine(_ moment: SpatialMoment, force: Bool = false) -> String? {
        let time = now()
        if !force, let lastSpeech, time - lastSpeech < 18 { return nil }
        lastSpeech = time
        return spatialLines[moment]?.next()
    }

    private var lastSpeech: TimeInterval?
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    // Preserved 3-item rotation contract.
    func nextAction() -> String { actions.next() }

    // Expanded 9-action circadian rotation for live desktop ground idle life.
    func nextGroundAction(hour: Int = Calendar.current.component(.hour, from: Date())) -> String {
        if hour >= 23 || hour < 6 {
            return richNightActions.next()
        }
        return richDayActions.next()
    }

    func nextPerchAction() -> String {
        perchActions.next()
    }

    func proactiveLine(for action: String) -> String? {
        let time = now()
        if let lastSpeech, time - lastSpeech < 60 { return nil }
        lastSpeech = time
        return lines[action]?.next()
    }

    func reply(to action: String) -> String {
        lastSpeech = now()
        switch action {
        case "napping": return lines["tapNapping"]!.next()
        case "reading": return lines["tapReading"]!.next()
        case "stretching": return lines["tapStretching"]!.next()
        case "tea": return lines["tapTea"]!.next()
        case "butterfly": return lines["tapButterfly"]!.next()
        case "cheek-rest", "thinking", "thinking-review", "thinking-wait": return lines["tapCheekRest"]!.next()
        case "yawning": return lines["tapYawning"]!.next()
        case "tail-hug": return lines["tapTailHug"]!.next()
        case "tail-groom": return lines["tapTailGroom"]!.next()
        case "perch-dangle", "perch-read": return lines["tapPerch"]!.next()
        case "peek-left", "peek-right": return lines["tapPeek"]!.next()
        default: return lines["tap"]!.next()
        }
    }
}

final class SpeechBubble {
    private var panel: NSPanel?
    private var text: NSTextField?
    private var dismiss: Timer?

    static func origin(for size: NSSize, pet: NSRect, within area: NSRect) -> NSPoint {
        let center = pet.midX - size.width/2
        let overlap = round(24 * pet.height / 208)
        let above = pet.maxY - overlap
        let below = pet.minY - size.height - 4
        let y = above + size.height <= area.maxY ? above : below
        return NSPoint(x: max(area.minX,min(center,area.maxX-size.width)), y: max(area.minY,min(y,area.maxY-size.height)))
    }

    private func ensureWindow() -> (NSPanel, NSTextField) {
        if let panel, let text { return (panel, text) }
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.isReleasedWhenClosed = false
        let surface = NSVisualEffectView()
        surface.material = .popover
        surface.state = .active
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 12
        surface.layer?.masksToBounds = true
        let label = NSTextField(wrappingLabelWithString: "")
        label.font = .systemFont(ofSize: 13)
        label.textColor = .labelColor
        label.alignment = .center
        label.maximumNumberOfLines = 0
        surface.addSubview(label)
        p.contentView = surface
        panel = p
        text = label
        return (p, label)
    }

    func show(_ line: String, above parent: NSWindow, petFrame: NSRect? = nil) {
        guard parent.isVisible, let area = parent.screen?.visibleFrame else { return }
        dismiss?.invalidate()
        dismiss = nil
        let (p, label) = ensureWindow()
        if p.parent !== parent { p.parent?.removeChildWindow(p) }
        label.stringValue = line
        let width = min(200,ceil(label.attributedStringValue.size().width)+4)
        let height = ceil(label.cell!.cellSize(forBounds: NSRect(x:0,y:0,width:width,height:1000)).height)
        let size = NSSize(width: width+24, height: height+16)
        let anchor = petFrame ?? parent.frame
        p.setFrame(NSRect(origin: Self.origin(for:size,pet:anchor,within:area),size:size), display:false)
        label.frame = NSRect(x:12,y:8,width:width,height:height)
        if p.parent !== parent { parent.addChildWindow(p, ordered:.above) }
        p.orderFrontRegardless()
        let timer = Timer(timeInterval:min(5, max(3,Double(line.count)*0.14)), repeats:false) { [weak self] _ in self?.hide() }
        dismiss = timer
        RunLoop.main.add(timer, forMode:.common)
    }

    func hide() {
        dismiss?.invalidate()
        dismiss = nil
        if let p = panel {
            p.parent?.removeChildWindow(p)
            p.orderOut(nil)
            p.contentView = nil
        }
        panel = nil
        text = nil
    }
}
