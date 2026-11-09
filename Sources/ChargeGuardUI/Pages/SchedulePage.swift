import SwiftUI
import ChargeGuardShared

// PLACEHOLDER — replaced by the owning Pages agent. Keep: public struct SchedulePage: View, init(model:).
public struct SchedulePage: View {
    @Bindable var model: AppModel
    public init(model: AppModel) { self.model = model }
    public var body: some View {
        PageScaffold { Text("SchedulePage").font(.largeTitle) }
    }
}
