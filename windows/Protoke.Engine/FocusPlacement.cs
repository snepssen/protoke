namespace Protoke.Engine;

/// <summary>
/// Placing Fixed Focus lyrics by hand in the preview, with the same rules as FocusPlacement.swift. Everything is a share of
/// the picture, so a place chosen in a small window is the same place in the video.
/// </summary>
public static class FocusPlacement
{
    public enum Handle { Active, Next }

    public readonly record struct Box(double X, double Y, double Width, double Height)
    {
        public bool Contains(double x, double y) => x >= X && x <= X + Width && y >= Y && y <= Y + Height;
    }

    public static readonly (string Key, double Value)[] Standard = [("focusX", .3), ("focusY", .74), ("focusWidth", .44), ("focusNextX", 0), ("focusNextY", 0)];
    private const double Snap = .012, Below = .115;

    public static bool IsOn(Settings settings) => settings.Text("lyricDisplay") == "focus";
    public static bool ShowsUpcoming(Settings settings) => settings.Text("focusAhead") != "none";

    /// <summary>Whether upcoming text has its box to the right of the active text's, on the same line. Otherwise it stands below.</summary>
    public static bool IsBeside(Settings settings) => settings.Text("focusNextPlace") != "below";

    private static double Place(Settings settings, string key) => settings.Number(key) ?? Standard.First(item => item.Key == key).Value;

    /// <summary>Where upcoming text would stand had it not been moved: a little after the active text's box, or below the anchor.</summary>
    private static (double X, double Y) Home(Settings settings)
    {
        double x = Place(settings, "focusX"), y = Place(settings, "focusY");
        if (!IsBeside(settings)) return (x, y + Below);
        var active = Area(Handle.Active, settings);
        var across = settings.Text("format") == "portrait" ? 1 : 9.0 / 16;
        return (active.X + active.Width + (.34 + (settings.Number("focusSpacing") ?? .3)) * (settings.Number("focusNextSize") ?? .42) * (settings.Number("focusSize") ?? .12) * across, y);
    }

    /// <summary>Where a handle's text is anchored: to the right, upcoming text starts there. The same limits as the drawn lyrics.</summary>
    public static (double X, double Y) Spot(Handle handle, Settings settings)
    {
        if (handle == Handle.Active) return (Place(settings, "focusX"), Place(settings, "focusY"));
        var (x, y) = Home(settings);
        return (Math.Clamp(x + Place(settings, "focusNextX"), .03, .97), Math.Clamp(y + Place(settings, "focusNextY"), .03, .97));
    }

    /// <summary>The box a handle's text stands in. Below, where upcoming text has no box, about six letters' height wide.</summary>
    public static Box Area(Handle handle, Settings settings)
    {
        var portrait = settings.Text("format") == "portrait";
        double across = portrait ? 1 : 9.0 / 16, down = portrait ? 9.0 / 16 : 1, size = settings.Number("focusSize") ?? .12, rows = 0, width = Place(settings, "focusWidth");
        var spot = Spot(handle, settings);
        var beside = handle == Handle.Next && IsBeside(settings);
        if (handle == Handle.Next)
        {
            size *= settings.Number("focusNextSize") ?? .42;
            if (settings.Text("focusFlow") == "vertical") rows = ((settings.Number("focusCount") ?? 3) - 1) * size * down * (1.05 + (settings.Number("focusSpacing") ?? .3));
            width = beside ? Math.Max(.03, .97 - spot.X) : size * across * 6;
        }
        var height = size * down * 1.25;
        var left = beside ? spot.X : settings.Text("focusAlign") switch { "left" => spot.X, "right" => spot.X - width, _ => spot.X - width / 2 };
        return new(left, spot.Y - height / 2 - (handle == Handle.Next && spot.Y < Place(settings, "focusY") ? rows : 0), width, height + rows);
    }

    /// <summary>What a press at a place takes hold of.</summary>
    public static Handle At(double x, double y, Settings settings)
    {
        if (!ShowsUpcoming(settings)) return Handle.Active;
        Box active = Area(Handle.Active, settings), next = Area(Handle.Next, settings);
        if (active.Contains(x, y)) return Handle.Active;
        if (next.Contains(x, y)) return Handle.Next;
        double Away(Box box) => double.Hypot(Math.Max(box.X - x, Math.Max(0, x - box.X - box.Width)), Math.Max(box.Y - y, Math.Max(0, y - box.Y - box.Height)));
        return Away(next) < Away(active) ? Handle.Next : Handle.Active;
    }

    /// <summary>The places after a drag that began with these settings. The upcoming text keeps its distance when the active text moves.</summary>
    public static (string Key, double Value)[] Moved(Handle handle, Settings from, double dx, double dy)
    {
        static double Near(double value, double target) => Math.Abs(value - target) < Snap ? target : value;
        static double Tidy(double value) => Math.Round(value, 3, MidpointRounding.AwayFromZero);
        var spot = Spot(handle, from);
        if (handle == Handle.Active)
            return [("focusX", Tidy(Near(Math.Clamp(spot.X + dx, .05, .95), .5))), ("focusY", Tidy(Near(Math.Clamp(spot.Y + dy, .05, .95), .5)))];
        var (x, y) = Home(from);
        return [("focusNextX", Tidy(Near(Math.Clamp(spot.X + dx, .03, .97) - x, 0))), ("focusNextY", Tidy(Near(Math.Clamp(spot.Y + dy, .03, .97) - y, 0)))];
    }
}
