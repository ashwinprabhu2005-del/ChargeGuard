import AppKit
import ChargeGuardShared

// PLACEHOLDER — owned by the App Shell agent. Keep the public signature.
public enum StatusIconRenderer {
    /// Renders the menu bar image (template or colored) for the current model + prefs.
    @MainActor
    public static func image(for model: AppModel) -> NSImage {
        NSImage(systemSymbolName: "battery.75percent", accessibilityDescription: "Battery") ?? NSImage()
    }
}
