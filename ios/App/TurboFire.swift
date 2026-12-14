import SwiftUI
import UniformTypeIdentifiers

@main
struct TurboFire: App {
    var body: some Scene {
        WindowGroup { Interface() }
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

struct Interface: View {
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @State private var game = Game()
    @State private var selected = SectionID.solver
    @State private var player = 0
    @State private var hand = 0
    @State private var card: Int?
    @Namespace private var highlight

    func selector(_ tab: SectionID) -> some View {
        Button {
            selected = tab
        } label: {
            VStack(spacing: 3) {
                Image(systemName: tab.icon)
                    .font(.system(size: tab == .settings ? 22 : 17, weight: .medium))
                if tab != .settings {
                    Text(tab.rawValue).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.65)
                }
            }
            .foregroundStyle(tab == selected ? Color.accentColor : .primary)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background {
                if selected == tab {
                    Capsule().fill(.tint.opacity(0.13)).matchedGeometryEffect(id: "selection", in: highlight)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tab.rawValue)
        .accessibilityAddTraits(selected == tab ? .isSelected : [])
    }

    var navigation: some View {
        GlassEffectContainer(spacing: 6) {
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
            .overlay {
                GeometryReader { proxy in
                    Color.clear.contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { gesture in
                                let width = max(1, proxy.size.width - 66)
                                let x = gesture.location.x
                                let index = x >= width + 5 ? 3 : min(2, max(0, Int(x * 3 / width)))
                                selected = SectionID.allCases[index]
                            })
                }
                .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: 420)
        .animation(.snappy(duration: 0.22), value: selected)
        .sensoryFeedback(.selection, trigger: selected)
        .onChange(of: selected) { _, _ in
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }

    var body: some View {
        @Bindable var game = game
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()
            if game.ready {
                GeometryReader { page in
                    let center = (page.size.height + page.safeAreaInsets.bottom - page.safeAreaInsets.top) / 2
                    let solver = selected == .solver
                    let transition = solver && game.logo.transitioning
                    let showLogo = solver && game.logo.phase != .results
                    let centerBoard = solver && game.steps.isEmpty && card == nil && page.size.height > 360
                    let boardCenter = center + min(32, page.size.height * 0.04)
                    let inset = centerBoard ? max(12, boardCenter - (game.running ? 71 : 27)) : 12
                    let compact = page.size.height <= 360 || card != nil
                    let top = compact ? 14.0 : min(80, page.size.height * 0.1)
                    let side = compact ? 64 : min(240, page.size.width * 0.46, max(64, boardCenter - top - 88))
                    ScrollView {
                        VStack(spacing: 14) {
                            switch selected {
                            case .ranges: RangeEditor(game: game, player: $player, hand: $hand).disabled(game.busy)
                            case .actions: Inputs(setup: $game.setup, settings: false).disabled(game.busy)
                            case .settings: Inputs(setup: $game.setup, settings: true).disabled(game.busy)
                            case .solver: SolverScreen(game: game, card: $card)
                            }
                            if !game.error.isEmpty { Text(game.error).foregroundStyle(.red).font(.footnote) }
                        }
                        .frame(maxWidth: selected == .solver ? 850 : selected == .ranges ? 710 : 500)
                        .padding(.horizontal, 10)
                        .padding(.top, inset)
                        .padding(.bottom, 12)
                        .frame(maxWidth: .infinity)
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
                            if selected == .ranges {
                                WeightControl(game: game, player: player, hand: hand).disabled(game.busy)
                            }
                            if selected == .solver && game.running {
                                SolverStatus(game: game)
                            }
                            navigation
                        }
                        .padding(.horizontal, 10)
                        .padding(.bottom, 5)
                    }
                    .opacity(transition ? 0 : 1)
                    .allowsHitTesting(!transition)
                    .accessibilityHidden(transition)
                    .overlay {
                        if showLogo {
                            SolverLogo(motion: game.logo, side: side, top: top, reduced: reducedMotion)
                                .id(game.logo.phase)
                                .transition(.opacity)
                        }
                    }
                }
            } else { ProgressView() }
        }
        .task { await game.restore() }
        .task(id: game.logo) {
            let motion = game.logo
            guard motion.transitioning else { return }
            let end = motion.started + (reducedMotion ? 0.12 : motion.shatterTime + LogoMotion.flight)
            let delay = max(0, end - ProcessInfo.processInfo.systemUptime)
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard motion == game.logo else { return }
            withAnimation(.easeOut(duration: reducedMotion ? 0.15 : 0.38)) {
                game.logo = LogoMotion(motion.phase == .completing ? .results : .idle)
            }
        }
    }
}

struct Inputs: View {
    @Binding var setup: Setup
    let settings: Bool
    @FocusState private var editing: Bool

    func number(_ value: Binding<String>, whole: Bool = false) -> some View {
        TextField("–", text: value)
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
                Label("Settings", systemImage: "gearshape").font(.headline)
                LabeledContent("Target exploitability (% pot)") { number($setup.target) }
                Divider()
                LabeledContent("Rare action cutoff (%)") { number($setup.rareActionCutoff) }
                Divider()
                LabeledContent("Exploitability check interval (iterations)") { number($setup.exploitabilityCheckInterval, whole: true) }
            } else {
                Text("Bet sizes (% pot)").font(.headline)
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
            }
        }
        .font(.subheadline)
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
            Slider(value: weight, in: 0...1, step: 0.01).accessibilityLabel(name)
            Text(weight.wrappedValue, format: .percent.precision(.fractionLength(0...1)))
                .monospacedDigit().frame(minWidth: 48, alignment: .trailing)
        }
        .font(.subheadline.weight(.semibold))
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
        .glassEffect()
        .frame(maxWidth: 600)
    }
}

