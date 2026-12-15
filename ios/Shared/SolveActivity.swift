import ActivityKit
import Foundation

struct SolveActivity: ActivityAttributes {
    static let url = URL(string: "turbofire://solve")!

    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable {
            case solving, paused, finishing, completed
        }

        let phase: Phase
        let deadline: Date?
        var estimationStep: Int?

        static let completed = Self(phase: .completed, deadline: nil)

        func shouldReplace(_ previous: Self, now: Date = Date()) -> Bool {
            guard phase == previous.phase, estimationStep == previous.estimationStep else { return true }
            guard let deadline, let old = previous.deadline else { return deadline != previous.deadline }
            return old <= now || abs(deadline.timeIntervalSince(old)) >= 1
        }
    }
}
