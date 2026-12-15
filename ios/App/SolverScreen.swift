import SwiftUI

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
                .font(.system(size: min(15, width * 0.37), weight: .medium))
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
    private let boardHeight: CGFloat = 38
    private var locked: Bool { game.busy || !game.steps.isEmpty }

    private func controlIcon(_ icon: String, prominent: Bool = false) -> some View {
        let solve = prominent && !game.resumable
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

    @GestureState private var draggedCard: Int?
    private var selection: Int? { draggedCard ?? card }
    @Namespace private var highlight
    @State private var confirmingFinish = false
    @State private var confirmingResume = false
    @State private var confirmingClear = false

    private func labeledButton(_ name: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 2) {
                Text(name).font(.subheadline.weight(.medium)).lineLimit(1)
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
        let expanded = game.paused && !game.finishing
        return boardButton(game.paused ? "Resume" : "Pause", icon: game.paused ? "play.fill" : "pause.fill") {
            game.togglePause()
        }
        .disabled(game.finishing)
        .frame(height: 142)
        .overlay(alignment: .topTrailing) {
            if expanded {
                labeledButton("Finish Early", icon: "forward.fill") { confirmingFinish = true }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if expanded { clearButton }
        }
    }

    private func slot(_ i: Int) -> some View {
        let id = deck.firstIndex(of: game.setup.board[i])
        return Button { card = card == i ? nil : i } label: {
            Text(id.map(cardName) ?? "")
                .font(.headline).minimumScaleFactor(0.65).lineLimit(1)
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

    private var cards: some View {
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

    private var solveButton: some View {
        boardButton(game.resumable ? "Resume" : "Solve", icon: "play.fill", prominent: true) {
            card = nil
            if game.resumable { confirmingResume = true }
            else { game.start() }
        }
        .foregroundStyle(.white)
        .disabled(game.loading)
    }

    var board: some View {
        HStack(spacing: 10) {
            cards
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
        .alert("Do you want to continue solving the current board?", isPresented: $confirmingResume) {
            Button("Resume") { game.start() }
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

    private func suitRow(_ suit: Int, card: Int) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(0..<13, id: \.self) { rank in
                    let id = suit * 13 + rank
                    let current = game.setup.board[card] == deck[id]
                    Button {
                        game.setup.board[card] = current ? "" : deck[id]
                        if !current { self.card = card < 4 ? card + 1 : nil }
                    } label: {
                        Text(cardName(id))
                            .font(.body.weight(.medium))
                            .foregroundStyle(suit == 1 || suit == 2 ? Color.red : .primary)
                            .frame(width: 44, height: 44)
                            .background(.tint.opacity(current ? 0.18 : 0), in: Circle())
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!current && game.setup.board.contains(deck[id]))
                    .accessibilityAddTraits(current ? .isSelected : [])
                    .overlay(alignment: .trailing) {
                        if rank < 12 { Rectangle().fill(.separator).frame(width: 1, height: 18) }
                    }
                }
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned)
        .padding(4)
        .clipShape(Capsule())
        .glassEffect(.regular)
    }

    var body: some View {
        board
        if let card, !locked {
            VStack(spacing: 10) {
                ForEach(0..<4, id: \.self) { suit in
                    suitRow(suit, card: card)
                }
            }
            .frame(maxWidth: 590)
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
    @State private var hand: Int?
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
                                    Text(item.node.actions?.first(where: { $0.choice == choice })?.title ?? cardName(choice)).font(.caption)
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
            timeline
            HStack {
                Text(step.board.map(cardName).joined(separator: " ")).bold()
                Spacer()
                Text("Pot \(node.pot)")
                ForEach(0..<2) { i in Text("\(players[i].capitalized) \(node.stacks[i])") }
            }.lineLimit(1).minimumScaleFactor(0.65)
            if let cards = node.cards {
                Menu("Choose card") {
                    ForEach(0..<4, id: \.self) { suit in
                        Menu(String(suits[suit])) {
                            ForEach(cards.filter { $0 / 13 == suit }.sorted(), id: \.self) { id in
                                Button(cardName(id)) { game.advance(id) }
                            }
                        }
                    }
                }.buttonStyle(.glass)
            }
            ForEach(moves) { move in
                Button { game.advance(move.choice) } label: {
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
        .font(.footnote)
        .disabled(game.loading)
    }
}

private struct SolverPill: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.caption.monospacedDigit())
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
