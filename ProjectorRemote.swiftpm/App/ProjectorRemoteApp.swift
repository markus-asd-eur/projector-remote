import SwiftUI

@main
struct ProjectorRemoteApp: App {
    @StateObject private var store = ProjectorStore()

    var body: some Scene {
        WindowGroup {
            ProjectorListView()
                .environmentObject(store)
                .tint(.indigo)
        }
    }
}
