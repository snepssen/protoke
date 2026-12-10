import CGtk
import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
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
    else { studio = LinuxStudio(application: application, audio: arguments) }
}
onSignal(application, "shutdown") { studio = nil }
let status = g_application_run(UnsafeMutablePointer<GApplication>(OpaquePointer(application)), 0, nil)
g_object_unref(UnsafeMutableRawPointer(application))
exit(status)
