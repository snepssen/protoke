import ProtokeCore
import ProtokeProject

extension Song {
    /// A song with the files found beside it.
    public init(_ found: TrackDiscovery.Companions) {
        self.init(audio: found.audio, cover: found.cover, lyrics: found.lyrics, vocals: found.vocals, alternatives: found.alternatives,
                  lyricsText: found.lyricsText, face: found.face ?? false, project: found.project)
    }
}
