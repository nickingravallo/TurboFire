import Foundation
import WebKit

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

struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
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

let presets = RangeTier.device.ranges

struct Setup: Codable, Equatable {
    var rangeTier: RangeTier? = .device

    mutating func adaptDefaults(to tier: RangeTier) {
        guard rangeTier != tier else { return }
        let previous = (rangeTier ?? .full).ranges
        let next = tier.ranges
        for (index, player) in players.enumerated() where ranges[player] == previous[index] {
            ranges[player] = next[index]
        }
        rangeTier = tier
    }

    var ranges = ["hero": presets[0], "villain": presets[1]]
    static func randomBoard() -> [String] {
        Array(deck.shuffled().prefix(3)) + ["", ""]
    }

    var board = Setup.randomBoard()
    var boardComplete: Bool {
        board.count == 5 && board.allSatisfy(deck.contains) && Set(board).count == 5
    }
    var bets = Dictionary(uniqueKeysWithValues: players.map { ($0, ["33","50","100"]) })
    var raise = "2.5"
    var target = "0.25"
    var rareActionCutoff = "2"
    var exploitabilityCheckInterval = "3"

    func request() throws -> [String: Any] {
        guard boardComplete else { throw Problem("Enter all five board cards.") }
        var sizes = [String: [Double]]()
        for player in players {
            guard ranges[player]?.isEmpty == false else { throw Problem("Set a \(player) range before solving.") }
            sizes[player] = try (bets[player] ?? []).filter { !$0.isEmpty }.map {
                guard let value = Double($0), value.isFinite, value > 0 else { throw Problem("Bet sizes must be positive.") }
                return value / 100
            }
        }
        let multiplier = Double(raise)
        guard raise.isEmpty || (multiplier?.isFinite == true && (multiplier ?? 0) > 1) else {
            throw Problem("Raise multiplier must be greater than 1.")
        }
        guard let goal = Double(target), goal.isFinite, goal >= 0 else { throw Problem("Enter a nonnegative exploitability target.") }
        guard let interval = Int(exploitabilityCheckInterval), interval > 0 else { throw Problem("Enter a positive check interval.") }
        let setup: [String:Any] = ["ranges": ranges, "bets": sizes, "raise": multiplier as Any? ?? NSNull()]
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
}

struct Step {
    let path: [Int]
    let board: [Int]
    let node: Position
}

struct SolveEstimate {
    private var samples: [(iteration: Int, best: Double, time: Double)] = []
    private var decay: Double?
    private var pausedAt: Double?
    private var resumedAt: Double?
    private var pausedFor = 0.0
    private var deadline: Double?
    private(set) var projectedIterations = 10000.0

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
        projectedIterations = lastCheck
        deadline = time + (lastCheck - n) * rate
    }

    func label(at now: Double = ProcessInfo.processInfo.systemUptime) -> String {
        if let resumedAt, now - resumedAt < 3 { return "Resuming..." }
        guard let deadline else { return "Estimating time remaining…" }
        let seconds = Int(max(1, ceil(deadline - activeTime(now))))
        return "~\(seconds / 60)m \(String(format: "%02d", seconds % 60))s remaining"
    }
}

@MainActor @Observable final class Game {
    var setup = Setup() {
        didSet {
            UserDefaults.standard.set(try? JSONEncoder().encode(setup), forKey: "setup")
            var previous = oldValue
            previous.rareActionCutoff = setup.rareActionCutoff
            if previous != setup && !steps.isEmpty { clear() }
        }
    }
    var logo = LogoMotion()
    var ready = false
    var error = ""
    var steps = [Step]()
    var index = 0
    var running = false
    var paused = false {
        didSet { estimate.pause(paused) }
    }
    var finishing = false
    var loading = false
    var resumable = false
    var iteration = 0
    var estimate = SolveEstimate()
    var busy: Bool { running || loading }
    private let engine = Engine()
    private var background: BackgroundSolve?

    var statusLabel: String { finishing ? "Finishing" : estimate.label() }

