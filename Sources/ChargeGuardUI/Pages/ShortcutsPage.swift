import SwiftUI
import ChargeGuardShared

// PLACEHOLDER — replaced by the owning Pages agent. Keep: public struct ShortcutsPage: View, init(model:).
public struct ShortcutsPage: View {
    @Bindable var model: AppModel
    public init(model: AppModel) { self.model = model }
    public var body: some View {
        PageScaffold { Text("ShortcutsPage").font(.largeTitle) }
    }
}
