import Foundation
import UIKit

let players = ["hero", "villain"]
let ranks = Array("AKQJT98765432")
let hands = (0..<169).map { index -> String in
    let i = index / 13, j = index % 13
    return String([ranks[min(i,j)], ranks[max(i,j)]]) + (i == j ? "" : i < j ? "s" : "o")
}
let deck = "shdc".flatMap { suit in "23456789TJQKA".map { String([$0, suit]) } }
let suits = Array("♠♥♦♣")

func cardName(_ id: Int) -> String {
    String([ranks[12 - id % 13], suits[id / 13]])
}

struct Problem: LocalizedError, Identifiable {
    let id = UUID()
    let errorDescription: String?
    let section: SectionID
    init(_ text: String, in section: SectionID = .solver) {
        errorDescription = text
        self.section = section
    }
}

typealias Weights = [String: Double]

func parseCSV(_ data: Data) throws -> Weights {
    let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
    guard lines.first?.lowercased().replacingOccurrences(of: " ", with: "") == "hand,weight" else {
        throw Problem("Use a CSV with a hand,weight header.")
    }
    var result = Weights()
    for line in lines.dropFirst() {
        let row = line.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard row.count == 2, hands.contains(row[0]), result[row[0]] == nil,
              let value = Double(row[1]), (0...1).contains(value) else { throw Problem("Invalid hand or weight.") }
        result[row[0]] = value
    }
    guard result.values.contains(where: { $0 > 0 }) else { throw Problem("The file contains no positive weights.") }
    return result.filter { $0.value > 0 }
}

private let fullRanges = ["bb_3bet", "sb_call_3bet"].map { name -> Weights in
    guard let url = Bundle.main.url(forResource: name, withExtension: "csv", subdirectory: "hu_bb_vs_sb"),
          let range = try? parseCSV(Data(contentsOf: url)) else { return [:] }
    return range
}

enum RangeTier: Int, Codable {
    case small = 4
    case medium = 6
    case large = 8
    case full = 12

    init(memory: UInt64) {
        switch memory >> 30 {
        case 11...: self = .full
        case 7...: self = .large
        case 5...: self = .medium
        default: self = .small
        }
    }

    static let device = RangeTier(memory: ProcessInfo.processInfo.physicalMemory)

    var ranges: [Weights] {
        if self == .full { return fullRanges }
        var hero = "AA KK QQ JJ TT AKo AQo AKs AQs AJs"
        var villain = "JJ TT 99 88 77 AQo AJo AQs AJs KQs"
        if self != .small {
            hero += " 99 AJo KQo ATs A5s KQs KJs QJs JTs"
            villain += " 66 ATo KQo ATs KJs KTs QJs JTs T9s"
        }
        if self == .large {
            hero += " 88 77 ATo KJo A9s A8s A4s KTs QTs T9s"
            villain += " 55 44 KJo QJo A9s A8s K9s QTs J9s 98s"
        }
        return [hero, villain].enumerated().map { index, list in
            let allowed = Set(list.split(separator: " ").map(String.init))
            return fullRanges[index].filter { allowed.contains($0.key) }
        }
    }
}

struct RangePreset: Sendable {
    let weights: Weights
    let preview: [Double]

    init(_ weights: Weights) {
        self.weights = weights
        preview = hands.map { weights[$0] ?? 0 }
    }

    static let defaults = RangeTier.device.ranges.map(RangePreset.init)
}

struct PotSettings: Codable, Equatable {
    var startingPot = "40"
    var heroStack = "80"
    var villainStack = "80"

    var total: Int? {
        guard let pot = Int32(startingPot), let hero = Int32(heroStack), let villain = Int32(villainStack),
              pot > 0, hero > 0, villain > 0 else { return nil }
        let sum = Int(pot) + Int(hero) + Int(villain)
        return sum <= Int32.max ? sum : nil
    }
}

struct Setup: Codable, Equatable {
    var rangeTier: RangeTier? = .device
    private var defaultsVersion: Int? = 3

