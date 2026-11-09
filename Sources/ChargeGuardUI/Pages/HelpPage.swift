import SwiftUI
import ChargeGuardShared

// PLACEHOLDER — replaced by the owning Pages agent. Keep: public struct HelpPage: View, init(model:).
public struct HelpPage: View {
    @Bindable var model: AppModel
    public init(model: AppModel) { self.model = model }
    public var body: some View {
        PageScaffold { Text("HelpPage").font(.largeTitle) }
    }
}
