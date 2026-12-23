import Foundation

/// The files a project cannot open without, and finding them again after they moved.
public enum ProjectRelink {
    public struct Missing: Identifiable, Equatable, Sendable {
        /// The project's name for the file, such as `master` or `stem-drums`.
        public let id: String
        public let title: String
        public let name: String
        /// There is a file, with other content than the project was saved with.
        public let isChanged: Bool
        let isEditable: Bool
    }

    /// Empty when the project opens as it is. A file that has two uses is listed once.
    public static func missing(in manifest: URL) throws -> [Missing] {
        let (document, issues) = try ProjectManifest.inspect(manifest)
        var seen = Set<String>()
        return try issues.filter { $0.asset != "analysis" && $0.asset != PreparedSong.asset }.compactMap { issue in
            let row = document["assets"]![issue.asset]!
            let path = try ProjectManifest.location(manifest, row, mode: document["mode"]!.text!)
            guard seen.insert(path).inserted else { return nil }
            return Missing(id: issue.asset, title: title(issue.asset), name: (path as NSString).lastPathComponent,
                           isChanged: issue.status == "different-content", isEditable: row["editable"]?.truthy ?? false)
        }
    }

    /// Accepts the file, and every other missing one that lies with it: beside it under its own
    /// name, or in the same folder below it. Returns what is still missing.
    @discardableResult
    public static func locate(_ asset: String, at file: String, in manifest: URL) throws -> [Missing] {
        let before = try missing(in: manifest)
        let wanted = before.first { $0.id == asset }
        // Timing may have been corrected since the project was saved. Its name has to be the same then.
        try ProjectWriter.relink(manifest, asset: asset, to: file, edited: wanted?.isEditable == true && (file as NSString).lastPathComponent == wanted?.name)
        let folder = (file as NSString).deletingLastPathComponent, document = try ProjectManifest.read(manifest)
        // A file with two uses is two assets, so every issue is looked at and not only the listed ones.
        for issue in try ProjectManifest.inspect(manifest).issues where issue.status == "missing" {
            guard let row = document["assets"]?[issue.asset], let path = row["path"]?.text else { continue }
            let near = [(path as NSString).lastPathComponent] + (Paths.isAbsolute(path) ? [] : [path])
            for name in near where TrackDiscovery.isFile(folder + "/" + name) {
                if (try? ProjectWriter.relink(manifest, asset: issue.asset, to: folder + "/" + name, edited: row["editable"]?.truthy ?? false)) != nil { break }
            }
        }
        return try missing(in: manifest)
    }

    private static func title(_ asset: String) -> String {
        switch asset {
        case "master": "Song"
        case "cover": "Artwork"
        case "lyrics": "Lyrics"
        case "vocals": "Vocals"
        case "direction": "Auto Director scenes"
        case _ where asset.hasPrefix("stem-"): "\(asset.dropFirst(5).capitalized) stem"
        case _ where asset.hasPrefix("timing"): "Timing and look"
        default: asset
        }
    }
}
