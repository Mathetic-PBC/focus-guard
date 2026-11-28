import Foundation
import FocusGuardCore

/// Placeholder until the classifier core lands.
@MainActor
final class AdultJudge: ObservableObject {
    @Published private(set) var problem: String?
    func start() {}
    func tick(locked: Bool, settings: ClassifierSettings, now: Date) {}
    func reasonToBlock(_ address: String, settings: ClassifierSettings, locked: String) -> String? { nil }
}
