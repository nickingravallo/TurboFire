import SwiftUI
import UniformTypeIdentifiers

@main
struct TurboFire: App {
    init() {
        for state in [UIControl.State.normal, .selected] {
            UISegmentedControl.appearance().setTitleTextAttributes([.font: UIFont(name: "Helvetica", size: 13)!], for: state)
        }
    }

    var body: some Scene {
        #if targetEnvironment(macCatalyst)
        WindowGroup {
            Interface().font(.helvetica(.body))
                .frame(minWidth: 460, minHeight: 540)
        }
        .defaultSize(width: 850, height: 800)
        .commands { CommandGroup(replacing: .newItem) {} }
        #else
        WindowGroup { Interface().font(.helvetica(.body)).defersSystemGestures(on: .bottom) }
        #endif
    }
}

enum SectionID: String, CaseIterable {
    case ranges = "Ranges", actions = "Actions", solver = "Solver", settings = "Settings"

    var icon: String {
        switch self {
        case .ranges: "square.grid.3x3.fill"
        case .actions: "slider.horizontal.3"
        case .solver: "play.fill"
        case .settings: "gearshape.fill"
        }
    }
}

private struct SelectedTabBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct Interface: View {
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var game = Game()
    @State private var launching = true
    @AppStorage("completedTutorial") private var completedTutorial = false
    @State private var replay = false
    private var touring: Bool { !completedTutorial || replay }
    @State private var selected = SectionID.solver
    @GestureState private var touchingTabs = false
    @State private var confirmingReset = false
    @State private var player = 0
    @State private var hand = 0
    @State private var card: Int?
    @State private var logoRotation = LogoRotation()
    @State private var viewportHeight: CGFloat = 0

