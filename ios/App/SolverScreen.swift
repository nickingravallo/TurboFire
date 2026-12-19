import SwiftUI

private let suitIcons = ["suit.spade.fill", "suit.heart.fill", "suit.diamond.fill", "suit.club.fill"]

private func cardText(_ id: Int) -> Text {
    let rank = String(ranks[12 - id % 13])
    return Text("\(rank)\(Image(systemName: suitIcons[id / 13]))")
}

extension Move {
    func fraction(in data: [Double]) -> Double? {
        guard choice >= 0, choice < data.count - 1 else { return nil }
        return data[choice + 1]
    }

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
    var position: Position? = nil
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
        let data = values.indices.contains(i) ? values[i] : []
        let weight = min(1, max(0, data.first ?? 0))
        let share = position?.showdown?.hands[i]
        let total = moves.reduce(0.0) { $0 + ($1.fraction(in: data) ?? 0) }
        return Button {
            choose(i)
        } label: {
            Text(hands[i])
                .font(.custom("Helvetica", fixedSize: min(15, width * 0.37)))
                .minimumScaleFactor(0.65).lineLimit(1)
                .frame(width: width, height: height)
                .background(alignment: .leading) {
                    if let position, position.showdown != nil {
                        if let share {
                            let shared = position.ranges.allSatisfy { $0[i][0] > 0 }
                            let blue = shared || share == 0.5 ? 0.5 : share > 0.5 ? 1.0 : 0.0
                            HStack(spacing: 0) {
                                Color.blue.frame(width: width * blue)
                                Color.gray.frame(width: width * (1 - blue))
                            }
                            .opacity(0.65)
                        }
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
        .disabled(position?.showdown != nil && share == nil)
        .accessibilityValue(share.map { "Hero \($0.formatted(.percent)), Villain \((1 - $0).formatted(.percent))" } ?? weight.formatted(.percent))
    }
}

struct SolverScreen: View {
    let game: Game
    @Binding var card: Int?
    var practiceSolve: (() -> Void)?
    private var locked: Bool { game.busy || !game.steps.isEmpty }

    private func controlIcon(_ icon: String, prominent: Bool = false) -> some View {
        let solve = prominent && game.steps.isEmpty
        let size: CGFloat = solve ? 34 : 38
        return Image(systemName: icon)
            .font(.system(size: solve ? 14 : 16, weight: .semibold))
            .frame(width: size, height: size)
            .glassEffect(.regular.tint(prominent ? Color.blue : nil), in: Circle())
            .frame(width: 44, height: 44)
    }

    private func boardButton(_ name: String, icon: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            controlIcon(icon, prominent: prominent)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }

    @State private var confirmingFinish = false
    @State private var confirmingRestart = false
    @State private var confirmingClear = false

    private func labeledButton(_ name: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 2) {
                Text(name).font(.helvetica(.subheadline, bold: true)).lineLimit(1)
                controlIcon(icon)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(name)
    }

    private var clearButton: some View {
        labeledButton("Clear Solve", icon: "trash") { confirmingClear = true }
            .foregroundStyle(.red)
            .disabled(game.loading)
    }

    private var playback: some View {
        boardButton(game.paused ? "Resume" : "Pause", icon: game.paused ? "play.fill" : "pause.fill") {
            game.togglePause()
        }
        .disabled(game.finishing)
    }

    @ViewBuilder private var pauseActions: some View {
        labeledButton("Finish Early", icon: "forward.fill") { confirmingFinish = true }
        clearButton
    }

    private var solveButton: some View {
        let restart = !game.steps.isEmpty
        return boardButton(restart ? "Restart Solve" : "Solve", icon: restart ? "arrow.clockwise" : "play.fill", prominent: true) {
            card = nil
            if let practiceSolve { practiceSolve() }
            else if restart { confirmingRestart = true }
            else { game.start() }
        }
        .foregroundStyle(.white)
        .disabled(game.loading)
    }

    var board: some View {
        HStack(spacing: 10) {
            BoardCards(game: game, card: $card, locked: locked)
            if game.running {
                playback
            } else {
                if game.setup.boardComplete {
                    solveButton
                } else {
                    Color.clear.frame(width: 44, height: 44)
                }
                if !game.steps.isEmpty {
                    boardButton("Clear Solve", icon: "trash") { confirmingClear = true }
                        .foregroundStyle(.red)
                        .disabled(game.loading)
                }
            }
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
        if game.steps.indices.contains(game.index) {
            TreeScreen(game: game, steps: game.steps, index: game.index)
        }
    }
}

struct TreeScreen: View {
    let game: Game
    let steps: [Step]
    let index: Int
    var practiceMove: ((Int) -> Void)?
    @State private var hand: Int?
    @State private var copied = false
    @State private var confirmingExport = false

    var step: Step { steps[index] }
    var node: Position { step.node }
    var player: Int { steps.prefix(index+1).compactMap(\.node.player).last ?? 0 }
    var moves: [Move] {
        if let actions = node.actions, actions.first?.label == "Check" { return actions }
        let cutoff = min(100, max(0, Double(game.setup.rareActionCutoff) ?? 0)) / 100
        return (node.actions ?? []).filter { ($0.frequency ?? 1) >= cutoff }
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
                            if game.steps.indices.contains(i) { game.index = i }
                        } label: {
                            VStack {
                                Text(title(item))
                                if let choice {
                                    if let action = item.node.actions?.first(where: { $0.choice == choice }) {
                                        Text(action.title).font(.helvetica(.caption))
                                    } else {
                                        cardText(choice).font(.helvetica(.caption))
                                    }
                                }
                            }
                            .padding(.horizontal, 8).frame(minHeight: 40)
                            .background(index == i ? Color.accentColor.opacity(0.15) : .clear, in: Capsule())
                        }.id(i)
                        if i+1 < steps.count { Image(systemName: "chevron.right").foregroundStyle(.secondary) }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .scrollIndicators(.hidden)
            .onChange(of: index) { _, i in proxy.scrollTo(i, anchor: .center) }
        }
    }

    var body: some View {
        VStack(spacing: 9) {
            Divider()
            HStack {
                timeline
                if practiceMove == nil {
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
            if let cards = node.cards {
                Menu("Choose card") {
                    ForEach(0..<4, id: \.self) { suit in
                        Menu {
                            ForEach(cards.filter { $0 / 13 == suit }.sorted(), id: \.self) { id in
                                Button { game.advance(id) } label: { cardText(id) }
                            }
                        } label: {
                            Image(systemName: suitIcons[suit])
                        }
                    }
                }.buttonStyle(.glass)
            }
            ForEach(moves) { move in
                Button {
                    if let practiceMove { practiceMove(move.choice) }
                    else { game.advance(move.choice) }
                } label: {
                    HStack {
                        Circle().fill(move.color).frame(width: 9, height: 9)
                        Text(move.title)
                        if let hand, node.ranges[player].indices.contains(hand),
                           let frequency = move.fraction(in: node.ranges[player][hand]) {
                            Text("(\(hands[hand]) - \(frequency.formatted(.percent.precision(.fractionLength(0...1)))))")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let freq = move.frequency { Text(freq, format: .percent.precision(.fractionLength(1))) }
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }.frame(minHeight: 30).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            if let result = node.showdown {
                showdownInfo(result)
            }
            Matrix(selected: hand, values: node.ranges[player], moves: moves, position: node) {
                hand = hand == $0 ? nil : $0
            }
            .onChange(of: step.path) { _, _ in
                if node.showdown != nil { hand = nil }
            }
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

private struct BoardCards: View {
    let game: Game
    @Binding var card: Int?
    let locked: Bool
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
                    .gesture(DragGesture(minimumDistance: 6)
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
        .disabled(used)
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
                        .scrollBounceBehavior(.basedOnSize)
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
    func boardPicker(game: Game, card: Binding<Int?>) -> some View {
        self.allowsHitTesting(card.wrappedValue == nil)
            .accessibilityHidden(card.wrappedValue != nil)
            .overlay {
                if card.wrappedValue != nil {
                    BoardPicker(game: game, card: card)
                }
            }
    }
}
