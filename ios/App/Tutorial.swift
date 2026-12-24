import SwiftUI

enum Lesson: Int, CaseIterable {
    case welcome, ranges, villain, opponent, actions, board, river, solve
    case flop, bet, call, turn, riverCall, showdown, complete

    var position: Int? {
        switch self {
        case .flop, .bet: 0
        case .call: 1
        case .turn: 3
        case .riverCall: 7
        case .showdown, .complete: 8
        default: nil
        }
    }

    var targetHand: String? {
        switch self {
        case .ranges, .flop: "JJ"
        case .opponent: "AKs"
        default: nil
        }
    }

    var selectedHand: Int? {
        self == .bet ? hands.firstIndex(of: "JJ") : nil
    }

    var hint: (title: String, text: String) {
        switch self {
        case .welcome:
            ("Welcome to TurboFire!", "TurboFire is a free game theory optimal poker solver which is a study tool for poker enthusiasts and professionals.")
        case .ranges:
            ("Build a range", "A range is the set of hands a player can hold. Tap JJ to add pocket jacks to Hero’s range.")
        case .villain:
            ("Switch players", "The slider sets how often Hero holds JJ. Tap Villain to edit the other player’s range.")
        case .opponent:
            ("Add a suited hand", "The s means both cards share a suit. Tap AKs to add all four suited ace-king combinations to Villain’s practice range.")
        case .actions:
            ("Size a bet", "Tap 50 in Hero’s row. A bet of 50% puts 20 chips into a pot of 40.")
        case .board:
            ("Set the board", "The first three cards are the flop, followed by the turn and river. Tap the empty river slot to pick the last card.")
        case .river:
            ("Set the board", "Tap 2♣ to set the river. All five cards must be set before you can solve.")
        case .solve:
            ("Play the sample hand", "Tap Play to open a saved solve with 40 in the pot and 80 chips each. Your own hands solve on this device.")
        case .flop:
            ("Read the flop", "The colors in each square match the actions above. Tap JJ to see how often Hero bets with pocket jacks.")
        case .bet:
            ("Bet the flop", "Hero bets 29.3% of the time with JJ. The 79.7% on the right is for the whole range. Tap Bet 20.")
        case .call:
            ("Respond as Villain", "The pot is now 60. Tap Call 20 to match Hero’s bet and see the turn.")
        case .turn:
            ("Hand history", "The top bar shows previous actions and dealt cards. Tap the bar to jump to the final river decision.")
        case .riverCall:
            ("Final action of a hand", "Villain called 40 on the turn. Hero bet the last 20 on the river. Tap Call 20 to see the showdown.")
        case .showdown:
            ("Showdown", "The percentages show each player’s share of the pot. Tap the percentages to finish, or tap a hand to see its result.")
        case .complete:
            ("Tutorial Complete!", "You can replay this at any time in the settings menu.")
        }
    }
}

private struct TutorialBranches {
    private lazy var groups: [String: Data] = {
        guard let data = NSDataAsset(name: "TutorialBranches")?.data else { return [:] }
        return (try? PropertyListDecoder().decode([String: Data].self, from: data)) ?? [:]
    }()
    private var loadedTurn: Int?
    private var positions = [String: Data]()

    mutating func step(after current: Step, choice: Int) -> Step? {
        let path = current.path + [choice]
        let board = current.board + (current.node.cards == nil ? [] : [choice])
        let turn = board.count > 3 ? board[3] : -1
        if turn != loadedTurn {
            guard let packed = groups[String(turn)],
                  let data = try? (packed as NSData).decompressed(using: .lzfse),
                  let nodes = try? PropertyListDecoder().decode([String: Data].self, from: data as Data) else { return nil }
            loadedTurn = turn
            positions = nodes
        }
        let key = path.map(String.init).joined(separator: ",")
        guard let data = positions[key], let node = try? JSONDecoder().decode(Position.self, from: data) else { return nil }
        return Step(path: path, board: board, node: node)
    }
}

