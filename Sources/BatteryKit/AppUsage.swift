import Foundation

/// One app (or background process) and how much of the processor and GPU it is using now.
public struct AppUsage: Identifiable, Equatable, Sendable {
    /// The .app bundle, or the executable for processes outside a bundle.
    public var id: String
    public var name: String
    /// Share of one processor core, like Activity Monitor's % CPU (can exceed 100).
    public var cpuPercent: Double
    /// Share of the time the GPU spent working for this app, like Activity Monitor's % GPU.
    public var gpuPercent: Double
    /// Path to the .app bundle when there is one (for the icon).
    public var bundlePath: String?

    public init(id: String, name: String, cpuPercent: Double = 0, gpuPercent: Double = 0, bundlePath: String?) {
        self.id = id
        self.name = name
        self.cpuPercent = cpuPercent
        self.gpuPercent = gpuPercent
        self.bundlePath = bundlePath
    }
}

/// What to measure. Only what is asked for costs anything.
public struct AppUsageKinds: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let cpu = AppUsageKinds(rawValue: 1)
    public static let gpu = AppUsageKinds(rawValue: 2)
}

/// Measures per-app CPU and GPU use between successive calls.
public actor AppUsageSampler {
    private struct Reading {
        var time: ContinuousClock.Instant
        var cpu: [Int32: ProcessCPUTimes.Entry]?
        var gpu: [UInt64: ProcessGPUTimes.Entry]?
    }

    private let kinds: AppUsageKinds
    private var cpuTimes = ProcessCPUTimes()
    private var gpuTimes = ProcessGPUTimes()
    private var previous: Reading?
    /// Executable path → app, and app bundle → name: both looked up once.
    private var bundles: [String: String?] = [:]
    private var names: [String: String] = [:]

    public init(kinds: AppUsageKinds) { self.kinds = kinds }

    /// The busiest apps since the previous call, busiest first. nil on the first call (nothing
    /// to compare with yet) or when nothing could be read.
    public func sample(limit: Int) async -> [AppUsage]? {
        // The readers travel to the background queue and back; nothing else uses them meanwhile
        // (the app awaits each sample before it asks for the next).
        let kinds = self.kinds, readers = (cpuTimes, gpuTimes)
        let (reading, cpuReader, gpuReader) = await withCheckedContinuation { continuation in
            // Off the cooperative pool (waiting for `ps` blocks) and on the efficiency cores.
            DispatchQueue.global(qos: .utility).async {
                var (cpu, gpu) = readers
                let reading = Reading(time: .now, cpu: kinds.contains(.cpu) ? cpu.read() : nil,
                                      gpu: kinds.contains(.gpu) ? gpu.read() : nil)
                continuation.resume(returning: (reading, cpu, gpu))
            }
        }
        (cpuTimes, gpuTimes) = (cpuReader, gpuReader)
        guard reading.cpu != nil || reading.gpu != nil else { return nil }
        defer { previous = reading }
        guard let previous else { return nil }
        let elapsed = (reading.time - previous.time) / .seconds(1)
        var cpu: [Int32: Double] = [:], gpu: [Int32: Double] = [:]
        if let old = previous.cpu, let new = reading.cpu { cpu = ProcessCPUTimes.used(from: old, to: new) }
        if let old = previous.gpu, let new = reading.gpu { gpu = ProcessGPUTimes.used(from: old, to: new) }

        let inspector = SystemProcessInspector()
        return Self.usage(cpu: cpu, gpu: gpu, elapsed: elapsed, limit: limit,
                          path: { inspector.executablePath(pid: $0) },
                          bundle: { bundle(ofExecutable: $0) },
                          bundleName: { name(ofBundle: $0, inspector: inspector) })
    }

    private func bundle(ofExecutable path: String) -> String? {
        if let known = bundles[path] { return known }
        let bundle = EnergyAppAggregator.outermostAppBundle(containing: path)
        bundles[path] = .some(bundle)
        return bundle
    }

    private func name(ofBundle bundle: String, inspector: SystemProcessInspector) -> String {
        if let known = names[bundle] { return known }
        let name = inspector.displayName(ofBundle: bundle)
            ?? ((bundle as NSString).lastPathComponent as NSString).deletingPathExtension
        names[bundle] = name
        return name
    }

    /// Adds up seconds of work per app and ranks the apps. An app's helper processes count
    /// towards it; apps that would show as 0.0% are left out.
    static func usage(cpu: [Int32: Double], gpu: [Int32: Double], elapsed: Double, limit: Int,
                      path: (Int32) -> String?, bundle: (String) -> String?,
                      bundleName: (String) -> String) -> [AppUsage] {
        guard elapsed > 0.1, limit > 0 else { return [] }
        struct Total { var cpu = 0.0, gpu = 0.0, bundle: String? }
        var totals: [String: Total] = [:]
        for pid in Set(cpu.keys).union(gpu.keys) {
            guard let path = path(pid), !path.isEmpty else { continue } // it has just quit
            let app = bundle(path)
            totals[app ?? path, default: Total(bundle: app)].cpu += cpu[pid] ?? 0
            totals[app ?? path]?.gpu += gpu[pid] ?? 0
        }
        func percent(_ seconds: Double) -> Double { (seconds / elapsed * 1000).rounded() / 10 }
        return totals
            .map { (key: $0.key, cpu: percent($0.value.cpu), gpu: percent($0.value.gpu), bundle: $0.value.bundle) }
            .filter { $0.cpu > 0 || $0.gpu > 0 }
            .sorted { a, b in
                let (x, y) = (a.cpu + a.gpu, b.cpu + b.gpu)
                return x != y ? x > y : a.key < b.key
            }
            .prefix(limit)
            .map { AppUsage(id: $0.key, name: $0.bundle.map(bundleName) ?? ($0.key as NSString).lastPathComponent,
                            cpuPercent: $0.cpu, gpuPercent: $0.gpu, bundlePath: $0.bundle) }
    }
}
