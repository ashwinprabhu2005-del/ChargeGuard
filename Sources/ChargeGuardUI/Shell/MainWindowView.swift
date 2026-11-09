import SwiftUI

// PLACEHOLDER — owned by the App Shell agent. Keep: public struct MainWindowView(model:).
public struct MainWindowView: View {
    @Bindable var model: AppModel
    public init(model: AppModel) { self.model = model }
    public var body: some View {
        NavigationSplitView {
            List(SidebarPage.allCases, selection: $model.selectedPage) { p in
                Label(p.title, systemImage: p.symbol).tag(p)
            }
        } detail: {
            PageView(page: model.selectedPage, model: model)
        }
    }
}
