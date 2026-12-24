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
        WindowGroup { Interface().font(.helvetica(.body)) }
        #endif
    }
}

enum SectionID: String, CaseIterable {
    case ranges = "Ranges", actions = "Actions", solver = "Solver", settings = "Settings"

    var tabRole: TabRole? {
        guard self == .settings else { return nil }
        #if compiler(>=6.4)
        if #available(iOS 27.0, macCatalyst 27.0, *) { return .prominent }
        #endif
        return .search
    }

    var icon: String {
        switch self {
        case .ranges: "square.grid.3x3.fill"
        case .actions: "slider.horizontal.3"
        case .solver: "play.fill"
        case .settings: "gearshape.fill"
        }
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
    @State private var confirmingReset = false
    @State private var player = 0
    @State private var hand = 0
    @State private var card: Int?
    @State private var logoRotation = LogoRotation()

    @ViewBuilder
    private func content(for section: SectionID) -> some View {
        @Bindable var game = game
        switch section {
        case .ranges: RangeEditor(game: game, player: $player, hand: $hand).disabled(game.busy)
        case .actions: Inputs(setup: $game.setup, settings: false, locked: game.busy)
        case .settings:
            Inputs(setup: $game.setup, settings: true, locked: game.busy)
            Spacer(minLength: 20)
            Link(destination: URL(string: "https://github.com/nickingravallo/TurboFire")!) {
                Text("TurboFire on GitHub").foregroundStyle(.black).frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .tint(.white)
            .controlSize(.large)
            Button {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                replay = true
            } label: {
                Text("Replay Tutorial").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .tint(.blue)
            .controlSize(.large)
            .disabled(game.busy)
            Button(role: .destructive) { confirmingReset = true } label: {
                Text("Reset Settings").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .tint(.red)
            .controlSize(.large)
            .disabled(game.busy)
            .alert("Reset all values and clear the current solve?", isPresented: $confirmingReset) {
                Button("Reset", role: .destructive) {
                    game.clear()
                    game.setup = Setup()
                    player = 0
                    hand = 0
                    selected = .solver
                }
                Button("Cancel", role: .cancel) {}
            }
        case .solver: SolverScreen(game: game, card: $card)
        }
        if let error = game.error, error.section == section { Text(error.localizedDescription).foregroundStyle(.red).font(.helvetica(.footnote)) }
    }

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()
            GeometryReader { page in
                let center = (page.size.height + page.safeAreaInsets.bottom - page.safeAreaInsets.top) / 2
                let solver = selected == .solver
                let transition = solver && game.logo.transitioning
                let showLogo = solver && !touring && game.logo.phase != .results
                let centerBoard = game.steps.isEmpty && page.size.height > 360
                let boardCenter = center - 63
                let inset = centerBoard ? max(12, boardCenter - 27) : 12
                let compact = page.size.height <= 360
                let top = compact ? 14.0 : min(80, page.size.height * 0.1)
                let side = compact ? 64 : min(240, page.size.width * 0.46, max(64, boardCenter - top - 88))
                TabView(selection: $selected) {
                    ForEach(SectionID.allCases, id: \.self) { section in
                        Tab(section.rawValue, systemImage: section.icon, value: section, role: section.tabRole) {
                            GeometryReader { viewport in
                                let isSolver = section == .solver
                                let results = isSolver && !game.steps.isEmpty
                                ScrollView {
                                    VStack(spacing: results ? 6 : 14) {
                                        content(for: section)
                                    }
                                    .frame(maxWidth: isSolver ? (results ? 560 : 850) : section == .ranges ? 710 : 500)
                                    .padding(.horizontal, 10)
                                    .padding(.top, isSolver ? (results ? 6 : inset) : 12)
                                    .padding(.bottom, 16)
                                    .frame(maxWidth: .infinity, minHeight: section == .settings ? viewport.size.height : nil)
                                    .contentShape(Rectangle())
                                }
                                .defaultScrollAnchor(isSolver && !results && compact ? .center : .top, for: .alignment)
                                .id(results)
                                .scrollBounceBehavior(.always, axes: .vertical)
                                .scrollDismissesKeyboard(.interactively)
                                .safeAreaInset(edge: .top, spacing: 0) {
                                    if isSolver && compact && showLogo && !transition {
                                        Color.clear.frame(height: side + top)
                                    }
                                }
                                .safeAreaInset(edge: .bottom, spacing: 0) {
                                    if isSolver && game.running {
                                        SolverStatus(game: game)
                                            .padding(.horizontal, 10)
                                            .padding(.bottom, 10)
                                    }
                                }
                            }
                        }
                    }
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
        .onChange(of: selected) { _, _ in
            card = nil
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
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
            game.logo = LogoMotion(motion.phase == .discarding ? .idle : .results)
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
    var practiceBet: (() -> Void)?
    @FocusState private var editing: Bool

    func number(_ value: Binding<String>, whole: Bool = false) -> some View {
        TextField("–", text: value)
            .textFieldStyle(.roundedBorder)
            .disabled(locked)
            .foregroundStyle(locked ? Color.secondary : Color.primary)
            .keyboardType(whole ? .numberPad : .decimalPad)
            .multilineTextAlignment(.center)
            .monospacedDigit()
            .focused($editing)
            .frame(minWidth: 36, maxWidth: 82, minHeight: 42)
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
                                 explanation: "After each action, hides hands that take it less often than this percentage. Also hides responses to bets or raises below this percentage across the range. Set to 0 to turn off filtering. The solve stays unchanged.")
                }
            } else {
                Text("Bet sizes (% pot)").font(.helvetica(.headline, bold: true))
                ForEach(players, id: \.self) { player in
                    HStack {
                        Text(player.capitalized).frame(width: 62, alignment: .leading)
                        Spacer(minLength: 0)
                        ForEach(0..<3, id: \.self) { i in
                            let value = Binding(get: { setup.bets[player]?[i] ?? "" }, set: { setup.bets[player]?[i] = $0 })
                            if let practiceBet, player == players[0], i == 0 {
                                Button(action: practiceBet) {
                                    Text(value.wrappedValue)
                                        .monospacedDigit()
                                        .frame(minWidth: 36, maxWidth: 82, minHeight: 34)
                                        .background(.background, in: RoundedRectangle(cornerRadius: 8))
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .tutorialTarget(true)
                            } else {
                                number(value)
                            }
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
        let name = hands[hand]
        VStack(spacing: 0) {
            row()
            if let combos = suitedCombos[name], (game.setup.ranges[players[player]]?.frequency(name) ?? 0) > 0 {
                ForEach(combos.indices, id: \.self) { index in
                    row(suit: index, combo: combos[index])
                }
            }
        }
    }

    private func row(suit: Int? = nil, combo: String? = nil) -> some View {
        let key = players[player], name = hands[hand]
        let weight = Binding<Double>(get: {
            let range = game.setup.ranges[key] ?? [:]
            if let combo { return range[combo] ?? range[name] ?? 0 }
            return range.frequency(name)
        }, set: { value in
            game.setup.ranges[key, default: [:]].setFrequency(value, for: name, combo: combo)
        })
        return HStack(spacing: 10) {
            Group {
                if let suit { SuitIcon(suit: suit) }
                else { Text(name) }
            }
            .frame(width: 38, alignment: .leading)
            Slider(value: weight, in: 0...1, step: 0.01)
                .controlSize(.small)
                .accessibilityLabel(combo ?? name)
            Text(weight.wrappedValue, format: .percent.precision(.fractionLength(0...1)))
                .monospacedDigit().frame(width: 64, alignment: .trailing)
        }
        .font(.helvetica(.subheadline, bold: true))
        .padding(.horizontal, 6)
        .frame(minHeight: 44)
        .frame(maxWidth: 600)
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
        .scrollBounceBehavior(.always, axes: .vertical)
    }
}

struct RangeEditor: View {
    let game: Game
    @Binding var player: Int
    @Binding var hand: Int
    var tutorial: Tutorial?
    @State private var importing = false
    @State private var exporting = false
    @State private var exportFile: RangeCSV?
    @State private var confirming = false
    @State private var choosing = false
    var key: String { players[player] }
    var weights: Weights { game.setup.ranges[key] ?? [:] }

    private var rangeActions: some View {
        Menu {
            Button("Load Default", systemImage: "square.grid.3x3") { choosing = true }
            Button("Load CSV", systemImage: "folder") { importing = true }
            Button("Save CSV", systemImage: "square.and.arrow.down") {
                let rows = weights.keys.sorted().map { "\($0),\(weights[$0]!)" }
                exportFile = RangeCSV(data: Data((["hand,weight"] + rows).joined(separator: "\n").utf8))
                exporting = true
            }
            .disabled(weights.isEmpty)
            Divider()
            Button("Clear", systemImage: "trash", role: .destructive) { confirming = true }
                .disabled(weights.isEmpty)
        } label: {
            Label("Range actions", systemImage: "chevron.down").labelStyle(.iconOnly)
        }
        .menuIndicator(.hidden)
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
    }

    private func grid(_ index: Int) -> some View {
        let owner = players[index]
        let range = game.setup.ranges[owner] ?? [:]
        let target = tutorial?.lesson.targetHand
        return Matrix(selected: hand, values: hands.map { [range.frequency($0)] }, moves: [], target: target) { cell in
            hand = cell
            let name = hands[cell]
            if let combos = suitedCombos[name], combos.contains(where: { range[$0] != nil }) { return }
            game.setup.ranges[owner, default: [:]].setFrequency(range.frequency(name) > 0 ? 0 : 1, for: name)
            if name == target { tutorial?.advance() }
        }
    }

    var body: some View {
        HStack {
            Picker("Ranges", selection: $player) {
                ForEach(0..<2) { i in Text(players[i].capitalized).tag(i) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 300)
            .tutorialTarget(tutorial?.lesson == .villain)
            if tutorial == nil { rangeActions }
        }
        Group {
            if tutorial != nil {
                grid(player)
            } else {
                TabView(selection: $player) {
                    ForEach(players.indices, id: \.self) { index in grid(index).tag(index) }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .aspectRatio(1, contentMode: .fit)
                .animation(.snappy, value: player)
            }
        }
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