    func selector(_ tab: SectionID) -> some View {
        Button {
            selected = tab
        } label: {
            VStack(spacing: 3) {
                Image(systemName: tab.icon)
                    .font(.system(size: tab == .settings ? 22 : 17, weight: .medium))
                if tab != .settings {
                    Text(tab.rawValue).font(.helvetica(.caption2, bold: true)).lineLimit(1).minimumScaleFactor(0.65)
                }
            }
            .foregroundStyle(tab == selected ? Color.accentColor : .primary)
            .frame(maxWidth: .infinity, minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.snappy(duration: 0.22), value: selected)
        .anchorPreference(key: SelectedTabBounds.self, value: .bounds) { selected == tab ? $0 : nil }
        .accessibilityLabel(tab.rawValue)
        .accessibilityAddTraits(selected == tab ? .isSelected : [])
    }

    var navigation: some View {
        HStack(spacing: 10) {
            HStack(spacing: 0) {
                ForEach(SectionID.allCases.dropLast(), id: \.self) { selector($0) }
            }
            .padding(4)
            .glassEffect(.regular.interactive())
            selector(.settings)
                .frame(width: 48, height: 48)
                .padding(4)
                .glassEffect(.regular.interactive(), in: Circle())
        }
        .contentShape(Rectangle())
        .overlayPreferenceValue(SelectedTabBounds.self) { anchor in
            GeometryReader { proxy in
                if let anchor {
                    let bounds = proxy[anchor]
                    let expansion: CGFloat = touchingTabs && !reducedMotion ? 4 : 0
                    Capsule()
                        .strokeBorder(Color.accentColor.opacity(0.32), lineWidth: 1)
                        .background(.tint.opacity(touchingTabs ? 0.16 : 0.08), in: Capsule())
                        .frame(width: bounds.width + expansion, height: bounds.height + expansion)
                        .position(x: bounds.midX, y: bounds.midY)
                        .animation(reducedMotion ? nil : .snappy(duration: 0.22), value: selected)
                        .animation(.snappy(duration: 0.16), value: touchingTabs)
                }
                Color.clear.contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .updating($touchingTabs) { _, touching, _ in touching = true }
                        .onChanged { gesture in
                            let width = max(1, proxy.size.width - 66)
                            let x = gesture.location.x
                            let index = x >= width + 5 ? 3 : min(2, max(0, Int(x * 3 / width)))
                            let tab = SectionID.allCases[index]
                            if selected != tab { selected = tab }
                        })
            }
            .accessibilityHidden(true)
        }
        .frame(maxWidth: 420)
        .sensoryFeedback(.selection, trigger: selected)
        .onChange(of: selected) { _, _ in
            card = nil
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }

    var body: some View {
        @Bindable var game = game
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()
            GeometryReader { page in
                let center = (page.size.height + page.safeAreaInsets.bottom - page.safeAreaInsets.top) / 2
                let solver = selected == .solver
                let transition = solver && game.logo.transitioning
                let showLogo = solver && !touring && game.logo.phase != .results
                let centerBoard = solver && game.steps.isEmpty && page.size.height > 360
                let boardCenter = center - 63
                let inset = centerBoard ? max(12, boardCenter - 27) : 12
                let compact = page.size.height <= 360
                let top = compact ? 14.0 : min(80, page.size.height * 0.1)
                let side = compact ? 64 : min(240, page.size.width * 0.46, max(64, boardCenter - top - 88))
                ScrollView {
                    VStack(spacing: 14) {
                        switch selected {
                        case .ranges: RangeEditor(game: game, player: $player, hand: $hand).disabled(game.busy)
                        case .actions: Inputs(setup: $game.setup, settings: false, locked: game.busy)
                        case .settings:
                            Inputs(setup: $game.setup, settings: true, locked: game.busy)
                            Spacer(minLength: 20)
                            Button {
                                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                                replay = true
                            } label: {
                                Text("Show Tutorial").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glassProminent)
                            .controlSize(.large)
                            .disabled(game.busy)
                            Button(role: .destructive) { confirmingReset = true } label: {
                                Text("Reset Settings").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glass)
                            .controlSize(.large)
                            .disabled(game.busy)
                            .alert("Reset all values and clear the current solve?", isPresented: $confirmingReset) {
                                Button("Reset", role: .destructive) {
                                    game.clear()
                                    game.setup = .starter()
                                    player = 0
                                    hand = 0
                                }
                                Button("Cancel", role: .cancel) {}
                            }
                        case .solver: SolverScreen(game: game, card: $card)
                        }
                        if let error = game.error, error.section == selected { Text(error.localizedDescription).foregroundStyle(.red).font(.helvetica(.footnote)) }
                    }
                    .frame(maxWidth: selected == .solver ? 850 : selected == .ranges ? 710 : 500)
                    .padding(.horizontal, 10)
                    .padding(.top, inset)
                    .padding(.bottom, 12)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: selected == .settings ? viewportHeight : nil)
                }
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    max(0, geometry.containerSize.height - geometry.contentInsets.top - geometry.contentInsets.bottom)
                } action: { _, height in
                    viewportHeight = height
                }
                .defaultScrollAnchor(selected == .solver && game.steps.isEmpty && !centerBoard ? .center : .top, for: .alignment)
                .id(selected)
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
                .safeAreaInset(edge: .top, spacing: 0) {
                    if compact && showLogo && !transition {
                        Color.clear.frame(height: side + top)
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    VStack(spacing: 10) {
                        if selected == .solver && game.running {
                            SolverStatus(game: game)
                        }
                        navigation
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 5)
                }
                .animation(transition || touring ? nil : .easeOut(duration: reducedMotion ? 0.15 : 0.38)) { content in
                    content.opacity(launching || transition ? 0 : 1)
                }
                .allowsHitTesting(!transition)
                .accessibilityHidden(transition)
                .overlay {
                    if showLogo {
                        SolverLogo(motion: game.logo, side: side, top: top, reduced: reducedMotion, rotation: $logoRotation)
                            .transition(.opacity)
                    }
                }
            }
        }
        .boardPicker(game: game, card: $card)
        .allowsHitTesting(!launching && !touring)
        .accessibilityHidden(launching || touring)
        .overlay {
            if touring {
                GuidedTutorial(presets: RangePreset.defaults) {
                    completedTutorial = true
                    replay = false
                }
            }
        }
        .task {
            let animateLaunch = !touring
            if animateLaunch && !reducedMotion {
                logoRotation = LogoRotation(distance: 1, started: ProcessInfo.processInfo.systemUptime, duration: 0.85, tapped: true)
            }
            await game.restore()
            withAnimation(animateLaunch ? .easeOut(duration: reducedMotion ? 0.15 : 0.38) : nil) { launching = false }
        }
        .onChange(of: game.error?.id) { _, _ in
            if let error = game.error { selected = error.section }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            game.requestBackgroundProcessing()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { game.returnToApp() }
        }
        #if !targetEnvironment(macCatalyst)
        .onOpenURL { url in
            if url == SolveActivity.url {
                replay = false
                selected = .solver
                game.dismissCompletedSolve()
            }
        }
        #endif
        .onChange(of: game.setup.boardComplete) { _, complete in
            if !complete { logoRotation = LogoRotation() }
        }
        .onChange(of: game.logo) { _, motion in
            if motion.phase == .idle || motion.phase == .results { logoRotation = LogoRotation() }
        }
        .task(id: game.logo) {
            let motion = game.logo
            guard motion.transitioning else { return }
            let end = motion.started + (reducedMotion ? 0.12 : motion.shatterTime + LogoMotion.flight)
            let delay = max(0, end - ProcessInfo.processInfo.systemUptime)
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard motion == game.logo else { return }
            game.logo = LogoMotion(motion.phase == .completing ? .results : .idle)
        }
    }
}

