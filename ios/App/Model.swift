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

let suitedCombos = Dictionary(uniqueKeysWithValues: hands.filter { $0.hasSuffix("s") }.map { hand in
    (hand, "shdc".map { suit in String([hand.first!, suit, hand.dropFirst().first!, suit]) })
})
private let rangeKeys = Set(hands + suitedCombos.values.flatMap { $0 })

extension Dictionary where Key == String, Value == Double {
    func frequency(_ hand: String) -> Double {
        let base = self[hand] ?? 0
        guard let combos = suitedCombos[hand] else { return base }
        return combos.reduce(0.0) { $0 + (self[$1] ?? base) } / 4
    }

    mutating func setFrequency(_ value: Double, for hand: String, combo: String? = nil) {
        let keys = suitedCombos[hand] ?? []
        if let combo {
            self[combo] = value
            let base = self[hand] ?? 0
            guard keys.allSatisfy({ (self[$0] ?? base) == value }) else { return }
        }
        for key in keys { removeValue(forKey: key) }
        self[hand] = value == 0 ? nil : value
    }
}

func parseCSV(_ data: Data) throws -> Weights {
    let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
    guard lines.first?.lowercased().replacingOccurrences(of: " ", with: "") == "hand,weight" else {
        throw Problem("Use a CSV with a hand,weight header.")
    }
    var result = Weights()
    for line in lines.dropFirst() {
        let row = line.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard row.count == 2, rangeKeys.contains(row[0]), result[row[0]] == nil,
              let value = Double(row[1]), (0...1).contains(value) else { throw Problem("Invalid hand or weight.") }
        result[row[0]] = value
    }
    guard hands.contains(where: { result.frequency($0) > 0 }) else { throw Problem("The file contains no positive weights.") }
    var normalized = result.filter { $0.value > 0 && $0.key.count != 4 }
    for (hand, combos) in suitedCombos {
        for combo in combos {
            if let value = result[combo], value != (result[hand] ?? 0) {
                normalized.setFrequency(value, for: hand, combo: combo)
            }
        }
    }
    return normalized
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
        switch memory {
        case (11 << 30)...: self = .full
        case 8_000_000_000...: self = .large
        case (5 << 30)...: self = .medium
        default: self = .small
        }
    }

    static let device: RangeTier = {
        #if targetEnvironment(simulator)
        let environment = ProcessInfo.processInfo.environment
        switch environment["SIMULATOR_MODEL_IDENTIFIER"] {
        case "iPhone12,1", "iPhone12,3", "iPhone12,5", "iPhone12,8", "iPhone13,1", "iPhone13,2",
             "iPhone14,4", "iPhone14,5", "iPhone14,6": return .small
        case "iPhone13,3", "iPhone13,4", "iPhone14,2", "iPhone14,3", "iPhone14,7", "iPhone14,8",
             "iPhone15,2", "iPhone15,3", "iPhone15,4", "iPhone15,5": return .medium
        case "iPhone16,1", "iPhone16,2", "iPhone17,1", "iPhone17,2", "iPhone17,3", "iPhone17,4",
             "iPhone17,5", "iPhone18,3", "iPhone18,5": return .large
        case "iPhone18,1", "iPhone18,2", "iPhone18,4", "iPhone19,2", "iPhone19,3", "iPhone19,4": return .full
        default: break
        }
        #endif
        return RangeTier(memory: ProcessInfo.processInfo.physicalMemory)
    }()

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
        preview = hands.map { weights.frequency($0) }
    }

    static let defaults = Setup.deviceRanges.map(RangePreset.init)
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
    private var defaultsVersion: Int? = 5

    mutating func adaptDefaults(to tier: RangeTier) {
        if (defaultsVersion ?? 0) < 3 {
            if ranges == Self.starterRanges, pot == PotSettings(),
               Set(board.prefix(3)) == Set(Self.starterFlop),
               (defaultsVersion == 2 && raise == "2" && bets == Self.starterBets) ||
               (defaultsVersion == nil && raise.isEmpty && (bets == Self.starterBets || players.allSatisfy({ bets[$0] == ["50", "", ""] }))) {
                bets = Self.starterBets
                raise = Self.starterRaise
            }
        }
        let version = defaultsVersion ?? 0
        guard version < 5 || rangeTier != tier else { return }
        let previous = (rangeTier ?? .full).ranges
        let next = Self.defaultRanges(for: tier)
        let usedStarter = version < 4 || (version == 4 && rangeTier == .medium)
        for (index, player) in players.enumerated() {
            if ranges[player] == previous[index] || (usedStarter && ranges[player] == Self.starterRanges[player]) {
                ranges[player] = next[index]
            }
        }
        defaultsVersion = 5
        rangeTier = tier
    }

    private static func defaultRanges(for tier: RangeTier) -> [Weights] {
        let presets = tier.ranges
        guard presets.allSatisfy({ !$0.isEmpty }) else { return players.map { starterRanges[$0]! } }
        return presets
    }

    static let deviceRanges = defaultRanges(for: .device)
    var ranges = Dictionary(uniqueKeysWithValues: zip(players, Setup.deviceRanges))
    var board = Array(repeating: "", count: 5)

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

    static var tutorial: Setup {
        var setup = Setup()
        setup.board = ["Qs", "8s", "3h", "5d", "2c"]
        setup.ranges = starterRanges
        setup.bets = Dictionary(uniqueKeysWithValues: players.map { ($0, ["50", "", ""]) })
        return setup
    }

    mutating func restoreBoard() {
        guard board.count == 5 else {
            board = Array(repeating: "", count: 5)
            return
        }
        var used = Set<String>()
        for i in board.indices where !deck.contains(board[i]) || !used.insert(board[i]).inserted {
            board[i] = ""
        }
    }

    func request() throws -> [String: Any] {
        guard boardComplete else { throw Problem("Enter all five board cards.") }
        var sizes = [String: [Double]]()
        for player in players {
            guard hands.contains(where: { (ranges[player]?.frequency($0) ?? 0) > 0 }) else { throw Problem("Set a \(player) range before solving.", in: .ranges) }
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
        return ["board": board.prefix(3).joined(), "setup": setup]
    }
}