    mutating func adaptDefaults(to tier: RangeTier) {
        if (defaultsVersion ?? 0) < 3 {
            if ranges == Self.starterRanges, pot == PotSettings(),
               Set(board.prefix(3)) == Set(Self.starterFlop),
               (defaultsVersion == 2 && raise == "2" && bets == Self.starterBets) ||
               (defaultsVersion == nil && raise.isEmpty && (bets == Self.starterBets || players.allSatisfy({ bets[$0] == ["50", "", ""] }))) {
                bets = Self.starterBets
                raise = Self.starterRaise
            }
            defaultsVersion = 3
        }
        guard rangeTier != tier else { return }
        let previous = (rangeTier ?? .full).ranges
        let next = tier.ranges
        for (index, player) in players.enumerated() where ranges[player] == previous[index] {
            ranges[player] = next[index]
        }
        rangeTier = tier
    }

    var ranges = starterRanges
    static func randomBoard() -> [String] {
        Array(deck.shuffled().prefix(5))
    }

    var board = Setup.randomBoard()
    var boardComplete: Bool {
        board.count == 5 && board.allSatisfy(deck.contains) && Set(board).count == 5
    }
    var bets = starterBets
    private var potSettings: PotSettings?
    var pot: PotSettings {
        get { potSettings ?? PotSettings() }
        set { potSettings = newValue }
    }
    var raise = starterRaise
    var target = "2"
    var rareActionCutoff = "2"

    private static let starterFlop = ["Qs", "8s", "3s"]
    private static let starterRaise = "2.5"
    private static let starterBets = Dictionary(uniqueKeysWithValues: players.map { ($0, ["33", "52", "100"]) })
    private static let starterRanges: [String: Weights] = [
        "hero": "AA KK QQ JJ TT AKo AQo AKs AQs AJs",
        "villain": "JJ TT 99 88 77 AQo AJo AQs AJs KQs"
    ].mapValues { list in
        Dictionary(uniqueKeysWithValues: list.split(separator: " ").map { (String($0), 1.0) })
    }

    static func starter() -> Setup {
        var setup = Setup()
        setup.board = starterFlop.shuffled() + deck.filter { !starterFlop.contains($0) }.shuffled().prefix(2)
        return setup
    }

    func request() throws -> [String: Any] {
        guard boardComplete else { throw Problem("Enter all five board cards.") }
        var sizes = [String: [Double]]()
        for player in players {
            guard ranges[player]?.isEmpty == false else { throw Problem("Set a \(player) range before solving.", in: .ranges) }
            sizes[player] = try (bets[player] ?? []).filter { !$0.isEmpty }.map {
                guard let value = Double($0), value.isFinite, value > 0 else { throw Problem("Bet sizes must be positive.", in: .actions) }
                return value / 100
            }
        }
        let multiplier = Double(raise)
        guard raise.isEmpty || (multiplier?.isFinite == true && (multiplier ?? 0) > 1) else {
            throw Problem("Raise multiplier must be greater than 1.", in: .actions)
        }
        guard let goal = Double(target), goal.isFinite, goal >= 0 else { throw Problem("Enter a nonnegative exploitability target.", in: .settings) }
        guard pot.total != nil, let startingPot = Int(pot.startingPot),
              let heroStack = Int(pot.heroStack), let villainStack = Int(pot.villainStack) else {
            throw Problem("Use positive whole numbers for the pot and stacks with a total up to 2147483647.", in: .actions)
        }
        let setup: [String:Any] = ["ranges": ranges, "bets": sizes, "raise": multiplier as Any? ?? NSNull(),
                                   "startingPot": startingPot, "heroStack": heroStack, "villainStack": villainStack]
        let starter = Set(board.prefix(3)) == Set(Self.starterFlop) && ranges == Self.starterRanges
            && bets == Self.starterBets && multiplier == Double(Self.starterRaise) && goal == 2 && pot == PotSettings()
        return ["board": board.prefix(3).joined(), "setup": setup, "starter": starter]
    }
}

struct Move: Decodable, Identifiable {
    let label: String
    let chips: Int
    let choice: Int
    let frequency: Double?
    var id: Int { choice }
    var title: String { chips == 0 ? label : "\(label) \(chips)" }
}

struct Showdown: Decodable {
    let overall: Double?
    let hands: [Double?]
}

struct Position: Decodable {
    let kind: String
    let pot: Int
    let stacks: [Int]
    let winner: Int?
    let player: Int?
    let cards: [Int]?
    let actions: [Move]?
    let ranges: [[[Double]]]
    let showdown: Showdown?
}

struct Step {
    let path: [Int]
    let board: [Int]
    let node: Position
}

