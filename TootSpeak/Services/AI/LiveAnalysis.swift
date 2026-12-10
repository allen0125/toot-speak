import Foundation
import Observation

/// One analysis as it runs, for the live view: the reply being written (the on-device model
/// streams it; cloud replies arrive whole) and an estimate of when the analysis will be done.
@MainActor
@Observable
final class LiveAnalysis {
    let startedAt = Date()
    /// 0 = overview, n = the n-th notes request
    private(set) var step = 0
    /// Lines the current notes request covers
    private(set) var lineIDs: [String] = []
    /// Counts request starts, so views can tell a restarted reply from the one before
    private(set) var attempt = 0
    private(set) var reply = JSONFieldStream()
    /// Whether any reply text has arrived
    private(set) var isStreaming = false
    private(set) var done = 0
    private(set) var total = 1
    /// Lines of the current notes request already written
    private(set) var linesWritten = 0
    /// When the analysis should finish, judged from the pace so far (nil until the overview is done)
    private(set) var estimatedEnd: Date?

    func apply(_ event: LessonAnalyzer.LiveEvent) {
        switch event {
        case let .started(step, lineIDs):
            self.step = step
            self.lineIDs = lineIDs
            attempt += 1
            reply = JSONFieldStream()
            setLinesWritten(0)
        case let .text(step, text):
            guard step == self.step else { return }
            reply.feed(text)
            if !isStreaming { isStreaming = true }
            // A line is written once the next one has begun
            setLinesWritten(max(0, reply.fields.lazy.filter { $0.key == "id" }.count - 1))
        }
    }

    func setProgress(done: Int, total: Int) {
        self.done = done
        self.total = max(1, total)
        updateEstimate()
    }

    /// Share of the work done (0…1): finished requests plus the lines written in the current one
    var fraction: Double {
        var partial = 0.0
        if step > 0, step == done, !lineIDs.isEmpty {
            partial = min(0.95, Double(linesWritten) / Double(lineIDs.count))
        }
        return min(1, (Double(done) + partial) / Double(total))
    }

    private func setLinesWritten(_ count: Int) {
        guard count != linesWritten else { return }
        linesWritten = count
        updateEstimate()
    }

    private func updateEstimate() {
        let f = fraction
        guard done >= 1, f > 0, f < 1 else {
            estimatedEnd = nil
            return
        }
        estimatedEnd = startedAt.addingTimeInterval(Date().timeIntervalSince(startedAt) / f)
    }
}
