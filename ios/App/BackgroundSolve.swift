#if targetEnvironment(macCatalyst)
import Foundation

@MainActor
final class BackgroundSolve {
    private var activity: NSObjectProtocol?

    func begin(_ game: Game) {
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Solving")
    }

    func end(completed: Bool = false) {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    static func dismissPreviousActivities() async {}
    func refresh() {}
    func requestProcessing() {}
    func releaseProcessing() {}
}
#else
import ActivityKit
import Foundation
import OSLog
import UIKit

@MainActor
final class BackgroundSolve {
    private let started = ProcessInfo.processInfo.systemUptime
    private var activity: Activity<SolveActivity>?
    private var processing: UIBackgroundTaskIdentifier = .invalid
    private var updates: Task<Void, Never>?
    private weak var game: Game?
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "TurboFire", category: "BackgroundSolve")

    static func dismissPreviousActivities() async {
        for activity in Activity<SolveActivity>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    private func content(_ game: Game) -> ActivityContent<SolveActivity.ContentState> {
        let phase: SolveActivity.ContentState.Phase = game.finishing ? .finishing : game.paused ? .paused : .solving
        let deadline = game.solveDeadline
        let estimating = phase == .solving && deadline == nil && processing != .invalid
        let step = estimating ? Int(ProcessInfo.processInfo.systemUptime - started) : nil
        let state = SolveActivity.ContentState(phase: phase, deadline: deadline, estimationStep: step)
        return ActivityContent(state: state, staleDate: state.deadline, relevanceScore: 100)
    }

    func refresh() {
        guard let activity else { return }
        let previous = updates
        previous?.cancel()
        updates = Task { [weak self] in
            await previous?.value
            while !Task.isCancelled, let self, let game = self.game {
                let next = self.content(game)
                if next.state.shouldReplace(activity.content.state) {
                    await activity.update(next)
                }
                guard next.state.phase == .solving else { return }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    func begin(_ game: Game) {
        self.game = game
        if ActivityAuthorizationInfo().areActivitiesEnabled {
            do {
                activity = try Activity.request(attributes: SolveActivity(), content: content(game))
                refresh()
            } catch {
                Self.logger.error("Solve activity unavailable: \(error.localizedDescription)")
            }
        }
        if UIApplication.shared.applicationState != .active { requestProcessing() }
    }

    func requestProcessing() {
        guard processing == .invalid, let game, game.running, !game.paused || game.finishing else { return }
        processing = UIApplication.shared.beginBackgroundTask(withName: "TurboFire") { [weak self] in
            guard let self, self.processing != .invalid else { return }
            self.game?.suspendSolve()
            self.releaseProcessing()
        }
        if processing == .invalid { game.suspendSolve() }
    }

    func releaseProcessing() {
        guard processing != .invalid else { return }
        UIApplication.shared.endBackgroundTask(processing)
        processing = .invalid
    }

    func end(completed: Bool = false) {
        game = nil
        let previous = updates
        previous?.cancel()
        updates = nil
        guard let activity else {
            releaseProcessing()
            return
        }
        if completed {
            updates = Task {
                await previous?.value
                if !Task.isCancelled {
                    await activity.update(ActivityContent(state: .completed, staleDate: nil, relevanceScore: 100))
                }
                releaseProcessing()
            }
        } else {
            self.activity = nil
            Task {
                await previous?.value
                await activity.end(nil, dismissalPolicy: .immediate)
                releaseProcessing()
            }
        }
    }
}
#endif
