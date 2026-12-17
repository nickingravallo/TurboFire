import ActivityKit
import SwiftUI
import UIKit
import WidgetKit

@main
struct SolveWidget: Widget {
    private static let icon = UIImage(named: "TurboFire")?.preparingThumbnail(of: CGSize(width: 66, height: 66))

    private var logo: some View {
        Image(uiImage: Self.icon ?? UIImage())
            .resizable()
            .scaledToFit()
            .frame(width: 22, height: 22)
            .accessibilityLabel("TurboFire")
    }

    @ViewBuilder
    private func timer(_ context: ActivityViewContext<SolveActivity>, compact: Bool, minimal: Bool = false) -> some View {
        let now = Date()
        if context.state.phase == .completed {
            Image(systemName: "checkmark")
                .font(.helvetica(.headline, bold: true))
                .foregroundStyle(.green)
                .accessibilityLabel("Solve complete")
        } else if context.state.phase == .paused {
            Image(systemName: "pause.fill")
                .accessibilityLabel("Paused")
        } else if context.state.phase == .finishing {
            Text(compact ? "…" : "Finishing")
        } else if let end = context.state.deadline, end > now, !context.isStale {
            Text(timerInterval: now...end, countsDown: true)
                .monospacedDigit()
                .contentTransition(.identity)
                .transaction { $0.animation = nil }
                .multilineTextAlignment(.trailing)
                .minimumScaleFactor(0.65)
                .lineLimit(1)
                .frame(width: minimal ? 32 : compact ? 52 : 100)
                .accessibilityLabel("Time remaining")
        } else {
            Image(systemName: "progress.indicator")
                .font(.system(size: minimal ? 16 : 19, weight: .semibold))
                .foregroundStyle(AngularGradient(colors: [.white.opacity(0.15), .white], center: .center, angle: .degrees(22.5)))
                .rotationEffect(.degrees(Double(context.state.estimationStep ?? 0) * 360))
                .animation(.linear(duration: 1), value: context.state.estimationStep)
                .frame(width: 22, height: 22)
                .accessibilityLabel("Estimating time remaining")
        }
    }

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SolveActivity.self) { context in
            HStack {
                logo
                Text("TurboFire").font(.helvetica(.headline))
                Spacer()
                timer(context, compact: false)
            }
            .font(.helvetica(.subheadline))
            .padding()
            .widgetURL(SolveActivity.url)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack {
                        logo
                        Text("TurboFire").font(.helvetica(.headline))
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    timer(context, compact: false).font(.helvetica(.subheadline)).foregroundStyle(.white)
                }
            } compactLeading: {
                logo
            } compactTrailing: {
                timer(context, compact: true).font(.helvetica(.caption, bold: true)).foregroundStyle(.white)
            } minimal: {
                timer(context, compact: true, minimal: true).font(.helvetica(.caption2).monospacedDigit()).foregroundStyle(.white)
            }
            .widgetURL(SolveActivity.url)
        }
    }
}
