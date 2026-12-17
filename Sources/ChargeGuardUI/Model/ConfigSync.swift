import Foundation
import ChargeGuardShared

// Field-level bookkeeping for config edits that the helper has not confirmed yet.
//
// The helper only accepts whole `ChargeConfig` values (setConfig). If the app sent its whole
// local copy after an outage, every field the user never touched would be overwritten with
// whatever the app happened to hold (often the defaults). So the app remembers WHICH fields
// the user changed and, before sending, copies only those onto the helper's latest config.

/// Compares and copies individual `ChargeConfig` fields by their coding key.
enum ConfigFields {
    struct Field {
        let key: String
        let isEqual: (ChargeConfig, ChargeConfig) -> Bool
        let copy: (ChargeConfig, inout ChargeConfig) -> Void

        init<Value: Equatable>(_ key: String, _ keyPath: WritableKeyPath<ChargeConfig, Value>) {
            self.key = key
            isEqual = { $0[keyPath: keyPath] == $1[keyPath: keyPath] }
            copy = { source, target in target[keyPath: keyPath] = source[keyPath: keyPath] }
        }
    }

    /// Every field, keyed by its JSON coding key. `ui-snapshots --selftest` fails when
    /// `ChargeConfig` gains a field that is missing here; until then such fields are still
    /// handled through their JSON representation (see `untypedKeys`).
    static let typed: [Field] = [
        Field("controlEnabled", \.controlEnabled),
        Field("chargeLimit", \.chargeLimit),
        Field("useHardwarePercentage", \.useHardwarePercentage),
        Field("automaticDischarge", \.automaticDischarge),
        Field("sailingMode", \.sailingMode),
        Field("sailingRange", \.sailingRange),
        Field("heatProtection", \.heatProtection),
        Field("maxTemperatureC", \.maxTemperatureC),
        Field("sleepBehavior", \.sleepBehavior),
        Field("preventSleepDuringDischarge", \.preventSleepDuringDischarge),
        Field("preventSleepDuringCalibration", \.preventSleepDuringCalibration),
        Field("preventSleepDuringTopUp", \.preventSleepDuringTopUp),
        Field("ledMode", \.ledMode),
        Field("ledIndicateChargeLimit", \.ledIndicateChargeLimit),
        Field("ledBlinkDuringDischarge", \.ledBlinkDuringDischarge),
        Field("ledOffWhileSleeping", \.ledOffWhileSleeping),
        Field("lowPowerMode", \.lowPowerMode),
        Field("lowPowerThreshold", \.lowPowerThreshold),
        Field("schedules", \.schedules),
        Field("historyEnabled", \.historyEnabled),
        Field("bypassMode", \.bypassMode),
        Field("skipMacOSFullCharges", \.skipMacOSFullCharges),
    ]

    private static let typedByKey: [String: Field] = Dictionary(uniqueKeysWithValues: typed.map { ($0.key, $0) })

    /// Coding keys of `ChargeConfig` (from its JSON form).
    static var allKeys: Set<String> { Set(jsonObject(ChargeConfig()).keys) }

    /// Keys present in `ChargeConfig`'s JSON but missing from `typed`.
    static var untypedKeys: Set<String> { allKeys.subtracting(typedByKey.keys) }

    static func isEqual(_ key: String, _ a: ChargeConfig, _ b: ChargeConfig) -> Bool {
        if let field = typedByKey[key] { return field.isEqual(a, b) }
        let ja = jsonObject(a)[key], jb = jsonObject(b)[key]
        return fragment(ja) == fragment(jb)
    }

    /// Keys whose values differ between `a` and `b`.
    static func changedKeys(from a: ChargeConfig, to b: ChargeConfig) -> Set<String> {
        var keys = Set(typed.filter { !$0.isEqual(a, b) }.map(\.key))
        if keys.isEmpty && a != b {
            // A field this file does not know yet: fall back to comparing JSON.
            keys = Set(untypedKeys.filter { !isEqual($0, a, b) })
        }
        return keys
    }

