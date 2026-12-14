import SwiftUI
import WebKit
import UniformTypeIdentifiers

@main
struct TurboFire: App {
    var body: some Scene {
        WindowGroup {
            Interface()
                .preferredColorScheme(.light)
        }
    }
}

struct RangeCSV: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { (value: RangeCSV) in
            value.data
        }
    }
}

struct Interface: View {
    @State private var exportedRange: RangeCSV?
    @State private var filename = ""
    @State private var exporting = false
    @State private var selected = "Solver"

    func selector(_ title: String) -> some View {
        Button {
            withAnimation(.snappy) { selected = title }
        } label: {
            Text(title)
                .font(.subheadline.weight(selected == title ? .semibold : .regular))
                .lineLimit(1)
                .minimumScaleFactor(0.68)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(.black.opacity(selected == title ? 0.1 : 0), in: Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected == title ? .isSelected : [])
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color(red: 211/255, green: 219/255, blue: 210/255).ignoresSafeArea()
            Workspace(selected: selected) { player, csv in
                filename = player
                exportedRange = RangeCSV(data: Data(csv.utf8))
                exporting = true
            }
            .fileExporter(isPresented: $exporting, item: exportedRange, contentTypes: [.commaSeparatedText], defaultFilename: filename) { _ in }
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 10) {
                    HStack(spacing: 0) {
                        selector("Ranges")
                        selector("Actions")
                        selector("Solver")
                    }
                    .padding(4)
                    .glassEffect(.regular.interactive())
                    selector("Settings")
                        .frame(width: 76)
                        .padding(4)
                        .glassEffect(.regular.interactive())
                }
            }
            .frame(maxWidth: 430)
            .padding(.horizontal, 8)
            .padding(.bottom, 6)
        }
    }
}

struct Workspace: UIViewRepresentable {
    let selected: String

    let save: (String, String) -> Void

    class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let save: (String, String) -> Void

        init(save: @escaping (String, String) -> Void) {
            self.save = save
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: String],
                  let player = body["player"], let csv = body["csv"] else { return }
            save(player, csv)
        }

        var selected = "Solver"

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            show(webView)
        }

        func show(_ view: WKWebView) {
            view.callAsyncJavaScript("window.selectSection(section)", arguments: ["section": selected], in: nil, in: .page, completionHandler: nil)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            webView.reload()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(save: save) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.addScriptMessageHandler(Engine(), contentWorld: .page, name: "solver")
        config.userContentController.add(context.coordinator, name: "saveRange")
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.scrollView.keyboardDismissMode = .interactive
        view.isOpaque = false
        let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "site")!
        view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        guard selected != context.coordinator.selected else { return }
        context.coordinator.selected = selected
        if !view.isLoading { context.coordinator.show(view) }
    }
}
