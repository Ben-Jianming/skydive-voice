import Darwin
import Foundation

/// Respond to process notifications immediately. macOS may report sustained
/// system pressure without notifying this particular app, so check again while
/// holding an idle model. Never change VM limits or generate memory pressure.
@MainActor
final class MemoryPressureMonitor {
    var changed: ((Bool) -> Void)?
    let read: () -> Bool?
    private let interval: Duration
    private var source: DispatchSourceMemoryPressure?
    private var watch: Task<Void, Never>?

    init() {
        interval = .seconds(5)
        read = {
            var level: Int32 = 0
            var size = MemoryLayout.size(ofValue: level)
            guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0,
                  size == MemoryLayout.size(ofValue: level), [1, 2, 4].contains(level)
            else { return nil }
            return level != 1
        }
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.normal, .warning, .critical], queue: .main)
        self.source = source
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let flags = self.source?.data else { return }
                self.changed?(!flags.intersection([.warning, .critical]).isEmpty)
            }
        }
        source.activate()
    }

    #if MOCK_TESTS
    init(interval: Duration, read: @escaping () -> Bool?) {
        self.interval = interval
        self.read = read
    }
    #endif

    func observe(_ state: SerenaState) {
        watch?.cancel()
        watch = nil
        guard state == .ready || state == .constrained else { return }
        watch = Task { [weak self, interval] in
            var warnings = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval) } catch { return }
                guard let self, !Task.isCancelled, let elevated = self.read() else { return }
                if state == .constrained {
                    if !elevated { self.changed?(false); return }
                } else {
                    // A short allocation spike during synthesis should not
                    // immediately evict the weights needed for the next reply.
                    warnings = elevated ? warnings + 1 : 0
                    if warnings >= 2 { self.changed?(true); return }
                }
            }
        }
    }
}
