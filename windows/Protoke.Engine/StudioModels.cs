using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Protoke.Engine;

public sealed class Song
{
    public required string Audio { get; init; }
    public string? Cover { get; set; }
    public string? Lyrics { get; set; }
    public string? Vocals { get; set; }
    public string? LyricsText { get; set; }
    public bool Face { get; set; }
    /// <summary>The saved project that owns this audio, when it was found or imported.</summary>
    public string? Project { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public Dictionary<string, string[]>? Alternatives { get; init; }
    public SongStem[] Stems { get; set; } = [];
    /// <summary>What importing the song did or noticed.</summary>
    public string[] Notes { get; set; } = [];
    /// <summary>Files somebody took away. They are not looked for again.</summary>
    public List<string> Cleared { get; init; } = [];
    private Dictionary<string, string?> found = [];

    /// <summary>Remembers what was found beside the song, before anybody chose.</summary>
    public Song Discovered()
    {
        found = new() { ["cover"] = Cover, ["lyrics"] = Lyrics, ["vocals"] = Vocals };
        return this;
    }

    public string? Asset(string asset) => asset switch { "cover" => Cover, "lyrics" => Lyrics, _ => Vocals };
    public bool IsFound(string asset) => Asset(asset) is { } path && path == found.GetValueOrDefault(asset);

    /// <summary>Somebody's own choice. Without a file, the song goes without, whatever lies beside it.</summary>
    public void Choose(string asset, string? path)
    {
        if (asset == "cover") Cover = path;
        else if (asset == "lyrics") Lyrics = path;
        else Vocals = path;
        Cleared.Remove(asset);
        if (path is null) Cleared.Add(asset);
        // Lyrics that were pasted before would come first otherwise.
        if (asset == "lyrics" && path is not null) LyricsText = null;
    }

    [JsonIgnore] public string Name => Path.GetFileNameWithoutExtension(Audio);
}

public sealed record MissingFile(string Id, string Title, string Name, bool Changed);
/// <summary>A stem that was supplied for a song, on its master's clock.</summary>
public sealed record SongStem(string Id, string Role, string Path, long OffsetUs, bool Checked);
public sealed record FoundSongs(Song[]? Songs, string? Manifest, MissingFile[]? Missing, string[]? Unclear = null);

/// <summary>What chosen files are before they become songs. The engine keeps the rules, and <c>Plan</c> goes back to it unchanged.</summary>
public sealed record ImportPlan(JsonElement Plan, bool CanImport, string[] Problems, ImportGroup[] Songs)
{
    public string Mode => Plan.GetProperty("mode").GetString()!;
    public string Source => Plan.GetProperty("source").GetString()!;
    public string? Question => Plan.TryGetProperty("question", out var value) ? value.GetString() : null;
    public ImportFile[] Files => Plan.GetProperty("files").Deserialize<ImportFile[]>(JsonSerializerOptions.Web) ?? [];
}
public sealed record ImportGroup(string Name, string[] Notes);
public sealed record ImportFile(string Path, string Song, string Role, bool IsFound, double? Seconds);
public sealed record StudioJobId(string JobId);
public sealed record WindowRules(string[] Redraw, string[] Redirect, string[] Director, string[] Song, string[] Palettes,
                                 Dictionary<string, string> Status, string[] FellShort, string[][] StemRoles, DirectorEffect[] Effects)
{
    public string StemRole(string id) => StemRoles.FirstOrDefault(role => role[0] == id)?[1] ?? id;
}
public sealed record Recoloured(Settings Settings, string[] Equaliser);

public sealed record StudioJob(
    string Id, string Status, string Stage, double Progress, string Current, int ItemIndex,
    bool? Preparing, bool? Rendering, bool? CancelRequested, string[] Log, string[] Errors, RenderSummary?[] Review)
{
    public bool Running => Status == "running";
    public int Pending => Review.Sum(row => row?.Remaining ?? 0);
}

public sealed record RenderSummary(string Name, string? State, string? Output, string? Error, double? Duration, int? Remaining)
{
    public PerformanceSummary? Performance { get; init; }
    public AcousticSource[]? AcousticSources { get; init; }
    public string[]? AcousticWarnings { get; init; }
    public AnalysisStage[]? Stages { get; init; }
    public string? StageSummary { get; init; }
}

public sealed record PerformanceSummary(string Analysis, int Unresolved, int? Added, int? Repeated, int? Fragments, LyricCheck? Lyrics = null);
public sealed record HeardWord(string Text, double Start, double End);
/// <summary>How the supplied lyrics and the recording compare. The lyrics' words are shown either way.</summary>
public sealed record LyricCheck(int? Written, int? Placed, int? HeardDifferently, int? Untimed, string[]? Omitted, HeardWord[]? Unwritten)
{
    public const string Doubt = "Few of these lyrics were found in the recording. Check that they belong to this song.";
    public bool IsDoubtful => Written >= 12 && (Placed ?? 0) < Written * 0.35;
    public string? Text
    {
        get
        {
            if (Written is not > 0) return null;
            (int Count, string Text)[] notes = [(HeardDifferently ?? 0, "heard differently"), (Untimed ?? 0, "without timing"), (Unwritten?.Length ?? 0, "heard, but not in the lyrics")];
            return string.Join(" · ", ["Your lyrics are shown as written", .. notes.Where(note => note.Count > 0).Select(note => $"{note.Count} {note.Text}")]);
        }
    }
}
public sealed record AcousticSource(string Id, string Role, string Origin);
public sealed record AnalysisStage(string Stage, string Title, string Status, string? Detail, int? Words, int? WordsWithSounds, int? Events);
public sealed record AcousticPilot(string Status, string? Mode);

public sealed record StudioTrack(
    LyricWord[] Words, WordFocus? Focus, int? PendingWord, bool? CanEditWords,
    RenderSummary Summary, bool VocalPreview, Visuals? Visuals, Settings Settings)
{
    public AcousticPilot? AcousticPilot { get; init; }
    public string? KaraokeMode { get; init; }
    public bool? GeneratedTimeline { get; init; }
    public bool? CanCompareSource { get; init; }
    public string? TimingSource { get; init; }
}

public sealed record Visuals(double[] Wave, double WaveRate, double[]? VocalWave);
public sealed record LyricWord(string Text, double Start, double End, string? Kind = null, string? TimingStatus = null, string? Presentation = null,
                               string? Heard = null, [property: JsonPropertyName("timing_reliable")] bool? TimingReliable = null);
public sealed record WordFocus(int Index, string Text, double Low, double High, double Start, double End,
                               string? Previous = null, string? Next = null, int? LeftAnchor = null, int? RightAnchor = null);

public sealed record FacePreset(string Name, string Label, bool Builtin, Settings Dials);
public sealed record FaceCatalogue(FacePreset[] Presets);
public sealed record FaceFrame(double[][][] Shapes, double[] Offset, double Tilt);
public sealed record FaceAnimation(FaceFrame[] Frames, double Fps, double Unit);

public sealed record RenderStatistics(int Total, PopularLook[] Popular, EffectCount[] Choices, EffectCount[] Effects, SavedPreset[] Presets);
public sealed record PopularLook(string Id, Settings Settings, int Count);
public sealed record EffectCount(string Key, int Count);
public sealed record SavedPreset(string Name, Settings Settings);

/// <summary>A word's time while it is edited, inside the room its neighbours leave.</summary>
public readonly record struct WordTiming(double Start, double End)
{
    public const double Minimum = 0.06;

    public static bool CanEdit(WordFocus focus) => focus.High - focus.Low + 1e-8 >= Minimum;

    public static bool TryParsePart(string input, out double seconds)
    {
        seconds = 0;
        var parts = input.Trim().Split(':');
        if (parts.Length is < 1 or > 2 ||
            !double.TryParse(parts[^1], NumberStyles.Float, CultureInfo.InvariantCulture, out var time) ||
            !double.IsFinite(time) || time < 0)
            return false;
        if (parts.Length == 1)
        {
            seconds = time;
            return true;
        }

        if (time >= 60 || !int.TryParse(parts[0], NumberStyles.None, CultureInfo.InvariantCulture, out var minutes))
            return false;
        seconds = minutes * 60.0 + time;
        return true;
    }

    public static bool TryCreate(WordFocus focus, string start, string end, out WordTiming timing)
    {
        timing = default;
        if (!TryParsePart(start, out var low) || !TryParsePart(end, out var high) ||
            low < focus.Low - 0.00051 || high > focus.High + 0.00051 || high - low + 0.00051 < Minimum)
            return false;

        // A three-digit display can round a duration or anchor by less than a millisecond.
        var first = Math.Clamp(low, focus.Low, Math.Max(focus.Low, focus.High - Minimum));
        var last = Math.Min(high, focus.High);
        if (last - first + 0.00051 < Minimum || !CanEdit(focus))
            return false;
        timing = new WordTiming(first, Math.Min(focus.High, Math.Max(last, first + Minimum)));
        return true;
    }
}
