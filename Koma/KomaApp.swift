import SwiftUI
import SwiftData

@main
struct KomaApp: App {
    var body: some Scene {
        WindowGroup {
            RootTabView()
        }
        .modelContainer(for: [OPDSServer.self, ComicBook.self])
    }
}
