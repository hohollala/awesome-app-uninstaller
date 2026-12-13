import AppKit
import SwiftUI

@main
struct AppCleanerApp: App {
    var body: some Scene {
        Window("어썸앱삭제기", id: "main") {
            AppListView()
                .frame(minWidth: 770, minHeight: 470)
                .tint(Color(red: 0.08, green: 0.47, blue: 0.43))
        }
        .defaultSize(width: 970, height: 610)
    }
}