    /// `target` with the `keys` fields taken from `source`.
    static func copy(_ keys: Set<String>, from source: ChargeConfig, into target: ChargeConfig) -> ChargeConfig {
        var result = target
        var untyped: Set<String> = []
        for key in keys {
            if let field = typedByKey[key] { field.copy(source, &result) } else { untyped.insert(key) }
        }
        guard !untyped.isEmpty else { return result }
        var object = jsonObject(result)
        let sourceObject = jsonObject(source)
        for key in untyped { object[key] = sourceObject[key] }
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let decoded = try? JSONDecoder().decode(ChargeConfig.self, from: data) else { return result }
        return decoded
    }

    private static func jsonObject(_ config: ChargeConfig) -> [String: Any] {
        guard let data = try? JSONEncoder().encode(config),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object
    }

    private static func fragment(_ value: Any?) -> Data? {
        guard let value else { return nil }
        return try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])
    }
}

/// The user's config edits that the helper has not confirmed yet, one entry per field.
struct PendingConfigEdits: Codable, Equatable {
    struct Entry: Codable, Equatable {
        /// When the user last changed the field.
        var editedAt: Date
        /// Increases with every change; lets a reply settle only the version that was sent.
        var revision: Int
        /// The helper's value was known when the user first changed this field (see `base`).
        var baseKnown: Bool
    }

    private(set) var entries: [String: Entry] = [:]
    /// The helper's values of the edited fields at the time of the user's first change.
    private(set) var base = ChargeConfig()
    /// The user's values. Only the edited fields are meaningful; kept so the edits survive
    /// an app restart.
    var values = ChargeConfig()
    private var nextRevision = 1

    var isEmpty: Bool { entries.isEmpty }
    var keys: Set<String> { Set(entries.keys) }

    /// Records that the user changed `keys` (now holding `values`). `baseline` is the
    /// helper's config as far as the app knows it (nil when unknown).
    mutating func record(_ keys: Set<String>, values: ChargeConfig, baseline: ChargeConfig?, now: Date = Date()) {
        guard !keys.isEmpty else { return }
        for key in keys {
            var entry = entries[key] ?? Entry(editedAt: now, revision: 0, baseKnown: false)
            if entries[key] == nil, let baseline {
                base = ConfigFields.copy([key], from: baseline, into: base)
                entry.baseKnown = true
            }
            entry.editedAt = now
            entry.revision = nextRevision
            nextRevision += 1
            entries[key] = entry
        }
        self.values = values
    }

    /// `remote` with every edited field taken from `local` — what to send to the helper.
    func applied(onto remote: ChargeConfig, from local: ChargeConfig) -> ChargeConfig {
        ConfigFields.copy(keys, from: local, into: remote).validated()
    }

    /// Folds a fresh copy of the helper's config in and returns the config to show.
    ///
    /// - Fields where the helper already has the user's value are settled.
    /// - If the helper's value changed since the user's edit was based on it (another client
    ///   such as the CLI, a Shortcut or a schedule changed the same field), the newer change
    ///   wins: `remoteSavedAt` (when the helper last saved its config) is compared with the
    ///   time of the edit. Without that date the user's explicit edit is kept.
    mutating func reconcile(remote: ChargeConfig, local: ChargeConfig,
                            remoteSavedAt: () -> Date?) -> (config: ChargeConfig, dropped: [String]) {
        var dropped: [String] = []
        for (key, entry) in entries {
            if ConfigFields.isEqual(key, local, remote) {
                entries[key] = nil
                continue
            }
            if entry.baseKnown, !ConfigFields.isEqual(key, base, remote),
               let saved = remoteSavedAt(), saved > entry.editedAt {
                entries[key] = nil
                dropped.append(key)
            }
        }
        return (applied(onto: remote, from: local), dropped.sorted())
    }

    /// After the helper answered a push of `sent` (accepted or refused): fields the user has
    /// not changed again since then are no longer pending.
    mutating func settle(_ sent: PendingConfigEdits) {
        for (key, entry) in sent.entries where entries[key]?.revision == entry.revision {
            entries[key] = nil
        }
    }

    /// Settles single fields (e.g. after a command such as setLimit reached the helper).
    mutating func settle(keys: Set<String>, ifRevisionAtMost revision: Int) {
        for key in keys where (entries[key]?.revision ?? .max) <= revision {
            entries[key] = nil
        }
    }

    /// The newest revision handed out so far.
    var latestRevision: Int { nextRevision - 1 }
}
