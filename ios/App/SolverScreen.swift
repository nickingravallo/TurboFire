import SwiftUI

private let suitIcons = ["suit.spade.fill", "suit.heart.fill", "suit.diamond.fill", "suit.club.fill"]

struct SuitIcon: View {
    let suit: Int

    var body: some View {
        Image(systemName: suitIcons[suit])
            .foregroundStyle((1...2).contains(suit) ? Color.red : .primary)
    }
}

private func cardText(_ id: Int) -> Text {
    let rank = String(ranks[12 - id % 13])
    return Text("\(rank)\(Image(systemName: suitIcons[id / 13]))")
}

extension Move {
    var color: Color {
        switch label {
        case "Check", "Call": .blue
        case "Raise": .purple
        case "Bet": [.orange, .red, .pink][(choice+2)%3]
        default: .gray
        }
    }
}

struct Matrix: View {
    let selected: Int?
    let values: [[Double]]
    let moves: [Move]
    var range: TreeRange? = nil
    var target: String?
    let choose: (Int) -> Void

    var body: some View {
        GeometryReader { proxy in
            let width = max(0, proxy.size.width - 12) / 13
            let height = max(0, proxy.size.height - 12) / 13
            VStack(spacing: 1) {
                ForEach(0..<13, id: \.self) { row in
                    HStack(spacing: 1) {
                        ForEach(0..<13, id: \.self) { column in
                            cell(row * 13 + column, width, height)
                        }
                    }
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }

    func cell(_ i: Int, _ width: CGFloat, _ height: CGFloat) -> some View {
        let visible = range?.visible.contains(i) ?? true
        let data = visible && values.indices.contains(i) ? values[i] : []
        let weight = min(1, max(0, data.first ?? 0))
        let share = visible ? range?.showdown?.hands[i] : nil
        let total = moves.reduce(0.0) { $0 + ($1.fraction(in: data) ?? 0) }
        return Button {
            choose(i)
        } label: {
            Text(hands[i])
                .font(.custom("Helvetica", fixedSize: min(15, width * 0.37)))
                .minimumScaleFactor(0.65).lineLimit(1)
                .frame(width: width, height: height)
                .background(alignment: .leading) {
                    if let range, let share {
                        let blue = range.shared.contains(i) || share == 0.5 ? 0.5 : share > 0.5 ? 1.0 : 0.0
                        HStack(spacing: 0) {
                            Color.blue.frame(width: width * blue)
                            Color.gray.frame(width: width * (1 - blue))
                        }
                        .opacity(0.65)
                    } else if total > 0 {
                        HStack(spacing: 0) {
                            ForEach(moves) { move in
                                move.color.opacity(0.65).frame(width: width * (move.fraction(in: data) ?? 0) / total)
                            }
                        }
                    } else {
                        Color.accentColor.opacity(0.36).frame(width: width * weight)
                    }
                }
                .background(Color(uiColor: .secondarySystemBackground))
                .overlay { if selected == i { Rectangle().strokeBorder(.tint, lineWidth: 2) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(range?.showdown != nil && share == nil)
        .allowsHitTesting(visible)
        .accessibilityHidden(!visible)
        .tutorialTarget(target == hands[i])
        .accessibilityValue(share.map { "Hero \($0.formatted(.percent)), Villain \((1 - $0).formatted(.percent))" } ?? weight.formatted(.percent))
    }
}

struct SolverScreen: View {
    let game: Game
    @Binding var card: Int?
    var practiceSolve: (() -> Void)?
    private var locked: Bool { game.busy || !game.steps.isEmpty || practiceSolve != nil }

    @State private var confirmingFinish = false
    @State private var confirmingRestart = false
    @State private var confirmingClear = false

    private var clearButton: some View {
        Button("Clear Solve", systemImage: "trash", role: .destructive) { confirmingClear = true }
            .buttonStyle(.glass)
            .disabled(game.loading)
    }

    @ViewBuilder private var pauseActions: some View {
        Button("Finish Early", systemImage: "forward.fill") { confirmingFinish = true }
            .buttonStyle(.glass)
        clearButton
    }

    private var solveButton: some View {
        let restart = !game.steps.isEmpty
        return Button(restart ? "Restart Solve" : "Solve", systemImage: restart ? "arrow.clockwise" : "play.fill") {
            card = nil
            if let practiceSolve { practiceSolve() }
            else if restart { confirmingRestart = true }
            else { game.start() }
        }
        .buttonStyle(.glassProminent)
        .tutorialTarget(practiceSolve != nil)
        .disabled(game.loading)
    }

    var board: some View {
        HStack(spacing: 10) {
            BoardCards(game: game, card: $card, locked: locked)
            Group {
                if game.running {
                    Button(game.paused ? "Resume" : "Pause", systemImage: game.paused ? "play.fill" : "pause.fill") {
                        game.togglePause()
                    }
                    .buttonStyle(.glass)
                    .disabled(game.finishing)
                } else {
                    if game.setup.boardComplete { solveButton }
                    if !game.steps.isEmpty { clearButton }
                }
            }
            .labelStyle(.iconOnly)
            .buttonBorderShape(.circle)
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, alignment: game.steps.isEmpty ? .center : .trailing)
        .alert("Are you sure you want to force finish the solve? Results may be inaccurate!", isPresented: $confirmingFinish) {
            Button("Finish Early", role: .destructive) { game.finishEarly() }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Do you want to restart the solver for the current board?", isPresented: $confirmingRestart) {
            Button("Restart Solve") { game.start() }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Are you sure you want to clear the current run?", isPresented: $confirmingClear) {
            Button("Clear Solve", role: .destructive) {
                card = nil
                game.discard()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    var body: some View {
        board
        if game.steps.indices.contains(game.index) {
            TreeScreen(game: game, steps: game.steps, index: game.index)
        } else {
            solveControls
        }
    }

    @ViewBuilder private var solveControls: some View {
        Group {
            if game.running {
                if game.finishing {
                    Text("Finishing Solve...")
                } else if game.paused {
                    Text("Solving Paused")
                } else {
                    Text("Solving...")
                }
            } else if !locked {
                Button("Select Board") { card = 0 }
                    .buttonStyle(.plain)
            }
        }
        .font(.helvetica(.subheadline))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
        if game.running && game.paused && !game.finishing {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 20) { pauseActions }
                VStack(spacing: 8) { pauseActions }
            }
        }
    }
}

struct TreeScreen: View {
    let game: Game
    let steps: [Step]
    let index: Int
    var tutorial: Tutorial?
    @State private var inspectedHand: Int?
    private var hand: Int? {
        if let guide = tutorial?.guide, node.showdown == nil { return guide.selectedHand }
        return inspectedHand
    }
    @State private var copied = false
    @State private var confirmingExport = false

    @ScaledMetric(relativeTo: .footnote) private var timelineHeight: CGFloat = 40
    @ScaledMetric(relativeTo: .footnote) private var rowHeight: CGFloat = 26
    private var suitedHand: Int? {
        guard let hand, let combos = suitedCombos[hands[hand]],
              combos.indices.contains(where: { (node.suitRow(hand, $0)?.first ?? 0) > 0 }) else { return nil }
        return hand
    }

    var step: Step { steps[index] }
    var node: Position { step.node }
    var player: Int { steps.prefix(index+1).compactMap(\.node.player).last ?? 0 }
    private var cutoff: Double {
        tutorial == nil ? min(100, max(0, Double(game.setup.rareActionCutoff) ?? 0)) / 100 : 0
    }

    private var moves: [Move] {
        let actions = node.actions ?? []
        if actions.first?.label == "Check" { return actions }
        return actions.filter { ($0.frequency ?? 1) >= cutoff }
    }

    private var nextChoice: Int? { tutorial?.nextChoice }

    private func choose(_ choice: Int) {
        if let tutorial { tutorial.choose(choice) }
        else { game.advance(choice) }
    }

    func title(_ step: Step) -> String {
        if let player = step.node.player { return players[player].capitalized }
        if let winner = step.node.winner { return players[winner].capitalized + " wins" }
        if step.node.kind == "deal" { return step.board.count == 3 ? "Turn" : "River" }
        return "Showdown"
    }

    func winShare(_ player: Int, _ share: Double?) -> some View {
        HStack(spacing: 5) {
            Circle().fill(player == 0 ? Color.blue : Color.gray).frame(width: 9, height: 9)
            Text("\(players[player].capitalized) wins")
            if let share {
                Text(share, format: .percent.precision(.fractionLength(1)))
                    .monospacedDigit()
            } else {
                Text("–")
            }
        }
    }

    func showdownInfo(_ result: Showdown) -> some View {
        HStack(spacing: 16) {
            if let hand, let share = result.hands[hand] {
                Text(hands[hand]).bold()
                if share == 0.5 {
                    Text("Tie")
                } else {
                    winShare(share > 0.5 ? 0 : 1, max(share, 1 - share))
                }
            } else {
                winShare(0, result.overall)
                winShare(1, result.overall.map { 1 - $0 })
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(minHeight: 30)
    }

    var timeline: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack {
                    ForEach(steps.indices, id: \.self) { i in
                        let item = steps[i]
                        let choice = i+1 < steps.count ? steps[i+1].path.last : nil
                        Button {
                            if let tutorial { tutorial.review(i) }
                            else if game.steps.indices.contains(i) { game.index = i }
                        } label: {
                            VStack(spacing: 2) {
                                Text(title(item))
                                if let choice {
                                    if let action = item.node.actions?.first(where: { $0.choice == choice }) {
                                        Text(action.title).font(.helvetica(.caption))
                                    } else {
                                        cardText(choice).font(.helvetica(.caption))
                                    }
                                }
                            }
                            .padding(.horizontal, 8).frame(height: max(40, timelineHeight))
                            .background(index == i ? Color.accentColor.opacity(0.15) : .clear, in: Capsule())
                        }
                        .disabled(tutorial != nil && item.node.cards != nil && item.board.count == 4)
                        .id(i)
                        if i+1 < steps.count { Image(systemName: "chevron.right").foregroundStyle(.secondary) }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .scrollIndicators(.hidden)
            .onChange(of: index, initial: tutorial != nil) { _, i in
                proxy.scrollTo(i, anchor: .center)
            }
        }
    }

    private func actionHeader(_ move: Move, width: CGFloat) -> some View {
        HStack(spacing: 8) {
            Circle().fill(move.color).frame(width: 9, height: 9)
            Text(move.title)
                .frame(width: width * 0.21, alignment: .leading)
            ZStack(alignment: .leading) {
                if let hand, node.ranges[player].indices.contains(hand),
                   let frequency = move.fraction(in: node.ranges[player][hand]) {
                    Text("(\(hands[hand]) - \(frequency.formatted(.percent.precision(.fractionLength(0...1)))))")
                        .foregroundStyle(.secondary)
                        .contentTransition(.opacity)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            if let frequency = move.frequency {
                Text(frequency, format: .percent.precision(.fractionLength(1)))
                    .frame(width: width * 0.19, alignment: .trailing)
            }
            Image(systemName: "chevron.right")
                .foregroundStyle(.secondary)
                .opacity(tutorial?.guide == nil || move.choice == nextChoice ? 1 : 0)
        }
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.65)
    }

    private func suitFrequencies(_ move: Move, hand: Int) -> some View {
        HStack(spacing: 0) {
            ForEach(suits.indices, id: \.self) { suit in
                HStack(spacing: 3) {
                    SuitIcon(suit: suit)
                        .frame(width: 16)
                    if let row = node.suitRow(hand, suit), let value = move.fraction(in: row) {
                        Text(value, format: .percent.precision(.fractionLength(0...1)))
                            .contentTransition(.opacity)
                    } else {
                        Text("—").foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, 6)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.helvetica(.caption))
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }

    private var actionPanel: some View {
        VStack(spacing: 0) {
            if let cards = node.cards {
                Menu("Choose card") {
                    ForEach(0..<4, id: \.self) { suit in
                        Menu {
                            ForEach(cards.filter { $0 / 13 == suit }.sorted(), id: \.self) { id in
                                Button { choose(id) } label: { cardText(id) }
                            }
                        } label: {
                            Image(systemName: suitIcons[suit])
                        }
                    }
                }.buttonStyle(.glass)
            }
            ForEach(moves) { move in
                let guided = nextChoice == move.choice
                Button { choose(move.choice) } label: {
                    VStack(spacing: 0) {
                        GeometryReader { bounds in
                            actionHeader(move, width: bounds.size.width)
                                .frame(maxHeight: .infinity)
                        }
                        .frame(height: rowHeight)
                        if let hand = suitedHand {
                            suitFrequencies(move, hand: hand)
                                .padding(.bottom, 5)
                        }
                    }
                    .frame(minHeight: 44)
                    .padding(.horizontal, 8)
                    .background(guided ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 12))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(tutorial?.guide != nil && !guided)
                .tutorialTarget(guided)
            }
            if let result = node.showdown {
                if let tutorial, tutorial.guide == .showdown {
                    Button(action: tutorial.advance) {
                        showdownInfo(result)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .tutorialTarget(true)
                } else {
                    showdownInfo(result)
                }
            }
        }
    }

    var body: some View {
        let range = TreeRange(steps: steps, index: index, player: player, cutoff: cutoff)
        VStack(spacing: 10) {
            Divider()
            HStack {
                timeline.frame(height: max(40, timelineHeight))
                    .accessibilityHidden(tutorial?.guide == .turn)
                    .overlay {
                        if let tutorial, tutorial.guide == .turn {
                            Button(action: tutorial.advance) {
                                Color.clear.contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Hand history. Continue to the final river decision.")
                        }
                    }
                    .tutorialTarget(tutorial?.guide == .turn)
                if tutorial == nil {
                    Button {
                        confirmingExport = true
                    } label: {
                        Label("Export", systemImage: copied ? "checkmark" : "square.and.arrow.up")
                    }
                    .fixedSize()
                    .alert("Export", isPresented: $confirmingExport) {
                        Button("Cancel", role: .cancel) {}
                        Button("Copy Data") {
                            UIPasteboard.general.string = spotReport(steps: steps, index: index, hand: hand)
                            copied = true
                        }
                    } message: {
                        Text("Copying Data will include this current spot + hand history and a prompt for analysis in your LLM of choice to explain a spot")
                    }
                    .task(id: copied) {
                        guard copied else { return }
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                }
            }
            HStack {
                HStack(spacing: 3) {
                    ForEach(step.board, id: \.self) { id in cardText(id) }
                }.bold()
                Spacer()
                Text("Pot \(node.pot)")
                ForEach(0..<2) { i in Text("\(players[i].capitalized) \(node.stacks[i])") }
            }.lineLimit(1).minimumScaleFactor(0.65)
            if let winner = node.winner {
                Text("\(players[winner].capitalized) wins \(node.pot)")
                    .font(.helvetica(.headline, bold: true))
                    .padding(.vertical, 12)
            } else if !moves.isEmpty || node.cards != nil || node.showdown != nil {
                actionPanel
                    .fixedSize(horizontal: false, vertical: true)
                    .background {
                        if !moves.isEmpty {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color(uiColor: .secondarySystemBackground))
                        }
                    }
            }
            if node.winner == nil {
                Matrix(selected: hand, values: node.ranges[player], moves: node.actions ?? [], range: range,
                       target: tutorial?.guide?.targetHand) { cell in
                    if let guide = tutorial?.guide, node.showdown == nil {
                        if hands[cell] == guide.targetHand { tutorial?.advance() }
                    } else {
                        inspectedHand = hand == cell ? nil : cell
                        if tutorial?.guide == .showdown { tutorial?.advance() }
                    }
                }
            }
        }
        .onChange(of: step.path) { _, _ in
            if node.showdown != nil { inspectedHand = nil }
        }
        .onChange(of: range.visible) { _, visible in
            if let inspectedHand, !visible.contains(inspectedHand) { self.inspectedHand = nil }
        }
        .font(.helvetica(.footnote))
        .disabled(game.loading)
    }
}

private struct SolverPill: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.helvetica(.caption).monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(.regularMaterial, in: Capsule())
    }
}

struct SolverStatus: View {
    let game: Game

    var body: some View {
        HStack(spacing: 8) {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Text(game.statusLabel)
            }
            .modifier(SolverPill())
            if !game.paused && !game.finishing {
                SolverUsage()
            }
        }
        .frame(maxWidth: 420)
    }
}

private struct SolverUsage: View {
    @State private var ram = Engine.memoryBytes()
    @State private var cpu: Double?

    var body: some View {
        let processor = cpu.map { String(format: "CPU %.0f%%", $0) } ?? "CPU –"
        let memory = String(format: "RAM %.0f MiB", Double(ram) / 1048576)
        Text("\(processor)  \(memory)")
            .modifier(SolverPill())
            .task {
                var lastTime = ProcessInfo.processInfo.systemUptime
                var lastCPU = Engine.cpuSeconds()
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    let current = Engine.cpuSeconds()
                    ram = Engine.memoryBytes()
                    cpu = 100 * (current - lastCPU) / max(0.001, now - lastTime)
                    lastTime = now
                    lastCPU = current
                }
            }
    }
}

struct BoardCards: View {
    let game: Game
    @Binding var card: Int?
    let locked: Bool
    var practiceSlot: Int?
    private let boardHeight: CGFloat = 38
    @GestureState private var draggedCard: Int?
    private var selection: Int? { draggedCard ?? card }
    @Namespace private var highlight

    private func slot(_ i: Int) -> some View {
        let id = deck.firstIndex(of: game.setup.board[i])
        return Button { card = card == i ? nil : i } label: {
            (id.map(cardText) ?? Text(""))
                .font(.helvetica(.headline, bold: true)).minimumScaleFactor(0.65).lineLimit(1)
                .foregroundStyle(id.map { (13..<39).contains($0) } == true ? Color.red : .primary)
                .frame(maxWidth: .infinity, minHeight: 46, maxHeight: 46)
                .background {
                    if selection == i {
                        Capsule().fill(.tint.opacity(0.18))
                            .frame(height: boardHeight - 6)
                            .matchedGeometryEffect(id: "card", in: highlight)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(i < 3 ? "Flop card \(i+1)" : i == 3 ? "Turn" : "River")
        .accessibilityValue(id.map(cardName) ?? "")
        .accessibilityAddTraits(selection == i ? .isSelected : [])
        .tutorialTarget(practiceSlot == i)
    }

    var body: some View {
        let gap: CGFloat = 12
        return HStack(spacing: 0) {
            ForEach(0..<5, id: \.self) { i in
                if i >= 3 { Color.clear.frame(width: gap) }
                slot(i)
            }
        }
        .overlay {
            GeometryReader { proxy in
                let width = max(1, (proxy.size.width - 2 * gap) / 5)
                let index = { (x: CGFloat) -> Int in
                    if x >= 4 * width + 1.5 * gap { return 4 }
                    if x >= 3 * width + gap / 2 { return 3 }
                    return min(2, max(0, Int(x / width)))
                }
                Color.clear.contentShape(Rectangle())
                    .simultaneousGesture(DragGesture(minimumDistance: 12)
                        .updating($draggedCard) { value, preview, _ in
                            if abs(value.translation.width) > abs(value.translation.height) {
                                preview = index(value.location.x)
                            }
                        }
                        .onEnded { value in
                            if abs(value.translation.width) > abs(value.translation.height) {
                                card = index(value.location.x)
                            }
                        }
                        .exclusively(before: SpatialTapGesture().onEnded { value in
                            let i = index(value.location.x)
                            card = card == i ? nil : i
                        }))
            }
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: 294)
        .frame(height: boardHeight)
        .animation(.snappy(duration: 0.22), value: selection)
        .glassEffect(.regular)
        .frame(height: 54)
        .sensoryFeedback(.selection, trigger: selection)
        .disabled(locked)
        .allowsHitTesting(!locked)
        .opacity(locked ? 0.7 : 1)
    }
}

private struct BoardPicker: View {
    let game: Game
    @Binding var card: Int?

    var practiceCard: String?

    private func choice(_ id: Int, slot: Int, height: CGFloat) -> some View {
        let current = game.setup.board[slot] == deck[id]
        let tile = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let used = !current && game.setup.board.contains(deck[id])
        return Button {
            game.setup.board[slot] = current ? "" : deck[id]
            if !current { card = slot < 4 ? slot + 1 : nil }
        } label: {
            cardText(id)
                .font(.helvetica(.body, bold: true))
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .foregroundStyle((13..<39).contains(id) ? Color.red : .primary)
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .background(current ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.055), in: tile)
                .overlay {
                    if current { tile.strokeBorder(Color.accentColor, lineWidth: 2) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(used || (practiceCard != nil && deck[id] != practiceCard))
        .tutorialTarget(practiceCard == deck[id])
        .opacity(used ? 0.22 : 1)
        .accessibilityLabel(cardName(id))
        .accessibilityAddTraits(current ? .isSelected : [])
    }

    var body: some View {
        GeometryReader { page in
            if let card {
                let wide = page.size.width >= 620 && page.size.height < 640
                let rows = wide ? 4 : 13
                let columns = wide ? 13 : 4
                let gap: CGFloat = 5
                let available = max(60, page.size.height - 112)
                let height = min(46, max(34, (available + gap) / CGFloat(rows) - gap))
                ZStack {
                    Color.black.opacity(0.36)
                        .ignoresSafeArea()
                        .onTapGesture { self.card = nil }
                    VStack(spacing: 10) {
                        HStack(spacing: 8) {
                            BoardCards(game: game, card: $card, locked: false)
                            Button("Close", systemImage: "xmark") { self.card = nil }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.glass)
                                .buttonBorderShape(.circle)
                                .controlSize(.large)
                        }
                        ScrollView {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: gap), count: columns), spacing: gap) {
                                ForEach(0..<52, id: \.self) { index in
                                    let suit = wide ? index / 13 : index % 4
                                    let rank = wide ? index % 13 : index / 4
                                    choice(suit * 13 + 12 - rank, slot: card, height: height)
                                }
                            }
                        }
                        .defaultScrollAnchor(practiceCard == nil ? .top : .bottom, for: .initialOffset)
                        .scrollBounceBehavior(.always, axes: .vertical)
                        .frame(height: min(CGFloat(rows) * (height + gap) - gap, available))
                    }
                    .padding(12)
                    .frame(maxWidth: wide ? 760 : 390)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                    .shadow(color: .black.opacity(0.14), radius: 20, y: 8)
                    .padding(.horizontal, 12)
                    .accessibilityAction(.escape) { self.card = nil }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

extension View {
    func boardPicker(game: Game, card: Binding<Int?>, practiceCard: String? = nil) -> some View {
        self.allowsHitTesting(card.wrappedValue == nil)
            .accessibilityHidden(card.wrappedValue != nil)
            .overlay {
                if card.wrappedValue != nil {
                    BoardPicker(game: game, card: card, practiceCard: practiceCard)
                }
            }
    }
}