private struct SettingLabel: View {
    let title: String
    let explanation: String
    @State private var showing = false

    var body: some View {
        HStack(spacing: 0) {
            Text(title)
            Button {
                showing = true
            } label: {
                Image(systemName: "info.circle")
                    .frame(width: 36, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("About \(title)")
            .popover(isPresented: $showing) {
                Text(explanation)
                    .font(.helvetica(.subheadline))
                    .frame(idealWidth: 240, maxWidth: 260, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding()
                    .presentationCompactAdaptation(.popover)
            }
        }
    }
}

struct Inputs: View {
    @Binding var setup: Setup
    let settings: Bool
    let locked: Bool
    @FocusState private var editing: Bool

    func number(_ value: Binding<String>, whole: Bool = false) -> some View {
        TextField("–", text: value)
            .disabled(locked)
            .foregroundStyle(locked ? Color.secondary : Color.primary)
            .keyboardType(whole ? .numberPad : .decimalPad)
            .multilineTextAlignment(.center)
            .monospacedDigit()
            .focused($editing)
            .frame(minWidth: 36, maxWidth: 82, minHeight: 42)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
            .onChange(of: value.wrappedValue) { _, text in
                if text.contains(",") { value.wrappedValue = text.replacingOccurrences(of: ",", with: ".") }
            }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if settings {
                Text("Settings").font(.helvetica(.headline, bold: true))
                LabeledContent {
                    number($setup.target)
                } label: {
                    SettingLabel(title: "Target exploitability (% pot)",
                                 explanation: "The solver stops when the average gain from playing a perfect counterstrategy falls to this percentage of the starting pot or less. Lower targets usually take longer.")
                }
                Divider()
                LabeledContent {
                    number($setup.rareActionCutoff)
                } label: {
                    SettingLabel(title: "Rare action cutoff (%)",
                                 explanation: "Hides responses to a bet or raise used less often than this percentage across the player's range. Set it to 0 to show every response. This only affects the display.")
                }
            } else {
                Text("Bet sizes (% pot)").font(.helvetica(.headline, bold: true))
                ForEach(players, id: \.self) { player in
                    HStack {
                        Text(player.capitalized).frame(width: 62, alignment: .leading)
                        Spacer(minLength: 0)
                        ForEach(0..<3, id: \.self) { i in
                            number(Binding(get: { setup.bets[player]?[i] ?? "" }, set: { setup.bets[player]?[i] = $0 }))
                        }
                    }
                }
                Divider()
                LabeledContent("Raise (× bet)") { number($setup.raise) }
                Divider()
                Text("Pot Settings").font(.helvetica(.headline, bold: true))
                LabeledContent("Starting Pot") { number($setup.pot.startingPot, whole: true) }
                LabeledContent("Hero Stack") { number($setup.pot.heroStack, whole: true) }
                LabeledContent("Villain Stack") { number($setup.pot.villainStack, whole: true) }
                LabeledContent("Total Pot") {
                    Text(setup.pot.total.map { String($0) } ?? "–")
                        .monospacedDigit()
                        .frame(width: 82)
                }
            }
        }
        .font(.helvetica(.subheadline))
        .padding(.horizontal, 6)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button { editing = false } label: { Image(systemName: "checkmark") }
            }
        }
    }
}

