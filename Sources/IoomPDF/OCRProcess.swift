import Foundation

extension Process {
    /// Start a fresh OCR worker, drain its output or prepare the article on
    /// the calling thread, then join it without polling the caller's run loop.
    /// The closure is nonthrowing so an error cannot leave a running worker.
    func runOCRWorker<T>(whileRunning work: () -> T) throws -> T {
        let done = DispatchSemaphore(value: 0)
        terminationHandler = { _ in done.signal() }
        try run()
        let result = work()
        done.wait()
        return result
    }
}