@MainActor @Observable final class Tutorial {
    private static let sample: [Step] = {
        guard let url = Bundle.main.url(forResource: "tutorial", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let steps = try? JSONDecoder().decode([Step].self, from: data),
              steps.indices.last == Lesson.showdown.position,
              steps.last?.node.showdown != nil else { return [] }
        return steps
    }()

    let game: Game
    private var line = Tutorial.sample
    @ObservationIgnored private var branches = TutorialBranches()
    private(set) var reviewing = false
    var guide: Lesson? { reviewing ? nil : lesson }
    var nextChoice: Int? {
        guard let guide, [.bet, .call, .riverCall].contains(guide),
              line.indices.contains(game.index + 1) else { return nil }
        return line[game.index + 1].path.last
    }

    private(set) var lesson = Lesson.welcome
    var showingHint = true
    var hand = 0

    init(presets: [RangePreset]) {
        game = Game(practicePresets: presets)
    }

    func go(_ next: Lesson) {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        switch next {
        case .ranges:
            game.setup = .tutorial
            game.setup.ranges[players[0]]?["JJ"] = nil
            hand = 0
        case .villain:
            game.setup.ranges[players[0]]?["JJ"] = 1
            hand = hands.firstIndex(of: "JJ") ?? 0
        case .opponent:
            game.setup.ranges[players[1]]?["AKs"] = nil
            hand = 0
        case .actions, .solve:
            game.setup = .tutorial
            line = Self.sample
        case .board, .river:
            game.setup = .tutorial
            game.setup.board[4] = ""
        default: break
        }
        if let index = next.position {
            game.steps = Array(line.prefix(index + 1))
            game.index = index
        } else {
            game.steps = []
            game.index = 0
        }
        reviewing = false
        lesson = next
        showingHint = true
    }

    func review(_ index: Int) {
        guard game.steps.indices.contains(index) else { return }
        if guide == .showdown && index == game.index {
            advance()
            return
        }
        game.index = index
        reviewing = true
        showingHint = false
    }

    private func setTurn(_ card: Int) -> Bool {
        guard let turn = Self.sample.firstIndex(where: { $0.node.cards != nil }),
              let last = Self.sample.last, last.board.count == 5 else { return false }
        var updated = Array(Self.sample[...turn])
        var board = last.board
        if card == board[4] { board[4] = board[3] }
        board[3] = card
        for action in last.path.dropFirst(turn) {
            guard let current = updated.last else { return false }
            let choice = current.node.cards == nil ? action : board[current.board.count]
            guard let next = branches.step(after: current, choice: choice) else { return false }
            updated.append(next)
        }
        line = updated
        return true
    }

    func choose(_ choice: Int) {
        guard reviewing else {
            if choice == nextChoice { advance() }
            return
        }
        let current = game.steps[game.index]
        if current.node.cards != nil && current.board.count == 3 {
            guard setTurn(choice) else { return }
            if current.path == line.first(where: { $0.node.cards != nil })?.path {
                go(.turn)
                return
            }
        }
        var branch = Array(game.steps.prefix(game.index + 1))
        var selected = choice
        while let previous = branch.last {
            guard let step = branches.step(after: previous, choice: selected) else { return }
            branch.append(step)
            guard let cards = step.node.cards, let board = line.last?.board,
                  board.indices.contains(step.board.count), cards.contains(board[step.board.count]) else { break }
            selected = board[step.board.count]
        }
        game.steps = branch
        game.index = branch.count - 1
    }

    func advance() {
        if let next = Lesson(rawValue: lesson.rawValue + 1) { go(next) }
    }
}

struct GuidedTutorial: View {
    @State private var tutorial: Tutorial
    let close: () -> Void

    init(presets: [RangePreset], close: @escaping () -> Void) {
        _tutorial = State(initialValue: Tutorial(presets: presets))
        self.close = close
    }

    private var lesson: Lesson { tutorial.lesson }

    private var card: Binding<Int?> {
        Binding(get: { lesson == .river ? 4 : nil }, set: { slot in
            if lesson == .board && slot == 4 {
                tutorial.advance()
            } else if lesson == .river && slot == nil {
                tutorial.go(tutorial.game.setup.boardComplete ? .solve : .board)
            }
        })
    }

