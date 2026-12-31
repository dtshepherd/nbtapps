// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import SwiftUI

@main
struct NBTAppsApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            HeadUnitsView()
                .environment(model)
        }
    }
}
