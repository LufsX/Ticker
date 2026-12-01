import Foundation

/// The one and only periodic timer in the process.
///
/// Everything else (providers, UI refresh, port scanning) is driven from here as
/// a *stage*: a stage declares its period in base ticks and a closure. There is
/// no other DispatchSourceTimer anywhere in Ticker, by design.
final class Sampler {
    static let shared = Sampler()

    /// Default base tick, in seconds.
    static let baseInterval: Double = 1.0

    private let queue = DispatchQueue(label: "com.ticker.sampler", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var running = false
    private var tickCount: UInt64 = 0
    private var stages: [Stage] = []
    private var stageScratch: [Int] = []

    struct Stage {
        let name: String
        /// Period expressed in base ticks.
        var period: UInt64
        var nextTick: UInt64
        let run: () -> Void
    }

    // MARK: - Public callbacks (set from the main thread before start())

    var onCPU: ((CPULoad) -> Void)?

    private init() {}

    // MARK: - Stage registration

    /// Registers a stage. Must be called before `start()`; stages run on the
    /// sampler queue.
    func addStage(_ name: String, period: UInt64, _ run: @escaping () -> Void) {
        precondition(!running, "stages must be registered before start()")
        stages.append(Stage(name: name, period: max(period, 1), nextTick: 1, run: run))
        stageScratch = []
    }

    // MARK: - Lifecycle

    func start() {
        queue.async { [self] in
            guard !running else { return }
            running = true
            let t = DispatchSource.makeTimerSource(flags: [.strict], queue: queue)
            t.schedule(deadline: .now() + Self.baseInterval,
                       repeating: Self.baseInterval,
                       leeway: .milliseconds(100))
            t.setEventHandler { [weak self] in self?.fire() }
            timer = t
            t.resume()
        }
    }

    func stop() {
        queue.async { [self] in
            running = false
            timer?.setEventHandler {}
            timer?.cancel()
            timer = nil
        }
    }

    /// Changes the base tick (adaptive downclocking). Stages keep their period in
    /// ticks, so a 2s base halves the effective rate of a 1-tick stage.
    func setBaseInterval(_ interval: Double) {
        let clamped = min(max(interval, 0.25), 60)
        queue.async { [self] in
            guard running, let t = timer else { return }
            t.schedule(deadline: .now() + clamped, repeating: clamped, leeway: .milliseconds(100))
        }
    }

    // MARK: - Tick

    private func fire() {
        tickCount &+= 1
        let now = tickCount
        let count = stages.count
        var i = 0
        while i < count {
            if stages[i].nextTick <= now {
                stages[i].nextTick = now + stages[i].period
                stages[i].run()
            }
            i += 1
        }
    }
}
