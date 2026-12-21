import Foundation
import OrbitCore
import OrbitMac

// One executable, three roles:
//   Orbit          the app
//   Orbit service  the background session service, started on demand
//   Orbit attach   the relay each terminal runs (see AttachRelay)
let executable = Bundle.main.executablePath ?? CommandLine.arguments[0]
switch CommandLine.arguments.dropFirst().first {
case "service":
    SessionService.run()
case "attach":
    AttachRelay.run(executable: executable)
default:
    MainActor.assumeIsolated {
        OrbitApp.run()
    }
}
