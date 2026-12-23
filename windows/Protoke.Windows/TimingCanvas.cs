using System.Globalization;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using Protoke.Engine;

namespace Protoke.Windows;

/// <summary>The song's wave and words, with the word being timed.</summary>
public sealed class TimingCanvas : FrameworkElement
{
    private const double Ruler = 22;
    private const double WordLane = 112;
    private static readonly Brush BackgroundPaint = Paint(19, 23, 31);
    private static readonly Brush WavePaint = Paint(157, 170, 190);
    private static readonly Brush TimePaint = Paint(190, 197, 208);
    private static readonly Brush SelectedShade = Paint(70, 50, 29);
    private static readonly Brush Accent = Paint(255, 183, 77);
    private static readonly Brush WordPaint = Paint(51, 61, 76);
    private static readonly Pen PlayheadPen = new(Brushes.White, 1);
    private static readonly Pen AnchorPen = new(Accent, 1);
    private static readonly Typeface Typeface = new("Segoe UI");
    private readonly Studio studio;
    private Drag? drag;

    /// <summary>The word was dragged.</summary>
    public event Action? Edited;

    public TimingCanvas(Studio studio)
    {
        this.studio = studio;
        Height = 146;
        ClipToBounds = true;
        ToolTip = "Drag the selected word or its edges. Click a word to select it.";
    }

    private enum Part { Start, End, Body }
    private sealed record Drag(Part Part, double Origin, WordTiming Timing);

    private StudioTrack? Song => studio.Track;
    private WordTiming? Draft => studio.Timing;
    private double Duration => studio.Duration;
    private double Length => Math.Min(studio.TimelineSpan, Math.Max(0.001, Duration));
    private double Left => Math.Clamp(studio.TimelineCentre - Length / 2, 0, Math.Max(0, Duration - Length));
    private double X(double time) => (time - Left) * ActualWidth / Length;
    private double Time(double x) => Left + x * Length / Math.Max(1, ActualWidth);

    protected override void OnRender(DrawingContext dc)
    {
        base.OnRender(dc);
        var area = new Rect(RenderSize);
        dc.DrawRectangle(BackgroundPaint, null, area);
        if (Song is null || RenderSize.Width <= 0 || RenderSize.Height <= WordLane)
            return;

        dc.PushClip(new RectangleGeometry(area));
        if (Draft is { } timing)
            dc.DrawRectangle(SelectedShade, null, new Rect(X(timing.Start), Ruler, Math.Max(0, X(timing.End) - X(timing.Start)), WordLane - Ruler));

        DrawRuler(dc);
        DrawWave(dc);
        for (var index = 0; index < Song.Words.Length; index++)
        {
            var word = Song.Words[index];
            if (index != Song.Focus?.Index && word.End >= Left && word.Start <= Left + Length)
                DrawWord(dc, word.Text, word.Start, word.End, false);
        }

        if (Draft is { } selected && Song.Focus is { } focus)
        {
            foreach (var time in new[] { selected.Start, selected.End })
            {
                var edge = X(time);
                dc.DrawLine(AnchorPen, new Point(edge, Ruler), new Point(edge, WordLane));
                dc.DrawEllipse(Accent, null, new Point(edge, WordLane - 5), 3.5, 3.5);
            }
            DrawWord(dc, focus.Text, selected.Start, selected.End, true);
        }

        dc.DrawLine(PlayheadPen, new Point(X(studio.Cursor), 0), new Point(X(studio.Cursor), ActualHeight));
        dc.Pop();
    }

    private void DrawRuler(DrawingContext dc)
    {
        var interval = Length * 72 / ActualWidth;
        var power = Math.Pow(10, Math.Floor(Math.Log10(interval)));
        var step = new[] { power, power * 2, power * 5 }.FirstOrDefault(value => value >= interval, power * 10);
        for (var time = Math.Ceiling(Left / step) * step; time < Left + Length; time += step)
        {
            var x = X(time);
            dc.DrawRectangle(TimePaint, null, new Rect(x, Ruler - 5, 1, 5));
            DrawText(dc, time.ToString("0.##", CultureInfo.InvariantCulture), TimePaint, new Point(x + 3, 0));
        }
    }

