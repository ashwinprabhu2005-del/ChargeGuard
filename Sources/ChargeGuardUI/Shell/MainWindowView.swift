import SwiftUI
import AppKit
import ChargeGuardShared

/// Main window content: custom sidebar on the left, the selected page on the right.
/// The window uses a full-size content view with a transparent title bar, so the sidebar
/// reserves room for the traffic-light buttons at its top.
public struct MainWindowView: View {
    @Bindable var model: AppModel
    public init(model: AppModel) { self.model = model }

    public var body: some View {
        HStack(spacing: 0) {
            ShellSidebar(model: model)
                .frame(width: ShellSidebar.width)
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(width: 1)
            PageView(page: model.selectedPage, model: model)
                .id(model.selectedPage) // fresh scroll position per page
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 760, minHeight: 560)
        .ignoresSafeArea(.container, edges: .top)
        .sheet(isPresented: $model.showOnboarding) {
            OnboardingView(model: model)
        }
    }
}

/// Visual-effect backed sidebar background (solid when "Reduce Transparency" is on).
struct ShellSidebarMaterial: NSViewRepresentable {
    let reduceTransparency: Bool

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.state = reduceTransparency ? .inactive : .followsWindowActiveState
        view.material = reduceTransparency ? .windowBackground : .sidebar
    }
}
