import Foundation
import BatteryKit

// Second-by-second readings for the popover.
//
// `battery` comes from a registry macOS refreshes about once a minute; the popover's watts,
// volts, amps and temperature come from the hardware sensors instead (see `LivePower`).
// Runs only while the popover (or its preview in the settings) is on screen, so it costs
// nothing the rest of the time.
extension AppModel {
    static let liveInterval: Duration = .seconds(1)
    /// App usage is compared over two of those steps: shorter spans are too jumpy to read.
    static let appUsageEveryTicks = 2
    static let appUsageRows = 8

    /// The popover settings page shows the popover as a live preview.
    func setPopoverPreviewVisible(_ visible: Bool) {
        guard !isPreview else { return }
        runtime.popoverPreviewVisible = visible
        updateLiveSampling()
    }

    func updateLiveSampling() {
        let rt = runtime
        let wanted = rt.popoverVisible || (rt.popoverPreviewVisible && rt.windowVisible)
        if wanted {
            guard rt.liveTask == nil else { return }
            rt.liveTask = Task { [weak self] in await self?.runLiveSampling() }
        } else if let task = rt.liveTask {
            task.cancel()
            rt.liveTask = nil
            // Never show old "live" numbers when the popover opens again.
            publish(nil)
            appUsage = []
        }
    }

    /// Shows a reading. Assigning an equal value would still count as a change, hence the checks.
    func publish(_ reading: LivePower?) {
        live = reading
        let temperature = reading?.temperatureC.map { ($0 * 10).rounded() / 10 }
        if temperature != liveTemperature { liveTemperature = temperature }
        let flow = reading?.batteryPowerW.map(BatteryFlow.init(watts:))
        if flow != liveFlow { liveFlow = flow }
    }

    /// What the app list measures has changed: start over with it.
    func restartLiveSampling() {
        guard let task = runtime.liveTask else { return }
        task.cancel()
        runtime.liveTask = nil
        appUsage = []
        updateLiveSampling()
    }

    /// Sampled on steps 0 (the baseline), 1 (so the list appears after a second), 3, 5…
    static func samplesAppUsage(onTick tick: Int) -> Bool {
        tick == 0 || tick % appUsageEveryTicks == 1
    }

    private func runLiveSampling() async {
        var kinds: AppUsageKinds = []
        if prefs.popoverAppColumns.showsCPU { kinds.insert(.cpu) }
        if prefs.popoverAppColumns.showsGPU { kinds.insert(.gpu) }
        let sampler = AppUsageSampler(kinds: kinds)
        var tick = 0
        while !Task.isCancelled {
            let reading = await Task.detached(priority: .userInitiated) { BatteryReader.livePower() }.value
            guard !Task.isCancelled else { return }
            if let reading, !reading.looksSame(as: live) { publish(reading) }

            if prefs.popoverShowApps, Self.samplesAppUsage(onTick: tick) {
                let apps = await sampler.sample(limit: Self.appUsageRows)
                guard !Task.isCancelled else { return }
                if let apps, apps != appUsage { appUsage = apps }
            }
            tick += 1
            try? await Task.sleep(for: Self.liveInterval, tolerance: .milliseconds(100))
        }
    }

    // MARK: Shown values: the live sensor, else the last snapshot

    var liveBatteryPowerW: Double { live?.batteryPowerW ?? battery.batteryPowerW }
    var liveTemperatureC: Double { liveTemperature ?? battery.temperatureC }
    var batteryFlow: BatteryFlow { liveFlow ?? BatteryFlow(watts: battery.batteryPowerW) }
    var liveAdapterPowerW: Double? { live?.adapterPowerW ?? battery.adapterPowerInW }
}

/// Which way power flows through the battery, as far as one decimal shows.
enum BatteryFlow {
    case charging, draining, idle

    init(watts: Double) {
        self = watts >= 0.05 ? .charging : (watts <= -0.05 ? .draining : .idle)
    }

    var title: String {
        switch self {
        case .charging: return "Charging"
        case .draining: return "Draining"
        case .idle: return "Idle"
        }
    }
}
