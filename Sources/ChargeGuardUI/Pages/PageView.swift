import SwiftUI

// CONTRACT FILE — maps a sidebar page to its view. Used by MainWindowView and UISnapshots.
public struct PageView: View {
    let page: SidebarPage
    let model: AppModel
    public init(page: SidebarPage, model: AppModel) {
        self.page = page
        self.model = model
    }
    public var body: some View {
        switch page {
        case .dashboard: DashboardPage(model: model)
        case .chargeControl: ChargeControlPage(model: model)
        case .sleepBehavior: SleepBehaviorPage(model: model)
        case .energyUse: EnergyUsePage(model: model)
        case .schedule: SchedulePage(model: model)
        case .shortcuts: ShortcutsPage(model: model)
        case .popover: PopoverSettingsPage(model: model)
        case .menubar: MenubarSettingsPage(model: model)
        case .other: OtherPage(model: model)
        case .settings: SettingsPage(model: model)
        case .help: HelpPage(model: model)
        }
    }
}
