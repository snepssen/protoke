import Foundation
import ProtokeDirector
import ProtokeProject
import ProtokeStudio

extension StudioEnvironment {
    /// What this installation brings to a song: defaults, faces and tools.
    public func songContext() async -> StudioContext {
        let catalogue = try! OrderedJSON.parse(Data(StudioCatalogue.json.utf8))
        return await songContext(catalogue: catalogue, faces: FacePresets(folder: configuration, catalogue: catalogue), reports: ToolReports(self))
    }

    /// The name of this system in the catalogue.
    static var system: String {
        #if os(macOS)
        "macos"
        #elseif os(Windows)
        "windows"
        #else
        "linux"
        #endif
    }

    func songContext(catalogue: OrderedJSON, faces: FacePresets, reports: ToolReports) async -> StudioContext {
        func value(_ json: OrderedJSON?) -> PyValue { json.flatMap { try? PyValue($0) } ?? .dict(PyDict()) }
        let builtIn = catalogue["expressions"]?.items ?? [], saved = await faces.load()
        /// By name, then by kaomoji; anything else rests like the default face.
        func resting(_ name: String) -> OrderedJSON? {
            builtIn.first { $0["name"]?.text == name } ?? builtIn.first { $0["face"]?.text == name } ?? builtIn.first { $0["name"] == catalogue["defaultExpression"] }
        }
        var defaults = value(catalogue["defaults"]).dictValue ?? PyDict()
        defaults["font"] = value(catalogue["systems"]?[Self.system]?["font"])
        var context = StudioContext(
            defaults: defaults,
            face: { name in
                let own = builtIn.contains { $0["name"]?.text == name } ? nil : saved.first { $0.name.utf8.elementsEqual(name.utf8) }
                return value(own?.dials ?? resting(name)?["dials"])
            },
            clean: { dials in value((try? OrderedJSON.parse(dials.dumped())).map(faces.clean)) },
            motion: { resting($0)?["dials"]?["motion"]?.double ?? 1 },
            cache: cache.path, ffmpeg: await reports.findFFmpeg()?.path)
        context.installedFFprobe = which("ffprobe")?.path
        #if os(macOS)
        context.finder = tool("PROTOKE_PHONETIC_CLI")?.path
        #endif
        return context
    }
}
