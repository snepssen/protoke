import CGtk
import Foundation
import Glibc

// Writing to a preview renderer that has ended must not end the studio.
signal(SIGPIPE, SIG_IGN)

var arguments = Array(CommandLine.arguments.dropFirst())
#if PROTOKE_FRONTEND_CHECK
let checkOutput: String?
if arguments.count >= 2, arguments[0] == "--frontend-check" {
    checkOutput = arguments[1]
    arguments.removeFirst(2)
} else {
    checkOutput = nil
}
var frontendCheck: FrontendCheck?
#endif
if arguments.contains("--help") {
    print("Usage: linux/start.sh [AUDIO ...]\nOpen Protoke’s native Linux studio with optional audio files.")
    exit(0)
}

guard let application = gtk_application_new("local.protoke.studio", G_APPLICATION_DEFAULT_FLAGS) else {
    fatalError("GTK could not create the Protoke application.")
}
var studio: LinuxStudio?
onSignal(application, "activate") {
    if let studio { gtk_window_present(gtkTyped(studio.window)) }
    else {
        let active = LinuxStudio(application: application, paths: arguments)
        studio = active
        #if PROTOKE_FRONTEND_CHECK
        if let checkOutput {
            let check = FrontendCheck(studio: active, output: checkOutput)
            frontendCheck = check
            g_timeout_add(75, { data in
                guard let data else { return 0 }
                return Unmanaged<FrontendCheck>.fromOpaque(data).takeUnretainedValue().advance()
            }, Unmanaged.passUnretained(check).toOpaque())
        }
        #endif
    }
}
onSignal(application, "shutdown") {
    studio?.close()
    studio = nil
}
let status = g_application_run(UnsafeMutablePointer<GApplication>(OpaquePointer(application)), 0, nil)
g_object_unref(UnsafeMutableRawPointer(application))
exit(status)