struct RangeEditor: View {
    let game: Game
    @Binding var player: Int
    @Binding var hand: Int
    @State private var importing = false
    @State private var exporting = false
    @State private var confirming = false
    @State private var choosing = false
    @State private var preset = 0
    var key: String { players[player] }
    var weights: Weights { game.setup.ranges[key] ?? [:] }

    var body: some View {
        HStack {
            Picker("Ranges", selection: $player) {
                ForEach(0..<2) { i in Text(players[i].capitalized).tag(i) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 300)
            Menu {
                Button("Load Default", systemImage: "square.grid.3x3") { preset = player; choosing = true }
                Button("Load CSV", systemImage: "folder") { importing = true }
                Button("Save CSV", systemImage: "square.and.arrow.down") { exporting = true }.disabled(weights.isEmpty)
                Button("Clear", systemImage: "trash", role: .destructive) { confirming = true }.disabled(weights.isEmpty)
            } label: {
                Image(systemName: "chevron.down").font(.body.weight(.semibold)).frame(width: 28, height: 32)
            }
            .buttonStyle(.glass)
            .accessibilityLabel("Range actions")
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
                game.error = ""
            } catch { game.error = error.localizedDescription }
        }
        .fileExporter(isPresented: $exporting, item: RangeCSV(data: Data((["hand,weight"] + weights.keys.sorted().map { "\($0),\(weights[$0]!)" }).joined(separator: "\n").utf8)), contentTypes: [.commaSeparatedText], defaultFilename: key) { result in
            if case .failure(let error) = result { game.error = error.localizedDescription }
        }
        .confirmationDialog("Clear \(key.capitalized) range?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Clear", role: .destructive) { game.setup.ranges[key] = [:] }
        }
        .sheet(isPresented: $choosing) {
            ScrollView {
                VStack(spacing: 14) {
                    Picker("Load Default", selection: $preset) {
                        ForEach(0..<2) { i in Text(players[i].capitalized).tag(i) }
                    }.pickerStyle(.segmented)
                    Matrix(selected: nil, values: hands.map { [presets[preset][$0] ?? 0] }, moves: []) { _ in }.disabled(true)
                    HStack {
                        Button("Cancel") { choosing = false }.buttonStyle(.glass)
                        Button("Load Default") { game.setup.ranges[key] = presets[preset]; choosing = false }.buttonStyle(.glassProminent)
                    }
                }.padding()
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}