func spotReport(steps: [Step], index: Int, hand: Int?) -> String {
    let step = steps[index]
    let node = step.node
    func number(_ value: Double) -> String {
        String(format: "%.4g", locale: Locale(identifier: "en_US_POSIX"), value)
    }
    var lines = [
        "Analyze this poker spot. Explain why the players took the previous actions and compare the available choices at the current spot. Use the supplied frequencies to explain the strategy, including any mixed actions. Distinguish likely reasons from solver results.",
        "Board " + step.board.map { deck[$0] }.joined(separator: " "),
        "Pot \(node.pot), hero stack \(node.stacks[0]), villain stack \(node.stacks[1])"
    ]
    if let hand { lines.append("Focus on " + hands[hand]) }
    for (i, prior) in steps.prefix(index).enumerated() {
        let choice = step.path[i]
        if let actor = prior.node.player, let action = prior.node.actions?.first(where: { $0.choice == choice }) {
            lines.append("Pot \(prior.node.pot), \(players[actor]) \(action.title)")
        } else {
            lines.append("Deal " + deck[choice])
        }
    }
    if let actor = node.player, let actions = node.actions {
        lines.append(players[actor] + " to act. Range frequencies")
        for action in actions {
            lines.append(action.title + " " + (action.frequency.map { number(100 * $0) + "%" } ?? "unknown"))
        }
    } else if let winner = node.winner {
        lines.append(players[winner] + " wins by fold")
    } else if let result = node.showdown {
        lines.append("Showdown. Hero pot share " + (result.overall.map { number(100 * $0) + "%" } ?? "unknown"))
    } else {
        lines.append(step.board.count == 3 ? "Awaiting turn" : "Awaiting river")
    }
    lines.append("Each hand starts with its current range weight. For the acting player, the remaining values are action probabilities in the order above, as fractions.")
    for player in players.indices {
        lines.append(players[player])
        for (i, row) in node.ranges[player].enumerated() where (row.first ?? 0) > 0 {
            lines.append(hands[i] + " " + row.map(number).joined(separator: " "))
        }
    }
    return lines.joined(separator: "\n")
}

struct SolveEstimate {
    private var samples: [(iteration: Int, best: Double, time: Double)] = []
    private var decay: Double?
    private var pausedAt: Double?
    private var resumedAt: Double?
    private var pausedFor = 0.0
    private var deadline: Double?
    private var starterStart: Double?
    private(set) var projectedIterations = 10000.0

    mutating func resumeStarter(after completed: Int) {
        projectedIterations = Double(completed + 1)
        starterStart = activeTime(ProcessInfo.processInfo.systemUptime)
    }

    mutating func beginStarterCheck(at now: Double = ProcessInfo.processInfo.systemUptime) {
        guard let starterStart else { return }
        let time = activeTime(now)
        deadline = time + (time - starterStart)
        self.starterStart = nil
    }

    private func activeTime(_ now: Double) -> Double {
        (pausedAt ?? now) - pausedFor
    }

    mutating func pause(_ paused: Bool, at now: Double = ProcessInfo.processInfo.systemUptime) {
        if paused {
            resumedAt = nil
            pausedAt = pausedAt ?? now
        } else if let start = pausedAt {
            resumedAt = now
            pausedFor += now - start
            pausedAt = nil
        }
    }

    mutating func record(iteration: Int, exploit: Double, target: Double, interval: Int,
                         at now: Double = ProcessInfo.processInfo.systemUptime) {
        guard exploit.isFinite, iteration > (samples.last?.iteration ?? 0) else { return }
        starterStart = nil
        let time = activeTime(now)
        let best = min(samples.last?.best ?? exploit, exploit)
        samples.append((iteration, best, time))
        if samples.count > 4 { samples.removeFirst() }
        guard let first = samples.first, iteration > first.iteration, time > first.time else { return }
        let rate = (time - first.time) / Double(iteration - first.iteration)
        let n = Double(iteration)
        if best > 0 && best < first.best {
            decay = (log(first.best) - log(best)) / log(n / Double(first.iteration))
        }
        var finish = 10000.0
        if target > 0 {
            guard let decay, decay > 0 else { return }
            finish = min(finish, n * pow(best / target, 1 / decay))
        }
        let step = Double(interval)
        let nextCheck = (floor(n / step) + 1) * step
        let lastCheck = min(10000, max(nextCheck, ceil(finish / step) * step))
        projectedIterations = lastCheck
        deadline = time + (lastCheck - n) * rate
    }

