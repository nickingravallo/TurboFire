import BackgroundTasks
import Foundation
import OSLog

@MainActor
final class BackgroundSolve {
    private let identifier = (Bundle.main.bundleIdentifier ?? "com.turbofire.solver") + ".solve." + UUID().uuidString
    private var processing: BGContinuedProcessingTask?
    private var updates: Task<Void, Never>?
    private weak var game: Game?
    private var pending = false
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "TurboFire", category: "BackgroundSolve")

    func begin(_ game: Game) {
        self.game = game
        let scheduler = BGTaskScheduler.shared
        let registered = scheduler.register(forTaskWithIdentifier: identifier, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self, self.pending, let work = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.attach(work)
            }
        }
        guard registered else {
            Self.logger.error("Background solve registration unavailable")
            return
        }
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: "TurboFire", subtitle: game.statusLabel)
        request.strategy = .fail
        pending = true
        do {
            try scheduler.submit(request)
        } catch {
            pending = false
            Self.logger.error("Background solve unavailable: \(error.localizedDescription)")
        }
    }

    private func attach(_ work: BGContinuedProcessingTask) {
        pending = false
        processing = work
        work.expirationHandler = { [weak self] in
            Task { @MainActor in
                guard let self, self.processing != nil else { return }
                self.game?.clear()
                self.end(success: false)
            }
        }
        work.progress.totalUnitCount = 100_000_000
        refresh()
        updates = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                self?.refresh()
            }
        }
    }

    private func refresh() {
        guard let work = processing, let game else { return }
        let progress = work.progress
        let units = Int64(game.solveFraction * Double(progress.totalUnitCount))
        progress.completedUnitCount = max(progress.completedUnitCount, min(progress.totalUnitCount - 1, units))
        let subtitle = game.statusLabel
        if subtitle != work.subtitle { work.updateTitle("TurboFire", subtitle: subtitle) }
    }

    func end(success: Bool) {
        updates?.cancel()
        updates = nil
        if pending {
            pending = false
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        }
        guard let work = processing else { return }
        processing = nil
        work.expirationHandler = nil
        if success { work.progress.completedUnitCount = work.progress.totalUnitCount }
        work.setTaskCompleted(success: success)
    }
}
