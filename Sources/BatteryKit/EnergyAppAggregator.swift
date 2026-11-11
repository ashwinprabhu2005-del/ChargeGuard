import Foundation

/// Turns raw `top` rows into the per-app energy list.
///
/// Processes whose executable lives inside an .app bundle are merged into that app (outermost
/// bundle), so "Claude Helper (Renderer)", XPC services and tools shipped inside Xcode.app count
/// towards their parent app — similar to how Activity Monitor groups its Energy tab. Other
/// processes are listed individually under their full executable name.
enum EnergyAppAggregator {

    static func aggregate(_ processes: [TopProcess], threshold: Double, limit: Int,
                          excludingPIDs excluded: Set<Int32>, inspector: ProcessInspecting) -> [EnergyApp] {
        guard limit > 0 else { return [] }

        var groups: [String: Group] = [:]
        for process in processes where process.pid > 0 && !excluded.contains(process.pid) {
            // pid 0 is kernel_task: not an app and nothing the user can act on.
            let path = inspector.executablePath(pid: process.pid)
            let bundle = path.flatMap(outermostAppBundle(containing:))
            let key = bundle ?? "pid:\(process.pid)"
            groups[key, default: Group(bundlePath: bundle)].members.append(Member(process: process, path: path))
        }

        let ranked = groups.values
            .filter { $0.totalPower >= threshold }
            .sorted { lhs, rhs in
                lhs.totalPower != rhs.totalPower ? lhs.totalPower > rhs.totalPower : lhs.sortName < rhs.sortName
            }
            .prefix(limit)

        return ranked.map { makeApp(from: $0, inspector: inspector) }
    }

    /// "/Applications/Claude.app/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper"
    /// → "/Applications/Claude.app". nil when the path is not inside an app bundle.
    static func outermostAppBundle(containing path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        var prefix = ""
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            prefix += "/" + component
            if component.count > 4, component.lowercased().hasSuffix(".app") { return prefix }
        }
        return nil
    }

    // MARK: - Private

    private struct Member {
        var process: TopProcess
        var path: String?
    }

    private struct Group {
        var bundlePath: String?
        var members: [Member] = []

        var totalPower: Double { members.reduce(0) { $0 + $1.process.power } }
        var busiest: Member? { members.max { $0.process.power < $1.process.power } }
        var sortName: String { bundlePath ?? busiest?.process.command ?? "" }
    }

    private static func makeApp(from group: Group, inspector: ProcessInspecting) -> EnergyApp {
        let impact = (group.totalPower * 10).rounded() / 10
        guard let busiest = group.busiest else {
            return EnergyApp(pid: 0, name: "", energyImpact: impact, bundlePath: group.bundlePath)
        }

        guard let bundle = group.bundlePath else {
            // Standalone process: top truncates names to 16 characters, the path has the full one.
            let name = busiest.path.map { ($0 as NSString).lastPathComponent } ?? busiest.process.command
            return EnergyApp(pid: busiest.process.pid, name: name, energyImpact: impact, bundlePath: nil)
        }

        let fallbackName = ((bundle as NSString).lastPathComponent as NSString).deletingPathExtension
        let name = inspector.displayName(ofBundle: bundle) ?? fallbackName

        // Report the app's main process so that "Quit" targets the app, not one of its helpers.
        var pid = busiest.process.pid
        if let mainExecutable = inspector.mainExecutablePath(ofBundle: bundle) {
            if let main = group.members.first(where: { $0.path == mainExecutable }) {
                pid = main.process.pid
            } else if let running = inspector.pid(runningExecutable: mainExecutable) {
                pid = running
            }
        }
        return EnergyApp(pid: pid, name: name, energyImpact: impact, bundlePath: bundle)
    }
}
