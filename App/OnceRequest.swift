import Foundation

/// PhotoKit 允许在返回请求 ID 之前回调。取消、超时和最终结果只能有一个获胜。
final class OnceRequest<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var aborted = false
    private var waiting: CheckedContinuation<Value?, Never>?
    private var cancelRequest: (() -> Void)?

    func run(timeout: TimeInterval = 15,
             _ start: (@escaping (Value?) -> Void) -> () -> Void) async -> Value? {
        await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                lock.lock()
                guard !finished else {
                    lock.unlock()
                    continuation.resume(returning: nil)
                    return
                }
                waiting = continuation
                lock.unlock()
                let cancel = start { [weak self] value in self?.finish(value, abort: false) }
                lock.lock()
                let cancelNow = aborted
                if !finished { cancelRequest = cancel }
                lock.unlock()
                if cancelNow { cancel() }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                    self?.finish(nil, abort: true)
                }
            }
        }, onCancel: { self.finish(nil, abort: true) })
    }

    private func finish(_ value: Value?, abort: Bool) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        aborted = abort
        let continuation = waiting
        waiting = nil
        let cancel = cancelRequest
        cancelRequest = nil
        lock.unlock()
        if abort { cancel?() }
        continuation?.resume(returning: value)
    }
}
