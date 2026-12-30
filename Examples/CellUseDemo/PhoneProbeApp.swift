import PhoneProbeCore
import SwiftUI
import UIKit

@main
struct PhoneProbeApp: App {
    init() {
        SessionActivity.clearPreviousSessions()
        _ = SkydiveMemory.launchCleanup
        ContinuedWork.shared.prepareConfiguration()
    }
    var body: some Scene {
        WindowGroup { GlideHome() }
    }
}
