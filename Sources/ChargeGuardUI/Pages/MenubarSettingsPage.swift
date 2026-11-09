import SwiftUI
import ChargeGuardShared

// PLACEHOLDER — replaced by the owning Pages agent. Keep: public struct MenubarSettingsPage: View, init(model:).
public struct MenubarSettingsPage: View {
    @Bindable var model: AppModel
    public init(model: AppModel) { self.model = model }
    public var body: some View {
        PageScaffold { Text("MenubarSettingsPage").font(.largeTitle) }
    }
}
