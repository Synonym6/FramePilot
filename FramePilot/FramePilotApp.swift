import SwiftUI

@main
@MainActor
struct FramePilotApp: App {
    @StateObject private var camera = CameraSession()
    @StateObject private var processor = MonitorProcessor()
    @State private var demoStarted=false
    
    var body: some Scene {
        WindowGroup {
            FramePilotView(camera: camera, processor: processor)
                .preferredColorScheme(.dark)
                .task {
                    #if DEBUG
                    if !demoStarted && ProcessInfo.processInfo.arguments.contains("--ui-demo") {
                        demoStarted=true;camera.enableTestPattern()
                    }
                    #endif
                }
        }
    }
}
