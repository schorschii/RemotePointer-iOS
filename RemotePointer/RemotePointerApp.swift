import SwiftUI

@main
struct RemotePointerApp: App {
    @StateObject private var store = Store()

    var body: some Scene {
        WindowGroup {
            ConnectView()
                .environmentObject(store)
        }
    }
}
