import Foundation
import SwiftUI

extension Font {
    static func helvetica(_ style: TextStyle, bold: Bool = false) -> Font {
        let size: CGFloat
        switch style {
        case .caption2: size = 11
        case .caption: size = 12
        case .footnote: size = 13
        case .subheadline: size = 15
        default: size = 17
        }
        return .custom(bold ? "Helvetica-Bold" : "Helvetica", size: size, relativeTo: style)
    }
}

#if !targetEnvironment(macCatalyst)
import ActivityKit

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
#endif
