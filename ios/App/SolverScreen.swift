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
        let total = moves.reduce(0.0) { $0 + ($1.fraction(in: data) ?? 0) }
        return Button {
            choose(i)
        } label: {
            Text(hands[i])
                .font(.system(size: min(15, width * 0.37), weight: .medium))
                .minimumScaleFactor(0.65).lineLimit(1)
                .frame(width: width, height: height)
                .background(alignment: .leading) {
                    if total > 0 {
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
        .accessibilityValue(weight.formatted(.percent))
    }
}

struct SolverScreen: View {
    let game: Game
    @Binding var card: Int?
    private var locked: Bool { game.busy || !game.steps.isEmpty }

    private func boardButton(_ name: String, icon: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 34, height: 34)
                .glassEffect(.regular.tint(prominent ? Color.blue : nil).interactive(), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }

    private var playback: some View {
        let expanded = game.paused && !game.finishing
        return ZStack {
            if expanded {
                boardButton("Finish", icon: "forward.fill") { game.finishEarly() }
                    .offset(y: -49)
                boardButton("Clear", icon: "trash") { card = nil; game.discard() }
                    .foregroundStyle(.red)
                    .offset(y: 49)
            }
            boardButton(game.paused ? "Resume" : "Pause", icon: game.paused ? "play.fill" : "pause.fill") {
                game.togglePause()
            }
            .disabled(game.finishing)
        }
        .frame(width: 44, height: 142)
        .animation(.snappy(duration: 0.28), value: expanded)
    }

    var board: some View {
        GlassEffectContainer(spacing: 2) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    ForEach(0..<5, id: \.self) { i in
                        let id = deck.firstIndex(of: game.setup.board[i])
                        let shape = RoundedRectangle(cornerRadius: 10)
                        Button { card = card == i ? nil : i } label: {
                            Text(id.map(cardName) ?? "")
                                .font(.headline).minimumScaleFactor(0.65).lineLimit(1)
                                .foregroundStyle(id.map { (13..<39).contains($0) } == true ? Color.red : .primary)
                                .frame(maxWidth: .infinity, minHeight: 54, maxHeight: 54)
                                .contentShape(shape)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.tint(card == i ? Color.accentColor.opacity(0.3) : nil).interactive(), in: shape)
                        .accessibilityLabel(i < 3 ? "Flop card \(i+1)" : i == 3 ? "Turn" : "River")
                    }
                }
                .frame(maxWidth: 294)
                .disabled(locked)
                .allowsHitTesting(!locked)
                .opacity(locked ? 0.7 : 1)
                if game.running {
                    playback
                } else {
                    if game.setup.boardComplete && (game.steps.isEmpty || game.resumable) {
                        boardButton(game.resumable ? "Resume" : "Solve", icon: "play.fill", prominent: true) {
                            card = nil
                            game.start(resume: game.resumable)
                        }
                        .foregroundStyle(.white)
                        .disabled(game.loading)
                    } else if game.steps.isEmpty {
                        Color.clear.frame(width: 44, height: 44)
                    }
                    if !game.steps.isEmpty {
                        boardButton("Clear", icon: "trash") { card = nil; game.discard() }
                            .foregroundStyle(.red)
                            .disabled(game.loading)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: game.steps.isEmpty ? .center : .trailing)
    }

    var body: some View {
        board
        if let card, !locked {
            VStack(spacing: 4) {
                ForEach(0..<4, id: \.self) { suit in
                    HStack(spacing: 1) {
                        ForEach(0..<13, id: \.self) { rank in
                            let id = suit * 13 + rank
                            let current = game.setup.board[card] == deck[id]
                            Button {
                                var cards = game.setup.board
                                cards[card] = current ? "" : deck[id]
                                game.setup.board = cards
                                self.card = nil
                            } label: {
                                Text(cardName(id))
                                    .font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.6)
                                    .foregroundStyle(suit == 1 || suit == 2 ? Color.red : .primary)
                                    .frame(maxWidth: .infinity, minHeight: 36)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .glassEffect(.regular.tint(current ? Color.accentColor.opacity(0.3) : nil).interactive(), in: RoundedRectangle(cornerRadius: 6))
                            .disabled(!current && game.setup.board.contains(deck[id]))
                        }
                    }
                }
            }.frame(maxWidth: 530)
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
        let cutoff = min(100, max(0, Double(game.setup.rareActionCutoff) ?? 0)) / 100
        return (node.actions ?? []).filter { ($0.frequency ?? 1) >= cutoff }
    }

    func title(_ step: Step) -> String {
        if let player = step.node.player { return players[player].capitalized }
        if let winner = step.node.winner { return players[winner].capitalized + " wins" }
        if step.node.kind == "deal" { return step.board.count == 3 ? "Turn" : "River" }
        return "Showdown"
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
            Matrix(selected: hand, values: node.ranges[player], moves: moves) { hand = hand == $0 ? nil : $0 }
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
