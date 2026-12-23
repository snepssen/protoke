import Foundation

/// A model at one commit of its repository, file by file. Moving a pin is a
/// deliberate edit here and in the Python module that names the same files;
/// `tests/test_model_store.py` compares the two.
public struct PinnedModel: Sendable, Identifiable, Equatable {
    public struct File: Sendable, Equatable {
        public let name: String
        public let size: Int64
        public let sha256: String
        /// The commit to download it from, where the model's own commit no longer has it.
        /// The bytes are the same: `size` and `sha256` decide.
        public let source: String?
        public init(_ name: String, _ size: Int64, _ sha256: String, from source: String? = nil) {
            self.name = name
            self.size = size
            self.sha256 = sha256
            self.source = source
        }
    }

    /// Also the folder's name under Protoke's `models`.
    public let id: String
    public let title: String
    public let repository: String
    public let revision: String
    public let licence: String
    /// An environment variable naming a folder to look in first.
    public let override: String?
    public let files: [File]
    /// Where the files are, for a model that is not on Hugging Face.
    public let address: String?
    /// Also used from `models` itself, where Protoke's Python packages keep theirs.
    public let isShared: Bool

    public init(id: String, title: String, repository: String, revision: String, licence: String,
                override: String? = nil, address: String? = nil, isShared: Bool = false, files: [File]) {
        self.id = id
        self.title = title
        self.repository = repository
        self.revision = revision
        self.licence = licence
        self.override = override
        self.files = files
        self.address = address
        self.isShared = isShared
    }

    public var bytes: Int64 { files.reduce(0) { $0 + $1.size } }
}

public enum ModelCatalogue {
    public static let speechMLX = PinnedModel(
        id: "parakeet-mlx", title: "speech model", repository: "mlx-community/parakeet-tdt-0.6b-v2",
        revision: "8ae155301e23d820d82aa60d24817c900e69e487", licence: "CC-BY-4.0", files: [
            .init("config.json", 36_176, "9bd323e60afe2615c983a5d9fc3a2c0470df2a03edf90c0f861bd59509d07264"),
            .init("model.safetensors", 2_471_559_904, "b958c37a6baa6874a279108755c8f2818e27bf647d72d54800a234a421341dfe"),
        ])
    /// The repository's history was rewritten: its files are now served from another commit.
    private static let speechONNXSource = "f30bb8fa4f0001aad62d645f4d5400ed44fbc376"
    public static let speechONNX = PinnedModel(
        id: "parakeet-onnx", title: "speech model", repository: "istupakov/parakeet-tdt-0.6b-v2-onnx",
        revision: "0bbb45a3365852604aef28b538a8f066f4ccaa85", licence: "CC-BY-4.0", files: [
            .init("config.json", 97, "666903c76b9798caf2c210afd4f6cd60b08a8dbf9800ec8d7a3bc0d2148ac466", from: speechONNXSource),
            .init("vocab.txt", 9_384, "ec182b70dd42113aff6c5372c75cac58c952443eb22322f57bbd7f53977d497d", from: speechONNXSource),
            .init("decoder_joint-model.onnx", 35_792_059, "cbb52a07bd70ab5b67f8439d4b3cd8704b18467b4430bcacb5adabe154b8d191", from: speechONNXSource),
            .init("encoder-model.onnx", 41_770_866, "3987bcd28175d829d12888a996a84e8f62a0e374d9ffd640662c1515adc679d3", from: speechONNXSource),
            .init("encoder-model.onnx.data", 2_435_420_160, "4dab7362d4874d85965045b1e41b2d61dd2cc0fb25671a7f6b3dc47bf120cc41", from: speechONNXSource),
        ])
    public static let phonemes = PinnedModel(
        id: "ipa", title: "phoneme model", repository: "onnx-community/wav2vec2-lv-60-espeak-cv-ft-ONNX",
        revision: "0c57084ff1713c6ab2edd62ff710176c705f2a27", licence: "Apache-2.0", override: "PROTOKE_IPA_MODEL_DIR", files: [
            // Added to the repository after the pinned commit.
            .init("vocab.json", 4_637, "d732ab2456c0c017930001dc9af0b41b3b93d25b2eb9740bf9d925508d7d87d0", from: "c69750f5043e5e1f8a71ab95dd3b98338c280c92"),
            .init("onnx/model_quantized.onnx", 317_712_852, "3d1479b5c70836645a4310902479f7f7e8bbc8c16c58745d918804f4f6f9d120"),
        ])
    public static let musicLyrics = PinnedModel(
        id: "music-lyrics", title: "music-lyrics model", repository: "redbaty/ytm-lyrics-aligner",
        revision: "5a75dac46091289a9040ac88fca5cf288ea85699", licence: "MIT", override: "PROTOKE_MUSIC_MODEL_DIR", files: [
            .init("vocab.json", 11_566, "d5cfe4824d661f406b027e7ffcaa0847de938a0590fb78f148862c1d53309b27"),
            .init("aligner-int8.onnx", 587_455_736, "5bb8ae0e6ce301e366514c2210912d5454fd4e8433c76084d3932a1f1e481c20"),
        ])

    /// Nobody has published a licence for these weights, so Protoke only ever downloads them when asked.
    public static let separation = PinnedModel(
        id: "voice-separation", title: "separation model", repository: "TRvlvr/model_repo",
        revision: "all_public_uvr_models", licence: "None published", override: "PROTOKE_SEPARATION_MODEL_DIR",
        address: "https://github.com/TRvlvr/model_repo/releases/download/all_public_uvr_models", isShared: true, files: [
            .init("UVR-MDX-NET-Inst_HQ_3.onnx", 66_759_214, "317554b07fe1ea5279a77f2b1520a41ea4b93432560c4ffd08792c30fddf9adc"),
        ])

    public static let all = [speechMLX, speechONNX, phonemes, musicLyrics, separation]
}