    func remaining(completed: Double, at now: Double = ProcessInfo.processInfo.systemUptime) -> Double? {
        let time = activeTime(now)
        if let deadline { return deadline > time ? deadline - time : nil }
        guard let starterStart else { return nil }
        let fraction = completed - (projectedIterations - 1)
        guard fraction > 0.05, fraction < 1 else { return nil }
        return (time - starterStart) * (2 - fraction) / fraction
    }

    func label(at now: Double = ProcessInfo.processInfo.systemUptime) -> String {
        if let resumedAt, now - resumedAt < 3 { return "Resuming..." }
        guard let deadline else { return "Estimating time remaining…" }
        let seconds = Int(max(1, ceil(deadline - activeTime(now))))
        return "~\(seconds / 60)m \(String(format: "%02d", seconds % 60))s remaining"
    }
}

@MainActor @Observable final class Game {
    private let practice: Bool

    init(practicePresets: [RangePreset]? = nil) {
        practice = practicePresets != nil
        presets = practicePresets ?? []
    }

    var setup = Setup() {
        didSet {
            guard !practice else { return }
            UserDefaults.standard.set(try? JSONEncoder().encode(setup), forKey: "setup")
            if let problem = error, problem.section != .solver {
                do {
                    _ = try setup.request()
                    error = nil
                } catch let next as Problem where next.section == problem.section {
                    if next.errorDescription != problem.errorDescription { error = next }
                } catch {
                    self.error = nil
                }
            }
            var previous = oldValue
            previous.rareActionCutoff = setup.rareActionCutoff
            if previous != setup && !steps.isEmpty { clear() }
        }
    }
    var logo = LogoMotion()
    private(set) var presets = [RangePreset]()
    var ready = false
    var error: Problem?
    var steps = [Step]()
    var index = 0
    var running = false
    var paused = false {
        didSet { estimate.pause(paused) }
    }
    var finishing = false
    var loading = false
    var estimate = SolveEstimate()
    var busy: Bool { running || loading }
    private let engine = Engine()
    private var background: BackgroundSolve?

    var statusLabel: String { finishing ? "Finishing" : estimate.label() }

    var solveDeadline: Date? {
        guard !paused, !finishing, let remaining = estimate.remaining(completed: engine.completedIterations()) else { return nil }
        return Date().addingTimeInterval(remaining)
    }

    private var resumeOnReturn = false

    func suspendSolve() {
        guard running, !paused, !finishing else { return }
        resumeOnReturn = true
        paused = true
        logo = LogoMotion(.paused, from: logo)
        background?.refresh()
    }

    func returnToApp() {
        background?.releaseProcessing()
        if resumeOnReturn {
            resumeOnReturn = false
            if running && paused && !finishing {
                paused = false
                logo = LogoMotion(.spinning, from: logo)
                background?.refresh()
            }
        }
        dismissCompletedSolve()
    }

    func requestBackgroundProcessing() {
        background?.requestProcessing()
    }

    func dismissCompletedSolve() {
        if !running { endBackgroundSolve() }
    }

    private func beginBackgroundSolve() {
        endBackgroundSolve()
        let job = BackgroundSolve()
        background = job
        job.begin(self)
    }

    private func endBackgroundSolve() {
        background?.end()
        background = nil
    }

    func togglePause() {
        guard running, !finishing else { return }
        paused.toggle()
        logo = LogoMotion(paused ? .paused : .spinning, from: logo)
        if paused { endBackgroundSolve() }
        else { beginBackgroundSolve() }
    }

    func finishEarly() {
        guard running, paused, !finishing else { return }
        finishing = true
        logo = LogoMotion(.fast, from: logo)
        beginBackgroundSolve()
    }

    private var task: Task<Void, Never>?
    private var branches = [[Int]:[Step]]()

    func restore() async {
        guard !ready else { return }
        let preload = Task.detached(priority: .userInitiated) { RangePreset.defaults }
        await BackgroundSolve.dismissPreviousActivities()
        let data = UserDefaults.standard.data(forKey: "setup")
        presets = await preload.value
        if let data, var saved = try? JSONDecoder().decode(Setup.self, from: data),
           saved.board.count == 5, players.allSatisfy({ saved.bets[$0]?.count == 3 && saved.ranges[$0] != nil }) {
            saved.adaptDefaults(to: .device)
            var available = deck.filter { !saved.board.contains($0) }.shuffled()
            for i in saved.board.indices where saved.board[i].isEmpty {
                saved.board[i] = available.removeLast()
            }
            setup = saved
        } else { setup = Setup.starter() }
        ready = true
    }

