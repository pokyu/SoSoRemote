import OpenScreensUI
import SwiftUI

// The version command also loads all linked libraries. It can be used to
// check an installed build without opening the UI or reading an account.
@main
enum MacLauncher {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().elementsEqual(["--version"]) {
            let info = Bundle.main.infoDictionary
            let name = info?["CFBundleDisplayName"] as? String ?? "SoSoRemote"
            let version = info?["CFBundleShortVersionString"] as? String ?? "?"
            let build = info?["CFBundleVersion"] as? String ?? "?"
            print("\(name) \(version) (\(build))")
            return
        }
        OpenScreensApp.main()
    }
}

struct OpenScreensApp: App {
    @NSApplicationDelegateAdaptor private var delegate: OpenScreensAppDelegate
    @State private var model = AppModel.shared

    var body: some Scene {
        OpenScreensScenes(model: model)
    }
}
