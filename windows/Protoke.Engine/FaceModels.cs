using System.Text.Json.Serialization;

namespace Protoke.Engine;

public record FaceOptions
{
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? FaceColor { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? FacePlacement { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? FaceStyle { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? FaceExpression { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public double? FaceScale { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public double? FaceMotion { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public double? FaceBlink { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public int? FaceColumns { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public bool? FaceGlow { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public bool? FaceVocals { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public FaceDials? FaceDials { get; init; }

    public FaceOptions Overlay(FaceOptions value) => new()
    {
        FaceColor = value.FaceColor ?? FaceColor,
        FacePlacement = value.FacePlacement ?? FacePlacement,
        FaceStyle = value.FaceStyle ?? FaceStyle,
        FaceExpression = value.FaceExpression ?? FaceExpression,
        FaceScale = value.FaceScale ?? FaceScale,
        FaceMotion = value.FaceMotion ?? FaceMotion,
        FaceBlink = value.FaceBlink ?? FaceBlink,
        FaceColumns = value.FaceColumns ?? FaceColumns,
        FaceGlow = value.FaceGlow ?? FaceGlow,
        FaceVocals = value.FaceVocals ?? FaceVocals,
        FaceDials = value.FaceDials
    };
}

public sealed record FaceDials(Dictionary<string, double> Eye, Dictionary<string, double> Mouth,
                               double Sharpness, double Motion);
public sealed record FacePreset(string Name, string Label, bool Builtin, FaceDials Dials);
public sealed record FaceCatalogue(FacePreset[] Presets);
public sealed record FaceFrame(double[][][] Shapes, double[] Offset, double Tilt);
public sealed record FaceAnimation(FaceFrame[] Frames, double Fps, double Unit);