    @ViewBuilder private var practice: some View {
        @Bindable var tutorial = tutorial
        @Bindable var game = tutorial.game
        switch lesson {
        case .welcome:
            VStack(spacing: 16) {
                Text(lesson.hint.title)
                    .font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(lesson.hint.text)
                Button(action: tutorial.advance) {
                    Image("SolverLogo")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 144, height: 144)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Continue to ranges")
                Text("Tap the logo to continue.")
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 360)
        case .ranges, .villain, .opponent:
            let player = Binding<Int>(get: { lesson == .opponent ? 1 : 0 }, set: { value in
                if lesson == .villain && value == 1 { tutorial.advance() }
            })
            RangeEditor(game: game, player: player, hand: $tutorial.hand, tutorial: tutorial)
        case .actions:
            Inputs(setup: $game.setup, settings: false, locked: true, practiceBet: tutorial.advance)
        case .board, .river:
            BoardCards(game: game, card: card, locked: false, practiceSlot: lesson == .board ? 4 : nil)
        case .solve:
            SolverScreen(game: game, card: .constant(nil), practiceSolve: tutorial.advance)
        default:
            if game.steps.indices.contains(game.index) {
                TreeScreen(game: game, steps: game.steps, index: game.index, tutorial: tutorial)
            } else {
                Text("The sample hand is unavailable.")
            }
        }
    }

    private func controls(_ scroll: ScrollViewProxy) -> some View {
        VStack(alignment: .trailing, spacing: 6) {
            if tutorial.guide == .complete {
                VStack(alignment: .leading, spacing: 5) {
                    Text(lesson.hint.title).font(.headline)
                    Text(lesson.hint.text).font(.subheadline)
                }
                .frame(maxWidth: 292, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(14)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                .shadow(color: .black.opacity(0.16), radius: 8, y: 2)
                .accessibilityElement(children: .combine)
            }
            ProgressView(value: Double(lesson.rawValue + 1), total: Double(Lesson.allCases.count))
            HStack(spacing: 12) {
                Button("Back", systemImage: "chevron.left") {
                    if let previous = Lesson(rawValue: lesson.rawValue - 1) { tutorial.go(previous) }
                }
                .disabled(lesson == .welcome)
                Button("Forward", systemImage: "chevron.right", action: tutorial.advance)
                    .disabled(lesson == .showdown || lesson == .complete)
                Spacer(minLength: 0)
                if lesson != .welcome && lesson != .complete {
                    Button("Show hint", systemImage: "questionmark") {
                        if tutorial.reviewing { tutorial.go(lesson) }
                        scroll.scrollTo(TutorialAnchor.id, anchor: .center)
                        tutorial.showingHint = true
                    }
                }
                ViewThatFits(in: .horizontal) {
                    Button("End Tutorial", action: close).fixedSize()
                    Button("End Tutorial", systemImage: "xmark", action: close)
                }
                .overlay {
                    if tutorial.guide == .complete { TutorialPulse().allowsHitTesting(false).accessibilityHidden(true) }
                }
            }
            .labelStyle(.iconOnly)
            .imageScale(.small)
            .buttonStyle(.glass)
            .controlSize(.regular)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: 560)
    }

    var body: some View {
        let current = lesson
        ScrollViewReader { scroll in
            VStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: 12) { practice }
                        .padding(16)
                        .frame(maxWidth: 560)
                        .frame(maxWidth: .infinity)
                }
                .defaultScrollAnchor(lesson == .showdown || lesson == .complete ? .top : .center, for: .alignment)
                .scrollDismissesKeyboard(.interactively)
                .boardPicker(game: tutorial.game, card: card, practiceCard: "2c")
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded {
                    if current == lesson { tutorial.showingHint = false }
                })
                .overlayPreferenceValue(TutorialAnchor.self) { anchor in
                    if let anchor {
                        GeometryReader { proxy in
                            TutorialHint(lesson: lesson, bounds: proxy[anchor], size: proxy.size,
                                         showing: tutorial.showingHint)
                        }
                        .clipped()
                    }
                }
                .onChange(of: tutorial.guide, initial: true) { _, guide in
                    if guide != nil { scroll.scrollTo(TutorialAnchor.id, anchor: .center) }
                }
                .onGeometryChange(for: CGSize.self, of: { $0.size }) { _ in
                    scroll.scrollTo(TutorialAnchor.id, anchor: .center)
                }
                controls(scroll)
            }
        }
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
    }
}

