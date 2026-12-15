import SwiftUI
import UniformTypeIdentifiers

@main
struct TurboFire: App {
    var body: some Scene {
        WindowGroup { Interface().defersSystemGestures(on: .bottom) }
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
                    Text(tab.rawValue).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.65)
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
                            case .actions: Inputs(setup: $game.setup, settings: false, locked: game.busy)
                            case .settings:
                                Inputs(setup: $game.setup, settings: true, locked: game.busy)
                                Button("Reset to Defaults", role: .destructive) { confirmingReset = true }
                                    .font(.subheadline)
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
                            if let error = game.error, error.section == selected { Text(error.localizedDescription).foregroundStyle(.red).font(.footnote) }
                        }
                        .frame(maxWidth: selected == .solver ? 850 : selected == .ranges ? 710 : 500)
                        .padding(.horizontal, 10)
                        .padding(.top, inset)
                        .padding(.bottom, 12)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: solver && card != nil ? viewportHeight : nil)
                        .background {
                            if solver && card != nil {
                                Color.clear.contentShape(Rectangle()).onTapGesture { card = nil }
                            }
                        }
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
                                .contentShape(Rectangle())
                                .onTapGesture { card = nil }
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
                    .animation(transition ? nil : .easeOut(duration: reducedMotion ? 0.15 : 0.38)) { content in
                        content.opacity(transition ? 0 : 1)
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
            } else { ProgressView() }
        }
        .onChange(of: game.error?.id) { _, _ in
            if let error = game.error { selected = error.section }
        }
        .task { await game.restore() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            game.requestBackgroundProcessing()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { game.returnToApp() }
        }
        .onOpenURL { url in
            if url == SolveActivity.url {
                selected = .solver
                game.dismissCompletedSolve()
            }
        }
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
                    .font(.subheadline)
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
                Label("Settings", systemImage: "gearshape").font(.headline)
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
                Divider()
                Text("Pot Settings").font(.headline)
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
                .font(.subheadline.weight(.semibold))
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
            let font = Font.system(size: min(15, side * 0.37), weight: .medium)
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

struct RangeEditor: View {
    let game: Game
    @Binding var player: Int
    @Binding var hand: Int
    @State private var importing = false
    @State private var exporting = false
    @State private var exportFile: RangeCSV?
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
            RangeActions(empty: weights.isEmpty) {
                preset = player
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
            ScrollView {
                VStack(spacing: 14) {
                    Picker("Load Default", selection: $preset) {
                        ForEach(0..<2) { i in Text(players[i].capitalized).tag(i) }
                    }.pickerStyle(.segmented)
                    RangePreview(weights: game.presets[preset].preview)
                    HStack {
                        Button("Cancel") { choosing = false }.buttonStyle(.glass)
                        Button("Load Default") { game.setup.ranges[key] = game.presets[preset].weights; choosing = false }.buttonStyle(.glassProminent)
                    }
                }.padding()
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}
