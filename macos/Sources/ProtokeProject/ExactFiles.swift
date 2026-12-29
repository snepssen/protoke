import CPlatform
import Foundation

/// File operations that keep a name exactly as it is spelled.
///
/// Foundation writes `é` as `e` and an accent on a Mac. A manifest that says `é` then
/// points at nothing once the folder is copied to Linux or Windows.
package enum ExactFiles {
    static func failure(_ path: String, _ code: Int32) -> Error {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: path])
    }

    /// Why an operation of `CPlatform` failed, in words.
    static func reason(_ code: Int32) -> String { String(cString: strerror(code)) }

    /// Opens a file for writing, empty. `new` refuses one that exists.
    static func create(_ path: String, permissions: UInt16 = 0o666, new: Bool = false) throws -> FileHandle {
        #if os(Windows)
        let code = protoke_create(path, new ? 1 : 0, Int32(permissions))
        guard code == 0 else { throw failure(path, code) }
        guard let handle = FileHandle(forUpdatingAtPath: path) else { throw failure(path, EACCES) }
        return handle
        #else
        let descriptor = open(path, O_WRONLY | O_CREAT | O_CLOEXEC | (new ? O_EXCL : O_TRUNC), mode_t(permissions))
        guard descriptor >= 0 else { throw failure(path, errno) }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        #endif
    }

    static func makeFolder(_ path: String) throws {
        #if os(Windows)
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
        #else
        guard mkdir(path, 0o777) == 0 else { throw failure(path, errno) }
        #endif
    }

    /// False where the file system has no hard links, or the target exists.
    static func link(_ source: String, _ target: String) -> Bool { protoke_link(source, target) == 0 }

    /// Moves within a folder. A file replaces the one that is there.
    package static func move(_ source: String, _ target: String) throws {
        let code = protoke_rename(source, target)
        guard code == 0 else { throw failure(target, code) }
    }
}

/// Replace a file only after its complete new contents are on disk, like
/// `lyric_sync.write_json`: a private temporary sibling is written, then renamed over.
public func writeAtomically(_ data: Data, toPath path: String) throws {
    let folder = (path as NSString).deletingLastPathComponent
    let temporary = TrackDiscovery.join(folder, ".\(UUID().uuidString).tmp")
    do {
        let handle = try ExactFiles.create(temporary, permissions: 0o600, new: true)
        do { try handle.write(contentsOf: data) } catch { try? handle.close(); throw error }
        try handle.close()
        try ExactFiles.move(temporary, path)
    } catch {
        try? FileManager.default.removeItem(atPath: temporary)
        throw error
    }
}

public func writeAtomically(_ data: Data, to url: URL) throws { try writeAtomically(data, toPath: url.path) }

/// Publishes a complete new file, or fails when there is one already. Foundation's own link is no hard link on Windows:
/// it points at the temporary file, and at nothing once that is gone.
public func writeNew(_ data: Data, to url: URL) throws {
    let path = url.path, temporary = TrackDiscovery.join((path as NSString).deletingLastPathComponent, ".\(UUID().uuidString).tmp")
    defer { _ = protoke_remove(temporary) }
    let handle = try ExactFiles.create(temporary, new: true)
    do { try handle.write(contentsOf: data) } catch { try? handle.close(); throw error }
    try handle.close()
    let code = protoke_link(temporary, path)
    guard code != 0 else { return }
    // Some drives have no hard links. A name that is still free can then be moved to.
    var there = ProtokeFile()
    guard code != EEXIST, protoke_file(path, 0, &there) == ENOENT else { throw ExactFiles.failure(path, EEXIST) }
    try ExactFiles.move(temporary, path)
}