    func discard() {
        let previous = logo
        clear()
        if previous.phase != .results { logo = LogoMotion(.discarding, from: previous) }
    }

    func clear() {
        logo = LogoMotion()
        resumeOnReturn = false
        task?.cancel()
        endBackgroundSolve()
        task = nil
        running = false
        paused = false
        finishing = false
        steps = []
        branches = [:]
        index = 0
        estimate = SolveEstimate()
        error = nil
        engine.run(["clear":true]) { _,_ in }
    }

    func start() {
        guard !busy else { return }
        let request: [String:Any]
        do { request = try setup.request() }
        catch { self.error = error as? Problem ?? Problem(error.localizedDescription); return }
        clear()
        logo = LogoMotion(.spinning)
        running = true
        beginBackgroundSolve()
        task = Task {
            do {
                try Task.checkCancellation()
                let completed = try await engine.run(request) as? NSNumber
                try Task.checkCancellation()
                var iteration = completed?.intValue ?? 0
                if iteration > 0 { estimate.resumeStarter(after: iteration) }
                let limit = (iteration / 10000 + 1) * 10000
                let firstCheck = iteration + 1
                let check = 3
                let target = Double(setup.target) ?? 0
                while iteration < limit {
                    while paused && !finishing { try await Task.sleep(for: .milliseconds(100)) }
                    try Task.checkCancellation()
                    if !finishing || iteration == 0 {
                        _ = try await engine.run(["step":true])
                        try Task.checkCancellation()
                        iteration += 1
                    }
                    if !finishing && iteration != firstCheck && iteration % check != 0 && iteration < limit { continue }
                    if iteration == firstCheck { estimate.beginStarterCheck() }
                    let value = try await engine.run(["check":true]) as? NSNumber
                    try Task.checkCancellation()
                    let exploit = value?.doubleValue ?? .infinity
                    if exploit <= target || finishing || iteration == limit {
                        break
                    }
                    estimate.record(iteration: iteration, exploit: exploit, target: target, interval: check)
                }
                finishing = true
                background?.refresh()
                let root = try await position([])
                try Task.checkCancellation()
                steps = [Step(path: [], board: setup.board.prefix(3).compactMap { deck.firstIndex(of:$0) }, node: root)]
                index = 0
            } catch {
                if Task.isCancelled { return }
                self.error = error as? Problem ?? Problem(error.localizedDescription)
            }
            logo = steps.isEmpty ? LogoMotion() : LogoMotion(.completing, from: logo)
            resumeOnReturn = false
            if steps.isEmpty || UIApplication.shared.applicationState == .active {
                endBackgroundSolve()
            } else {
                background?.end(completed: true)
            }
            running = false
            paused = false
            finishing = false
        }
    }

    private func position(_ path: [Int]) async throws -> Position {
        guard let json = try await engine.run(["path":path]) as? String else { throw Problem("Branch is unavailable.") }
        return try JSONDecoder().decode(Position.self, from: Data(json.utf8))
    }

    func advance(_ choice: Int) {
        guard !busy else { return }
        loading = true
        error = nil
        Task {
            defer { loading = false }
            var branch = Array(steps.prefix(index+1))
            if index+1 < steps.count { branches[steps[index+1].path] = steps }
            var next: Int? = choice
            do {
                while let selected = next, let last = branch.last {
                    let path = last.path + [selected]
                    if let saved = branches.removeValue(forKey: path) { branch = saved; break }
                    let board = last.board + (last.node.kind == "deal" ? [selected] : [])
                    let node = try await position(path)
                    branch.append(Step(path:path, board:board, node:node))
                    next = nil
                    if let cards = node.cards, board.count < 5 {
                        if let id = deck.firstIndex(of: setup.board[board.count]), cards.contains(id) { next = id }
                        else if cards.count == 1 { next = cards.first }
                    }
                }
                steps = branch
                index = branch.count - 1
            } catch { self.error = error as? Problem ?? Problem(error.localizedDescription) }
        }
    }
}
