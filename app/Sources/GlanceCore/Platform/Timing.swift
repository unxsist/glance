import Dispatch
import Foundation
#if os(Windows)
import WinSDK
#endif

/// Seconds on a clock that only moves forward, for timing frames and links.
public enum Uptime {
    /// `ProcessInfo.systemUptime`, except on Windows: there it is the tick
    /// count, which moves in 15.6 ms steps, and the dispatch clock (the
    /// performance counter) is read instead.
    public static var seconds: Double {
        #if os(Windows)
        return Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
        #else
        return ProcessInfo.processInfo.systemUptime
        #endif
    }
}

extension DispatchQueue {
    /// `asyncAfter(deadline:execute:)`, kept to about a millisecond on
    /// every system. On Windows dispatch's timers fire on the 15.6 ms tick
    /// whatever resolution the process asks for, too coarse for a wall's
    /// few milliseconds of hold or a modelled serial line; there one thread
    /// waits on a high-resolution timer and hands the work to this queue.
    /// Work due at the same time runs in the order it was scheduled.
    public func preciseAsyncAfter(deadline: DispatchTime, execute work: @escaping @Sendable () -> Void) {
        #if os(Windows)
        PreciseTimers.shared.schedule(deadline.uptimeNanoseconds, on: self, work)
        #else
        asyncAfter(deadline: deadline, execute: work)
        #endif
    }
}

#if os(Windows)
private final class PreciseTimers: @unchecked Sendable {
    static let shared = PreciseTimers()

    private struct Item {
        let due: UInt64
        let queue: DispatchQueue
        let work: @Sendable () -> Void
    }

    private let lock = NSLock()
    /// Earliest first; an item goes after those due at the same time.
    private var items: [Item] = []
    private let timer: HANDLE?
    private let wake: HANDLE?

    private init() {
        // CREATE_WAITABLE_TIMER_HIGH_RESOLUTION (Windows 10 1803), else a
        // plain timer; TIMER_ALL_ACCESS.
        timer = CreateWaitableTimerExW(nil, nil, DWORD(0x2), DWORD(0x1F_0003))
            ?? CreateWaitableTimerExW(nil, nil, 0, DWORD(0x1F_0003))
        wake = CreateEventW(nil, false, false, nil)
        let thread = Thread { [unowned self] in self.run() }
        thread.name = "glance.precise-timers"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func schedule(_ due: UInt64, on queue: DispatchQueue, _ work: @escaping @Sendable () -> Void) {
        let first: Bool = lock.withLock {
            let index = items.firstIndex { $0.due > due } ?? items.count
            items.insert(Item(due: due, queue: queue, work: work), at: index)
            return index == 0
        }
        if first { SetEvent(wake) }
    }

    private func run() {
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            let (ready, next): ([Item], UInt64?) = lock.withLock {
                let count = items.prefix { $0.due <= now }.count
                let ready = Array(items.prefix(count))
                items.removeFirst(count)
                return (ready, items.first?.due)
            }
            for item in ready { item.queue.async(execute: item.work) }
            guard let next else {
                WaitForSingleObject(wake, INFINITE)
                continue
            }
            guard let timer else {
                // No timer at all: whole milliseconds of Sleep.
                Sleep(DWORD(max(1, (next - now) / 1_000_000)))
                continue
            }
            // Relative time in 100 ns units, negative.
            var due = LARGE_INTEGER()
            due.QuadPart = -LONGLONG(max(1, (next - now) / 100))
            guard SetWaitableTimer(timer, &due, 0, nil, nil, false) else {
                Sleep(1)
                continue
            }
            var handles: [HANDLE?] = [timer, wake]
            WaitForMultipleObjects(2, &handles, false, INFINITE)
        }
    }
}
#endif