    private void DrawWave(DrawingContext dc)
    {
        if (Song?.Visuals is not { } visual)
            return;
        var wave = visual.VocalWave ?? visual.Wave;
        if (wave.Length == 0)
            return;

        for (var x = 0; x < ActualWidth; x += 3)
        {
            var from = Math.Clamp((int)(Time(x) * visual.WaveRate), 0, wave.Length - 1);
            var to = Math.Clamp((int)(Time(x + 3) * visual.WaveRate), from, wave.Length - 1);
            var peak = 0.0;
            for (var index = from; index <= to; index++)
                peak = Math.Max(peak, wave[index]);
            var height = Math.Max(1, Math.Min(1, peak / 100) * (WordLane - Ruler - 12));
            dc.DrawRectangle(WavePaint, null, new Rect(x, (WordLane + Ruler - height) / 2, 2, height));
        }
    }

    private void DrawWord(DrawingContext dc, string label, double start, double end, bool selected)
    {
        var a = Math.Max(0, X(start));
        var b = Math.Min(ActualWidth, Math.Max(X(start) + (selected ? 14 : 2), X(end)));
        if (b <= a)
            return;
        var box = new Rect(a, WordLane + 1, b - a, 29);
        dc.DrawRectangle(selected ? Accent : WordPaint, null, box);
        dc.PushClip(new RectangleGeometry(box));
        DrawText(dc, label, selected ? Brushes.Black : Brushes.White, new Point(a + 5, WordLane + 7));
        dc.Pop();
    }

    private void DrawText(DrawingContext dc, string value, Brush paint, Point point)
    {
        var label = new FormattedText(value, CultureInfo.CurrentUICulture, FlowDirection.LeftToRight,
            Typeface, 13, paint, VisualTreeHelper.GetDpi(this).PixelsPerDip);
        dc.DrawText(label, point);
    }

    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        base.OnMouseLeftButtonDown(e);
        if (Song == null)
            return;
        var point = e.GetPosition(this);
        if (Draft is { } timing && Song.Focus is { } focus && focus.High - focus.Low >= WordTiming.Minimum &&
            point.Y >= Ruler)
        {
            var start = X(timing.Start);
            var end = X(timing.End);
            Part? part = null;
            if (point.Y < WordLane || end - start >= 26)
            {
                if (Math.Abs(point.X - start) <= 6 && Math.Abs(point.X - start) <= Math.Abs(point.X - end))
                    part = Part.Start;
                else if (Math.Abs(point.X - end) <= 6)
                    part = Part.End;
            }
            if (part == null && point.Y >= WordLane && point.X >= start && point.X <= Math.Max(start + 14, end))
                part = Part.Body;
            if (part is { } active)
            {
                drag = new Drag(active, Time(point.X), timing);
                studio.Playback?.Pause();
                CaptureMouse();
                e.Handled = true;
                return;
            }
        }

        if (point.Y >= WordLane && Song.CanEditWords == true)
        {
            for (var index = 0; index < Song.Words.Length; index++)
            {
                var word = Song.Words[index];
                if (index != Song.Focus?.Index && point.X >= X(word.Start) && point.X <= Math.Max(X(word.Start) + 2, X(word.End)))
                {
                    _ = studio.SelectWordAsync(index);
                    return;
                }
            }
        }
        studio.Scrub(Time(point.X));
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        base.OnMouseMove(e);
        if (drag is not { } active || Song?.Focus is not { } focus || e.LeftButton != MouseButtonState.Pressed)
            return;
        var time = Time(e.GetPosition(this).X);
        var original = active.Timing;
        var length = original.End - original.Start;
        var start = Math.Clamp(original.Start + time - active.Origin, focus.Low, Math.Max(focus.Low, focus.High - length));
        var moved = active.Part switch
        {
            Part.Start => original with { Start = Math.Clamp(time, focus.Low, Math.Max(focus.Low, original.End - WordTiming.Minimum)) },
            Part.End => original with { End = Math.Clamp(time, Math.Min(focus.High, original.Start + WordTiming.Minimum), focus.High) },
            _ => new WordTiming(start, Math.Min(focus.High, start + length))
        };
        studio.MoveWord(moved);
        Edited?.Invoke();
        InvalidateVisual();
    }

    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        base.OnMouseLeftButtonUp(e);
        if (drag is null)
            return;
        drag = null;
        ReleaseMouseCapture();
        e.Handled = true;
    }

    protected override void OnLostMouseCapture(MouseEventArgs e)
    {
        base.OnLostMouseCapture(e);
        drag = null;
    }

    private static Brush Paint(byte red, byte green, byte blue)
    {
        var brush = new SolidColorBrush(Color.FromRgb(red, green, blue));
        brush.Freeze();
        return brush;
    }
}
