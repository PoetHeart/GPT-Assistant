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
    private var actions = ShuffleBag(["reading", "stretching", "napping"])
    private var lines = [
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
        ])
    ]
    enum WorkMoment {
        case start, finish, interruption
    }
    private var workLines: [WorkMoment: ShuffleBag<String>] = [
        .start: ShuffleBag([
            "开工啦，我来敲键盘。",
            "收到，尾巴收好，开始干活！",
            "我准备好了，这就开始。",
            "小键盘摆正，第一下交给我。",
            "我把书签夹好啦，来干活。",
            "翅膀收一收，给键盘腾个位。",
            "这一轮我陪你，从第一步开始。",
            "袖口卷好了，动手吧。",
            "哒、哒，开工的节拍找到了。",
            "刚好精神着呢，这就来。",
            "尾尖坐好，别碰到回车键。",
            "好，咱们一件一件来。"
        ]),
        .finish: ShuffleBag([
            "这轮做完啦，来看看结果吧。",
            "收工！我把小键盘收好啦。",
            "忙完啦，翅膀也伸一下。",
            "最后一下敲完，轮到你看啦。",
            "这段告一段落，给你挥个手。",
            "完成啦，我可以松开尾巴了。",
            "好啦，这一轮到这里。",
            "小键盘下班，结果请你过目。",
            "呼，刚才敲得好投入。",
            "我先伸伸爪，你慢慢看。",
            "这一轮落笔啦。",
            "做完了！给你一个小小的击掌。"
        ]),
        .interruption: ShuffleBag([
            "这轮先停一下，我在这儿。",
            "好，先收起键盘。",
            "收到，我把手从键帽上挪开。",
            "这段先按个暂停。",
            "我先歇一会儿，等你安排。",
            "停下啦，尾巴也安静了。",
            "咱们歇口气再说。",
            "好，听你的，先到这里。",
            "键盘先放旁边，你慢慢想。",
            "我先坐好，等下一步。",
            "这一轮停住了，叫我我就在。",
            "把翅膀拢起来，先陪你待会儿。"
        ])
    ]
    func workLine(_ moment: WorkMoment) -> String {
        lastSpeech = now()
        return workLines[moment]!.next()
    }
    private var lastSpeech: TimeInterval?
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    func nextAction() -> String { actions.next() }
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
        default: return lines["tap"]!.next()
        }
    }
}

final class SpeechBubble {
    private let panel: NSPanel
    private let text = NSTextField(wrappingLabelWithString: "")
    private var dismiss: Timer?
    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let surface = NSVisualEffectView()
        surface.material = .popover
        surface.state = .active
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 12
        surface.layer?.masksToBounds = true
        text.font = .systemFont(ofSize: 13)
        text.textColor = .labelColor
        text.alignment = .center
        text.maximumNumberOfLines = 0
        surface.addSubview(text)
        panel.contentView = surface
    }
    static func origin(for size: NSSize, pet: NSRect, within area: NSRect) -> NSPoint {
        let center = pet.midX - size.width/2
        let above = pet.maxY - 24
        let below = pet.minY - size.height - 4
        let y = above + size.height <= area.maxY ? above : below
        return NSPoint(x: max(area.minX,min(center,area.maxX-size.width)), y: max(area.minY,min(y,area.maxY-size.height)))
    }
    func show(_ line: String, above parent: NSWindow) {
        guard parent.isVisible, let area = parent.screen?.visibleFrame else { return }
        hide()
        text.stringValue = line
        let width = min(200,ceil(text.attributedStringValue.size().width)+4)
        let height = ceil(text.cell!.cellSize(forBounds: NSRect(x:0,y:0,width:width,height:1000)).height)
        let size = NSSize(width: width+24, height: height+16)
        panel.setFrame(NSRect(origin: Self.origin(for:size,pet:parent.frame,within:area),size:size), display:false)
        text.frame = NSRect(x:12,y:8,width:width,height:height)
        parent.addChildWindow(panel, ordered:.above)
        panel.orderFrontRegardless()
        let timer = Timer(timeInterval:min(5, max(3,Double(line.count)*0.14)), repeats:false) { [weak self] _ in self?.hide() }
        dismiss = timer
        RunLoop.main.add(timer, forMode:.common)
    }
    func hide() {
        dismiss?.invalidate()
        dismiss = nil
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }
}
