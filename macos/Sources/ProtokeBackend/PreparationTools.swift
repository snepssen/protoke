import Foundation
import ProtokeProject
import ProtokeStudio

extension ModelComponents {
    /// Everything a song can be prepared with here, by the rules the service uses.
    func preparationTools(_ environment: StudioEnvironment) async -> PreparationTools {
        var tools = PreparationTools()
        tools.environment = environment.variables

        let mlx = await mlxVersion(), onnx = await onnxVersion()
        let speechMLX = store.status(ModelCatalogue.speechMLX), speechONNX = store.status(ModelCatalogue.speechONNX)
        /// Words from before the app had its own recognisers stay good: corrections made by hand belong to them.
        func packaged(_ names: [String]) -> [(name: String, version: String)]? {
            let found = names.compactMap { name in environment.packages.version(of: name).map { (name: name, version: $0) } }
            return found.count == names.count ? found : nil
        }
        let compared = [(name: "parakeet-mlx", version: "0.8.1"), (name: "mlx", version: "0.32.5")]
        var earlier = packaged(["parakeet-mlx", "mlx"]).map { [$0] } ?? []
        if !earlier.contains(where: { $0.map(\.version) == compared.map(\.version) }) { earlier.append(compared) }
        var recognisers: [PreparationTools.Recogniser] = []
        if StudioEnvironment.isAppleSilicon {
            recognisers.append(.init(name: "mlx-parakeet", label: "Parakeet (MLX)", revision: ModelCatalogue.speechMLX.revision,
                                     command: hearing.map { [$0.path, "recognise", "--model", speechMLX.folder.path] } ?? [], runtime: mlx, hasModel: speechMLX.state == .ready, earlier: earlier))
        }
        let library = onnxLibrary, tool = environment.tool("PROTOKE_DIRECTOR_CLI")
        recognisers.append(.init(name: "onnx-parakeet", label: "Parakeet (ONNX)", revision: ModelCatalogue.speechONNX.revision,
                                 command: tool.flatMap { tool in library.map { [tool.path, "recognise", "--model", speechONNX.folder.path, "--library", $0.path] } } ?? [],
                                 runtime: onnx, hasModel: speechONNX.state == .ready, earlier: packaged(["onnx-asr", "onnxruntime"]).map { [$0] } ?? []))
        // The other Parakeet comes first when only its model is here.
        if recognisers.count == 2, !recognisers[0].isUsable, recognisers[1].isUsable { recognisers.swapAt(0, 1) }
        // It ran in Python. Songs it recognised keep those words.
        recognisers.append(.init(name: "faster-whisper", label: "Whisper (faster-whisper)", revision: "medium", command: [], runtime: nil, hasModel: false,
                                 earlier: packaged(["faster-whisper", "ctranslate2"]).map { [$0] } ?? []))
        tools.recognisers = recognisers
        tools.hasMacWhisper = environment.which("mw") != nil

        if let tool, let library, let onnx {
            let model = store.status(ModelCatalogue.separation), file = ModelCatalogue.separation.files[0]
            tools.separator = .init(command: [tool.path, "separate", "--model", model.folder.appendingPathComponent(file.name).path, "--library", library.path],
                                    identity: "\(file.sha256):onnxruntime \(onnx)", hasModel: model.state == .ready)
        }

        let runtime = await alignmentRuntime(), espeak = environment.which("espeak-ng")
        tools.aligner = environment.tool("PROTOKE_PHONETIC_CLI")?.path
        tools.alignerRuntime = runtime?["version"]?.text
        tools.espeak = espeak?.path
        let state = tools.alignerRuntime != nil ? StageStatus.ready : runtime?["found"]?.truthy == true ? StageStatus.runtimeIncompatible : StageStatus.runtimeAbsent
        func analysis(_ model: PinnedModel, _ state: String) -> PreparationTools.Analysis {
            .init(state: state == StageStatus.ready ? modelState(model) : state, folder: store.status(model).folder.path)
        }
        tools.music = analysis(ModelCatalogue.musicLyrics, state)
        tools.phonemes = analysis(ModelCatalogue.phonemes, state == StageStatus.ready && espeak == nil ? StageStatus.runtimeAbsent : state)
        tools.pilot = environment.tool("PROTOKE_E23_CLI")?.path
        tools.wordSounds = environment.wordSoundsModel
        tools.pilotModels = AcousticQualification.defaultModels(environment: environment.variables).path
        return tools
    }

    /// Whether the bundled separator has its model.
    nonisolated var canSeparate: Bool { onnxLibrary != nil && store.status(ModelCatalogue.separation).state == .ready }

    /// Whether a bundled recogniser has its model and is not known to fail here.
    nonisolated var canRecognise: Bool {
        canSetUp(.speech) && store.status(Self.speechModel).state == .ready || onnxLibrary != nil && store.status(ModelCatalogue.speechONNX).state == .ready
    }
}
