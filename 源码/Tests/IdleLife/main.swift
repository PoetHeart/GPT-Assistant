import AppKit

let life = IdleLife()
let choices: Set<String> = ["reading", "napping", "stretching"]
var last: String?
for _ in 0..<100 {
    let cycle = (0..<3).map { _ in life.nextAction() }
    precondition(Set(cycle) == choices && cycle.first != last)
    last = cycle.last
}

for hour in [12, 23] {
    let idleActions = (0..<9).map { _ in life.nextGroundAction(hour: hour) }
    precondition(idleActions.contains("cheek-rest"))
}

var now = 0.0
life.now = { now }
// Exercise the public dialogue paths, including two independently shuffled rounds.
var allLines = Set<String>()
func verifyPool(_ draw: () -> String) {
    var previous: String?
    var firstCycle = Set<String>()
    for cycle in 0..<2 {
        var seen = Set<String>()
        for _ in 0..<12 {
            let line = draw()
            precondition(line != previous && seen.insert(line).inserted)
            previous = line
        }
        if cycle == 0 {
            precondition(allLines.isDisjoint(with: seen))
            allLines.formUnion(seen)
            firstCycle = seen
        } else { precondition(seen == firstCycle) }
    }
}
for name in choices.union(["idle"]) {
    verifyPool {
        guard let line = life.proactiveLine(for: name) else { fatalError("Missing dialogue") }
        now += 59
        precondition(life.proactiveLine(for: name) == nil)
        now += 1
        return line
    }
    verifyPool { life.reply(to: name) }
    now += 60
}
for moment in [IdleLife.WorkMoment.start, .finish, .interruption] {
    verifyPool { life.workLine(moment) }
}
precondition(allLines.count == 132 && life.proactiveLine(for: "idle") == nil)

let area = NSRect(x: -1440, y: 80, width: 1440, height: 850)
let size = NSSize(width: 210, height: 44)
for x in [area.minX, area.midX, area.maxX - 192] {
    for y in [area.minY, area.midY, area.maxY - 208] {
        let pet = NSRect(x: x, y: y, width: 192, height: 208)
        let bubble = NSRect(origin: SpeechBubble.origin(for: size, pet: pet, within: area), size: size)
        precondition(area.contains(bubble))
        if y == area.maxY - 208 { precondition(bubble.maxY <= pet.minY) }
    }
}
print("Passed action rotation, dialogue cooldowns, tap response and bubble placement.")
