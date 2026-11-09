import SwiftUI

// PLACEHOLDER — owned by the App Shell agent. Keep: public struct PopoverView(model:).
public struct PopoverView: View {
    @Bindable var model: AppModel
    public init(model: AppModel) { self.model = model }
    public var body: some View {
        VStack { Text("Limit: \(model.config.chargeLimit)%") }.padding().frame(width: 420)
    }
}
