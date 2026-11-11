import Foundation

/// How a JSON file was loaded.
enum StoreLoadOutcome: Equatable {
    /// The file was read and decoded.
    case loaded
    /// No file yet: the default value is used.
    case missing
    /// The file could not be read or decoded. It was moved to `<file>.bak` and the default
    /// value is used instead.
    case recovered(reason: String)
}

/// One Codable value persisted as a JSON file with atomic replacement.
struct JSONFileStore<Value: Codable> {
    let path: String
    var mode: mode_t = 0o644

    var backupPath: String { path + ".bak" }

    init(path: String, mode: mode_t = 0o644) {
        self.path = path
        self.mode = mode
    }

    static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }

    static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }

    /// Loads the value, falling back to `defaultValue` when the file is missing or corrupt.
    /// A corrupt file is preserved as `<file>.bak` (replacing an older backup) for diagnosis.
    func load(default defaultValue: @autoclosure () -> Value) -> (value: Value, outcome: StoreLoadOutcome) {
        guard FileManager.default.fileExists(atPath: path) else { return (defaultValue(), .missing) }
        let reason: String
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            if data.isEmpty {
                reason = "file is empty"
            } else {
                return (try Self.decoder.decode(Value.self, from: data), .loaded)
            }
        } catch let error as DecodingError {
            reason = error.compactDescription
        } catch {
            reason = error.localizedDescription
        }
        // rename() atomically replaces any previous backup.
        if rename(path, backupPath) != 0 {
            unlink(path)
        }
        return (defaultValue(), .recovered(reason: reason))
    }

    func save(_ value: Value) throws {
        let data = try Self.encoder.encode(value)
        try AtomicFile.write(data, to: path, mode: mode)
    }
}
