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
    @Published private(set) var notice: String?
    @Published private(set) var problem: String?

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
                history = try? await service.load()
            }
            endOperation()
        }
    }

    func perform(_ action: MeasurementAction) {
        guard !busy, let previous = history else { return }
        busy = true
        notice = nil
        problem = nil
        switch action {
        case .begin, .finish: current = nil
        case .abandon: break
        }
        Task {
            do {
                let saved = try await service.apply(action, to: previous)
                history = saved
                switch action {
                case .begin:
                    current = saved.pending?.before
                case .finish(let start):
                    if let record = saved.records.first {
                        current = record.after
                        notice = "已保存\(start.source.title)记录。可用空间变化约 \(SpaceFormat.change(record.change))。"
                    }
                case .abandon:
                    notice = "已放弃本次测量，未新增记录。"
                }
            } catch MeasurementService.Failure.unavailable {
                problem = "无法读取本机容量，请重试。"
            } catch MeasurementService.Failure.saveFailed {
                problem = "上次操作未保存。请检查设备空间，载入历史后再试。"
                history = nil
            } catch SpaceHistory.Failure.invalidTime {
                problem = "采样时间顺序异常，请检查设备时间后重试。"
            } catch SpaceHistory.Failure.capacityChanged {
                problem = "两次总容量不同，无法比较。请重试或放弃本次测量。"
            } catch {
                problem = "本次测量状态已改变，未保存。请重新载入。"
                history = nil
            }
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
