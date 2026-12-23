import Foundation

/// How paths are written. Inside Protoke they use `/` on every system, as project files do.
/// Windows accepts that too: `C:/Songs/One.wav`, `//server/share/One.wav`.
public enum Paths {
    #if os(Windows)
    public static let isWindows = true
    #else
    public static let isWindows = false
    #endif

    /// A path from a person, a variable or a window, in Protoke's own spelling.
    public static func normalised(_ path: String, windows: Bool = isWindows) -> String {
        guard windows else { return path }
        let path = path.replacingOccurrences(of: "\\", with: "/")
        // `\\?\C:\…` is the long form of the same path.
        return path.hasPrefix("//?/UNC/") ? "//" + path.dropFirst(8) : path.hasPrefix("//?/") ? String(path.dropFirst(4)) : path
    }

    /// The part that is not a folder's name: `/`, `C:/` or `//server/share/`. Nil for a relative path.
    static func root(_ path: String, windows: Bool = isWindows) -> String? {
        guard windows else { return path.hasPrefix("/") ? "/" : nil }
        let bytes = Array(path.utf8.prefix(3))
        if bytes.count == 3, bytes[1] == UInt8(ascii: ":"), bytes[2] == UInt8(ascii: "/"), (bytes[0] | 0x20) >= 0x61, (bytes[0] | 0x20) <= 0x7A {
            return path.prefix(1).uppercased() + ":/"
        }
        guard path.hasPrefix("//") else { return nil }
        let parts = path.split(separator: "/").prefix(2)
        return parts.count == 2 ? "//" + parts.joined(separator: "/") + "/" : nil
    }

    public static func isAbsolute(_ path: String, windows: Bool = isWindows) -> Bool { root(path, windows: windows) != nil }

    /// The names below the root.
    static func names(_ path: String, windows: Bool = isWindows) -> [Substring] {
        let parts = path.split(separator: "/")
        guard windows, let root = root(path, windows: true) else { return parts }
        return Array(parts.dropFirst(root.hasPrefix("//") ? 2 : 1))
    }

    /// The folders of a `PATH`.
    public static func list(_ value: String?, windows: Bool = isWindows) -> [String] {
        (value ?? "").split(separator: windows ? ";" : ":").map { normalised($0.trimmingCharacters(in: ["\""]), windows: windows) }
    }

    public static func joined(_ folders: [String], windows: Bool = isWindows) -> String { folders.joined(separator: windows ? ";" : ":") }

    /// The file name of a program.
    public static func program(_ name: String, windows: Bool = isWindows) -> String {
        windows && !name.lowercased().hasSuffix(".exe") ? name + ".exe" : name
    }

    /// Whether a path is a folder or lies in it.
    public static func isInside(_ path: String, _ folder: String, windows: Bool = isWindows) -> Bool {
        // Windows does not tell capitals apart.
        let (path, folder) = windows ? (path.lowercased(), folder.lowercased()) : (path, folder)
        return path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }
}