struct RangeCSV: Transferable {
    let data: Data
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { (value: RangeCSV) in value.data }
    }
}

struct WeightControl: View {
    let game: Game
    let player: Int
    let hand: Int

    var body: some View {
        let key = players[player], name = hands[hand]
        let weight = Binding<Double>(get: { game.setup.ranges[key]?[name] ?? 0 }, set: { value in
            game.setup.ranges[key, default: [:]][name] = value == 0 ? nil : value
        })
        HStack(spacing: 10) {
            Text(name).frame(width: 38, alignment: .leading)
            Slider(value: weight, in: 0...1, step: 0.01)
                .controlSize(.small)
                .accessibilityLabel(name)
            Text(weight.wrappedValue, format: .percent.precision(.fractionLength(0...1)))
                .monospacedDigit().frame(minWidth: 48, alignment: .trailing)
        }
        .font(.helvetica(.subheadline, bold: true))
        .padding(.horizontal, 6)
        .frame(minHeight: 44)
        .frame(maxWidth: 600)
    }
}

private struct RangeActions: View {
    let empty: Bool
    let load: () -> Void
    let open: () -> Void
    let save: () -> Void
    let clear: () -> Void
    @State private var showing = false

    private func action(_ title: String, _ icon: String, role: ButtonRole? = nil, perform: @escaping () -> Void) -> some View {
        Button(role: role) {
            showing = false
            perform()
        } label: {
            Label(title, systemImage: icon)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
    }

    var body: some View {
        Button { showing.toggle() } label: {
            Image(systemName: "chevron.down")
                .font(.helvetica(.subheadline, bold: true))
                .frame(width: 32, height: 32)
                .glassEffect(.regular, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Range actions")
        .popover(isPresented: $showing, arrowEdge: .top) {
            VStack(spacing: 0) {
                action("Load Default", "square.grid.3x3", perform: load)
                action("Load CSV", "folder", perform: open)
                action("Save CSV", "square.and.arrow.down", perform: save).disabled(empty)
                Divider()
                action("Clear", "trash", role: .destructive, perform: clear).disabled(empty)
            }
            .buttonStyle(.borderless)
            .tint(.primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .frame(width: 200)
            .presentationCompactAdaptation(.popover)
        }
    }
}

private struct RangePreview: View {
    let weights: [Double]

    var body: some View {
        Canvas { context, size in
            let side = max(0, (size.width - 12) / 13)
            let font = Font.custom("Helvetica", fixedSize: min(15, side * 0.37))
            for i in hands.indices {
                let x = CGFloat(i % 13) * (side + 1)
                let y = CGFloat(i / 13) * (side + 1)
                let cell = CGRect(x: x, y: y, width: side, height: side)
                context.fill(Path(cell), with: .color(Color(uiColor: .secondarySystemBackground)))
                if weights[i] > 0 {
                    let fill = CGRect(x: x, y: y, width: side * weights[i], height: side)
                    context.fill(Path(fill), with: .color(.accentColor.opacity(0.36)))
                }
                context.draw(Text(hands[i]).font(font), at: CGPoint(x: cell.midX, y: cell.midY))
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityChildren {
            ForEach(hands.indices, id: \.self) { i in
                Text(hands[i]).accessibilityValue(weights[i].formatted(.percent))
            }
        }
    }
}

private struct DefaultRangePicker: View {
    let presets: [RangePreset]
    @State var preset: Int
    let load: (Weights) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let selected = presets[preset]
        ScrollView {
            VStack(spacing: 14) {
                Picker("Load Default", selection: $preset) {
                    ForEach(players.indices, id: \.self) { i in Text(players[i].capitalized).tag(i) }
                }
                .pickerStyle(.segmented)
                RangePreview(weights: selected.preview)
                    .id(preset)
                HStack {
                    Button("Cancel") { dismiss() }.buttonStyle(.glass)
                    Button("Load Default") {
                        load(selected.weights)
                        dismiss()
                    }
                    .buttonStyle(.glassProminent)
                }
            }
            .padding()
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

struct RangeEditor: View {
    let game: Game
    @Binding var player: Int
    @Binding var hand: Int
    @State private var importing = false
    @State private var exporting = false
    @State private var exportFile: RangeCSV?
    @State private var confirming = false
    @State private var choosing = false
    var key: String { players[player] }
    var weights: Weights { game.setup.ranges[key] ?? [:] }

    var body: some View {
        HStack {
            Picker("Ranges", selection: $player) {
                ForEach(0..<2) { i in Text(players[i].capitalized).tag(i) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 300)
            RangeActions(empty: weights.isEmpty) {
                choosing = true
            } open: {
                importing = true
            } save: {
                let rows = weights.keys.sorted().map { "\($0),\(weights[$0]!)" }
                exportFile = RangeCSV(data: Data((["hand,weight"] + rows).joined(separator: "\n").utf8))
                exporting = true
            } clear: {
                confirming = true
            }
        }
        TabView(selection: $player) {
            ForEach(players.indices, id: \.self) { index in
                let owner = players[index]
                let range = game.setup.ranges[owner] ?? [:]
                Matrix(selected: hand, values: hands.map { [range[$0] ?? 0] }, moves: []) { cell in
                    hand = cell
                    let name = hands[cell]
                    game.setup.ranges[owner, default: [:]][name] = range[name] == nil ? 1 : nil
                }
                .tag(index)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .aspectRatio(1, contentMode: .fit)
        .animation(.snappy, value: player)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.commaSeparatedText, .plainText]) { result in
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                game.setup.ranges[key] = try parseCSV(Data(contentsOf: url))
                game.error = nil
            } catch { game.error = Problem(error.localizedDescription, in: .ranges) }
        }
        .fileExporter(isPresented: $exporting, item: exportFile, contentTypes: [.commaSeparatedText], defaultFilename: key) { result in
            if case .failure(let error) = result { game.error = Problem(error.localizedDescription, in: .ranges) }
        }
        .confirmationDialog("Clear \(key.capitalized) range?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Clear", role: .destructive) { game.setup.ranges[key] = [:] }
        }
        .sheet(isPresented: $choosing) {
            DefaultRangePicker(presets: game.presets, preset: player) { weights in
                game.setup.ranges[key] = weights
            }
        }
        WeightControl(game: game, player: player, hand: hand)
    }
}

private enum Lesson: Int, CaseIterable {
    case welcome, board, ranges, actions, settings, solve, results

    var title: String {
        switch self {
        case .welcome: "Welcome to TurboFire"
        case .board: "Solver"
        case .ranges: "Ranges"
        case .actions: "Actions"
        case .settings: "Settings"
        case .solve: "Run a solve"
        case .results: "Example results"
        }
    }

    var instructions: String {
        switch self {
        case .welcome: "TurboFire is a free, on-device game theory optimal (GTO) poker solver for studying postflop play. Explore how often each player should check, bet, call, raise or fold."
        case .board: "Solver sets the community cards both players share. The first three are the flop, followed by the turn and river. Tap a slot to change its card."
        case .ranges: "A range describes the hands a player could hold. Set your range for the hero or villain, and tap a hand to add or remove it. The slider sets how often that hand is in the range."
        case .actions: "Actions defines the bets and raises the solver can consider. Bet sizes are percentages of the pot. A raise of 2.5 means 2.5 times the bet. The pot and stacks set the chips in play."
        case .settings: "Settings controls accuracy and which responses appear in results. A lower exploitability target asks for a more precise strategy and can take longer. Set the rare action cutoff to zero to show every response. You likely don't have to touch these settings!"
        case .solve: "A solve calculates a strategy for both players using your board, ranges and bet sizes. Tap Play to open a sample solve. In a real solve, you can pause, resume or finish early for a less precise result."
        case .results: "Results show how often each hand takes each action. Tap a card to see how often a hand is held. Choose an action at the top to progress through the game tree until showdown."
        }
    }
}

private struct GuidedTutorial: View {
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @State private var game: Game
    @State private var lesson = Lesson.welcome
    @State private var player = 0
    @State private var hand = 0
    @State private var card: Int?
    let close: () -> Void

    init(presets: [RangePreset], close: @escaping () -> Void) {
        _game = State(initialValue: Game(practicePresets: presets))
        self.close = close
    }

    private func go(_ next: Lesson) {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        card = nil
        game.error = nil
        game.index = 0
        game.steps = next == .results ? [example()] : []
        lesson = next
    }

    private func example(path: [Int] = []) -> Step {
        let board = ["Qs", "8s", "3h", "5d", "2c"].compactMap { deck.firstIndex(of: $0) }
        let weights = hands.map { name -> [Double] in
            switch name {
            case "AA": [1, 0.2, 0.8]
            case "KK": [1, 0.4, 0.6]
            case "JJ": [1, 0.9, 0.1]
            default: [0, 0, 0]
            }
        }
        let responding = path == [1]
        let called = path == [1, 1]
        let folded = path == [1, 0]
        let moves = responding
            ? [Move(label: "Fold", chips: 0, choice: 0, frequency: 0.5),
               Move(label: "Call", chips: 50, choice: 1, frequency: 0.5)]
            : [Move(label: "Check", chips: 0, choice: 0, frequency: 0.5),
               Move(label: "Bet", chips: 50, choice: 1, frequency: 0.5)]
        let shares = hands.map { name -> Double? in
            switch name {
            case "AA": 1
            case "KK": 0.5
            case "JJ": 0
            default: nil
            }
        }
        let showdown = path == [0] || called ? Showdown(overall: 0.5, hands: shares) : nil
        let acting = path.isEmpty || responding
        let bet = path.first == 1 ? 50 : 0
        let call = called ? 50 : 0
        let node = Position(kind: acting ? "action" : "terminal", pot: 100 + bet + call,
                            stacks: [200 - bet, 200 - call], winner: folded ? 0 : nil,
                            player: acting ? path.count : nil, cards: nil, actions: acting ? moves : nil,
                            ranges: [weights, weights], showdown: showdown)
        return Step(path: path, board: board, node: node)
    }

    @ViewBuilder private var practice: some View {
        @Bindable var game = game
        switch lesson {
        case .welcome: EmptyView()
        case .board, .solve:
            SolverScreen(game: game, card: $card, practiceSolve: { go(lesson == .board ? .ranges : .results) })
        case .ranges:
            RangeEditor(game: game, player: $player, hand: $hand)
            if let error = game.error { Text(error.localizedDescription).foregroundStyle(.red) }
        case .actions, .settings:
            Inputs(setup: $game.setup, settings: lesson == .settings, locked: false)
        case .results:
            if game.steps.indices.contains(game.index) {
                TreeScreen(game: game, steps: game.steps, index: game.index) { choice in
                    let branch = game.steps.prefix(game.index + 1)
                    let path = game.steps[game.index].path + [choice]
                    game.steps = Array(branch) + [example(path: path)]
                    game.index = branch.count
                }
            }
        }
    }

    private var guidance: String {
        guard lesson == .results, game.steps.indices.contains(game.index) else { return lesson.instructions }
        let node = game.steps[game.index].node
        if node.showdown != nil {
            return "Blue shows Hero’s share and gray shows Villain’s. Tap a hand to inspect it. Tap Hero above to try a different line."
        }
        if node.winner != nil {
            return "Villain folded, so Hero wins the pot. Tap an earlier decision above to try another action. In a real solve, the trash icon clears the results."
        }
        if node.player == 1 {
            return "Villain faces a bet of 50. Tap Call to reach showdown or Fold to give Hero the pot. Tap Hero above to revisit the bet."
        }
        return lesson.instructions
    }

    private var guide: some View {
        VStack(alignment: .leading, spacing: 6) {
            if lesson == .welcome {
                Image("SolverLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 144)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 18)
                    .accessibilityHidden(true)
            }
            ProgressView(value: Double(lesson.rawValue + 1), total: Double(Lesson.allCases.count))
            HStack {
                Text(lesson.title).font(.helvetica(.headline, bold: true))
                Spacer()
                Button("Skip", action: close).foregroundStyle(.secondary).frame(minHeight: 44)
            }
            Text(guidance).fixedSize(horizontal: false, vertical: true)
            HStack {
                if let previous = Lesson(rawValue: lesson.rawValue - 1) {
                    Button("Back") { go(previous) }.frame(minHeight: 44)
                }
                Spacer()
                Button {
                    if let next = Lesson(rawValue: lesson.rawValue + 1) { go(next) }
                    else { close() }
                } label: {
                    Text(lesson == .results ? "Done" : "Next")
                        .font(.helvetica(.subheadline, bold: true))
                        .foregroundStyle(Color(uiColor: .systemBackground))
                        .padding(.horizontal, 24)
                        .frame(minHeight: 44)
                        .background(Color.primary, in: Capsule())
                        .contentShape(Capsule())
                }
            }
        }
        .font(.helvetica(.subheadline))
        .padding(16)
        .frame(maxWidth: 600)
    }

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width > proxy.size.height && proxy.size.width > 550
            let layout = wide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                if lesson != .welcome {
                    ScrollView {
                        VStack(spacing: 12) { practice }
                            .padding(12)
                            .frame(maxWidth: 560)
                            .frame(maxWidth: .infinity)
                    }
                    .defaultScrollAnchor(.center, for: .alignment)
                    .scrollDismissesKeyboard(.interactively)
                    .id(lesson)
                }
                ViewThatFits(in: .vertical) {
                    guide.fixedSize(horizontal: false, vertical: true)
                    ScrollView { guide }
                        .frame(maxHeight: wide || lesson == .welcome ? proxy.size.height : proxy.size.height * 0.48)
                }
                .frame(maxWidth: wide && lesson != .welcome ? proxy.size.width * 0.43 : .infinity)
                .background(lesson == .welcome ? Color.clear : Color(uiColor: .secondarySystemBackground))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .id(lesson == .welcome)
            .transition(.asymmetric(insertion: .opacity, removal: .identity))
            .animation(reducedMotion ? nil : .easeOut(duration: 0.16), value: lesson == .welcome)
        }
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
        .boardPicker(game: game, card: $card)
    }
}
