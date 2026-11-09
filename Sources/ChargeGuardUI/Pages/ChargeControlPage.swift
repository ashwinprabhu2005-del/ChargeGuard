import SwiftUI
import ChargeGuardShared

// PLACEHOLDER — replaced by the owning Pages agent. Keep: public struct ChargeControlPage: View, init(model:).
public struct ChargeControlPage: View {
    @Bindable var model: AppModel
    public init(model: AppModel) { self.model = model }
    public var body: some View {
        PageScaffold { Text("ChargeControlPage").font(.largeTitle) }
    }
}
