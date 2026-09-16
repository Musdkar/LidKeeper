import SwiftUI

@main
struct LidKeeperApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            ContentView(model: model)
        } label: {
            MenuBarStatusLabel(status: model.status)
        }
        .menuBarExtraStyle(.window)
    }
}