    var solveFraction: Double {
        let completed = max(Double(iteration), engine.completedIterations())
        return min(1, completed / estimate.projectedIterations)
    }

    private func beginBackgroundSolve() {
        let job = BackgroundSolve()
        background = job
        job.begin(self)
    }

    private func endBackgroundSolve(success: Bool) {
        background?.end(success: success)
        background = nil
    }

    func togglePause() {
        guard running, !finishing else { return }
        paused.toggle()
        logo = LogoMotion(paused ? .paused : .spinning, from: logo)
        if paused { endBackgroundSolve(success: true) }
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
        var data = UserDefaults.standard.data(forKey: "setup")
        if data == nil, let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "site") {
            let view = WKWebView()
            view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
            for _ in 0..<100 {
                try? await Task.sleep(for: .milliseconds(20))
                if !view.isLoading { break }
            }
            if let json = try? await view.evaluateJavaScript("localStorage.getItem('turbofire.settings.v1')") as? String {
                data = Data(json.utf8)
            }
        }
        if let data, var saved = try? JSONDecoder().decode(Setup.self, from: data),
           saved.board.count == 5, players.allSatisfy({ saved.bets[$0]?.count == 3 && saved.ranges[$0] != nil }) {
            saved.adaptDefaults(to: .device)
            if saved.board.allSatisfy(\.isEmpty) { saved.board = Setup.randomBoard() }
            setup = saved
        } else { setup = Setup() }
        ready = true
    }

    func discard() {
        let previous = logo
        clear()
        setup.board = Array(setup.board.prefix(3)) + ["", ""]
        if previous.phase != .results { logo = LogoMotion(.discarding, from: previous) }
    }

    func clear() {
        logo = LogoMotion()
        task?.cancel()
        endBackgroundSolve(success: false)
        task = nil
        running = false
        paused = false
        finishing = false
        resumable = false
        steps = []
        branches = [:]
        index = 0
        iteration = 0
        estimate = SolveEstimate()
        error = ""
        engine.run(["clear":true]) { _,_ in }
    }

    func start(resume: Bool = false) {
        let request: [String:Any]
        do { request = try setup.request() }
        catch { self.error = error.localizedDescription; return }
        if !resume { clear() }
        logo = LogoMotion(.spinning)
        running = true
        paused = false
        finishing = false
        resumable = false
        steps = []
        branches = [:]
        error = ""
        beginBackgroundSolve()
        task = Task {
            do {
                try Task.checkCancellation()
                if !resume { _ = try await engine.run(request) }
                let check = Int(setup.exploitabilityCheckInterval) ?? 3
                let target = Double(setup.target) ?? 0
                while iteration < 10000 {
                    while paused && !finishing { try await Task.sleep(for: .milliseconds(100)) }
                    try Task.checkCancellation()
                    if !finishing || iteration == 0 {
                        _ = try await engine.run(["step":true])
                        try Task.checkCancellation()
                        iteration += 1
                    }
                    if !finishing && iteration != 1 && iteration % check != 0 && iteration < 10000 { continue }
                    let value = try await engine.run(["check":true]) as? NSNumber
                    try Task.checkCancellation()
                    let exploit = value?.doubleValue ?? .infinity
                    if exploit <= target || finishing || iteration == 10000 {
                        resumable = finishing && exploit > target && iteration < 10000
                        break
                    }
                    estimate.record(iteration: iteration, exploit: exploit, target: target, interval: check)
                }
                let root = try await position([])
                try Task.checkCancellation()
                steps = [Step(path: [], board: setup.board.prefix(3).compactMap { deck.firstIndex(of:$0) }, node: root)]
                index = 0
            } catch {
                if Task.isCancelled { return }
                self.error = error.localizedDescription
            }
            logo = steps.isEmpty ? LogoMotion() : LogoMotion(.completing, from: logo)
            endBackgroundSolve(success: !steps.isEmpty)
            running = false
            paused = false
            if resumable { estimate.pause(true) }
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
        error = ""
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
            } catch { self.error = error.localizedDescription }
        }
    }
}