private enum TutorialAnchor: PreferenceKey {
    static let id = "tutorialTarget"
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

extension View {
    @ViewBuilder func tutorialTarget(_ active: Bool) -> some View {
        if active {
            self.anchorPreference(key: TutorialAnchor.self, value: .bounds) { $0 }
                .id(TutorialAnchor.id)
        } else {
            self
        }
    }
}

private struct TutorialHint: View {
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    let lesson: Lesson
    let bounds: CGRect
    let size: CGSize
    let showing: Bool

    private var target: CGRect {
        guard lesson == .villain else { return bounds }
        return bounds.divided(atDistance: bounds.width / 2, from: direction == .leftToRight ? .maxXEdge : .minXEdge).slice
    }

    private var message: some View {
        let hint = lesson.hint
        return VStack(alignment: .leading, spacing: 5) {
            Text(hint.title).font(.headline)
            Text(hint.text).font(.subheadline)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(14)
        .accessibilityElement(children: .combine)
        .accessibilitySortPriority(1)
    }

    private var bubble: some View {
        let below = target.midY <= size.height / 2
        let right = target.midX <= size.width / 2
        let vertical = max(0, (below ? size.height - target.maxY : target.minY) - 30)
        let horizontal = (right ? size.width - target.maxX : target.minX) - 31
        let beside = vertical < 145 && horizontal >= 190
        let width = max(0, min(320, beside ? horizontal : size.width - 24))
        let height = beside ? max(0, size.height - 22) : vertical
        let left = beside ? (right ? target.maxX + 19 : target.minX - 19 - width)
                          : max(12, min(size.width - width - 12, target.midX - width / 2))
        let tip = max(20, min(width - 20, target.midX - left))
        let pointer: Alignment = beside ? (right ? .leading : .trailing) : (below ? .topLeading : .bottomLeading)
        let fill = Color(uiColor: .secondarySystemGroupedBackground)
        return ViewThatFits(in: .vertical) {
            message
            ScrollView { message }
        }
        .frame(width: width)
        .background(fill, in: RoundedRectangle(cornerRadius: 18))
        .overlay(alignment: pointer) {
            Path { path in
                path.move(to: CGPoint(x: 0, y: 10))
                path.addLine(to: CGPoint(x: 10, y: 0))
                path.addLine(to: CGPoint(x: 20, y: 10))
                path.closeSubpath()
            }
            .fill(fill)
            .frame(width: 20, height: 10)
            .rotationEffect(.degrees(beside ? (right ? -90 : 90) : (below ? 0 : 180)))
            .offset(x: beside ? (right ? -14 : 14) : tip - 10, y: beside ? 0 : (below ? -9 : 9))
        }
        .shadow(color: .black.opacity(0.20), radius: 10, y: 3)
        .frame(height: height, alignment: beside ? .center : (below ? .top : .bottom))
        .offset(x: left, y: !beside && below ? target.maxY + 19 : 11)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if showing && CGRect(origin: .zero, size: size).intersects(target) {
                bubble
                    .id(lesson)
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }
            TutorialPulse()
                .frame(width: target.width, height: target.height)
                .position(x: target.midX, y: target.midY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .animation(reducedMotion ? nil : .easeOut(duration: 0.16), value: showing)
    }
}

private struct TutorialPulse: View {
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @State private var expanded = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        shape.inset(by: -2).stroke(Color.accentColor, lineWidth: 2)
            .overlay {
                if !reducedMotion {
                    shape.inset(by: expanded ? -15 : -2)
                        .stroke(Color.accentColor, lineWidth: 3)
                        .opacity(expanded ? 0 : 0.85)
                        .animation(.easeOut(duration: 1.4).repeatForever(autoreverses: false), value: expanded)
                        .onAppear { expanded = true }
                }
            }
    }
}
