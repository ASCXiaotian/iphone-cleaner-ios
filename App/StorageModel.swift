import CleanerCore
import Foundation
import SwiftUI

struct DataVolume: SpaceSampling {
    func read() throws -> SpaceSnapshot {
        var home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        home.removeAllCachedResourceValues()
        let values = try home.resourceValues(forKeys: [
            .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey
        ])
        guard let total = values.volumeTotalCapacity,
              let available = values.volumeAvailableCapacityForImportantUsage,
              let sample = SpaceSnapshot(totalBytes: Int64(total), availableBytes: available)
        else { throw SpaceHistory.Failure.invalidSample }
        return sample
    }
}

@MainActor
final class StorageModel: ObservableObject {
    @Published private(set) var current: SpaceSnapshot?
    @Published private(set) var history: SpaceHistory?
    @Published private(set) var busy = false
    @Published private(set) var feedback: MeasurementFeedback?
    @Published private(set) var historyIssue: HistoryProblem?
    @Published private(set) var recovered = false

    private let service = MeasurementService(meter: DataVolume())
    private var refreshRequested = false

    func refresh() {
        guard !busy else {
            refreshRequested = true
            return
        }
        busy = true
        current = nil
        Task {
            current = try? await service.read()
            if history == nil {
                do {
                    history = try await service.load()
                    historyIssue = nil
                } catch {
                    historyIssue = error as? HistoryProblem ?? .unreadable
                }
            }
            endOperation()
        }
    }

    func recover(_ issue: HistoryProblem) {
        guard !busy, history == nil, historyIssue == issue else { return }
        busy = true
        feedback = nil
        Task {
            defer { endOperation() }
            do {
                switch issue {
                case .corrupt(let token):
                    history = try await service.recover(confirmed: token)
                case .needsInitialization:
                    history = try await service.retryInitialization()
                default:
                    return
                }
                historyIssue = nil
                recovered = true
            } catch {
                historyIssue = error as? HistoryProblem ?? .unreadable
            }
        }
    }

    func perform(_ action: MeasurementAction) {
        guard !busy, let previous = history else { return }
        busy = true
        feedback = nil
        recovered = false
        let last = current
        current = nil
        Task {
            let update = await service.perform(action, to: previous, current: last)
            current = update.current
            history = update.history
            feedback = update.feedback
            endOperation()
        }
    }

    private func endOperation() {
        busy = false
        if refreshRequested {
            refreshRequested = false
            refresh()
        }
    }
}