struct Move: Decodable, Identifiable {
    let label: String
    let chips: Int
    let choice: Int
    let frequency: Double?
    var id: Int { choice }
    var title: String { chips == 0 ? label : "\(label) \(chips)" }

    func fraction(in data: [Double]) -> Double? {
        guard choice >= 0, choice < data.count - 1 else { return nil }
        return data[choice + 1]
    }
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
    let suited: [String: [Double]]?
    let ranges: [[[Double]]]

    func suitRow(_ hand: Int, _ suit: Int) -> [Double]? {
        suited?["\(hand)-\(suit)"]
    }
    let showdown: Showdown?
}

struct Step: Decodable {
    let path: [Int]
    let board: [Int]
    let node: Position
}

struct TreeRange {
    let visible: Set<Int>
    let shared: Set<Int>
    let showdown: Showdown?

    init(steps: [Step], index: Int, player: Int, cutoff: Double) {
        let step = steps[index]
        var ranges = step.node.ranges.map { rows in
            Set(rows.indices.filter { (rows[$0].first ?? 0) > 0 })
        }
        if cutoff > 0 {
            for (prior, choice) in zip(steps.prefix(index), step.path) {
                guard let actor = prior.node.player,
                      let move = prior.node.actions?.first(where: { $0.choice == choice }) else { continue }
                let rows = prior.node.ranges[actor]
                ranges[actor] = ranges[actor].filter { (move.fraction(in: rows[$0]) ?? 0) >= cutoff }
            }
        }
        showdown = step.node.showdown
        if let showdown {
            shared = ranges[0].intersection(ranges[1])
            visible = ranges[0].union(ranges[1]).filter { showdown.hands[$0] != nil }
        } else {
            shared = []
            visible = ranges[player]
        }
    }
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
            if player == node.player, let combos = suitedCombos[hands[i]] {
                for suit in combos.indices {
                    if let values = node.suitRow(i, suit) {
                        lines.append(combos[suit] + " " + values.map(number).joined(separator: " "))
                    }
                }
            }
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
        deadline = time + (lastCheck - n) * rate
    }

    func remaining(at now: Double = ProcessInfo.processInfo.systemUptime) -> Double? {
        let time = activeTime(now)
        guard let deadline, deadline > time else { return nil }
        return deadline - time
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
        guard !paused, !finishing, let remaining = estimate.remaining() else { return nil }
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
           players.allSatisfy({ saved.bets[$0]?.count == 3 && saved.ranges[$0] != nil }) {
            saved.adaptDefaults(to: .device)
            saved.restoreBoard()
            setup = saved
        } else { setup = Setup() }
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
        loading = false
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
                _ = try await engine.run(request)
                try Task.checkCancellation()
                try await runIterations()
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

    private func runIterations() async throws {
        var iteration = 0
        let limit = 10000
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
            if !finishing && iteration != 1 && iteration % check != 0 && iteration < limit { continue }
            let value = try await engine.run(["check":true]) as? NSNumber
            try Task.checkCancellation()
            let exploit = value?.doubleValue ?? .infinity
            if exploit <= target || finishing || iteration == limit {
                break
            }
            estimate.record(iteration: iteration, exploit: exploit, target: target, interval: check)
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
