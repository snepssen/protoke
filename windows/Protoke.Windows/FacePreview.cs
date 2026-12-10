using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Protoke.Engine;

namespace Protoke.Windows;

public sealed class FacePreview : FrameworkElement
{
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromMilliseconds(33) };
    private readonly Stopwatch clock = new();
    private ImageBrush? artwork;
    private FaceAnimation? animation;
    private FaceFrame? frame;
    private StreamGeometry? outline;
    private SolidColorBrush fill = Brushes.Gold;
    private bool portrait;
    private bool glow;
    private double size;
    private double placement;

    public FacePreview() => timer.Tick += (_, _) => Advance();

    internal void Initialize(string? path, bool portrait)
    {
        this.portrait = portrait;
        if (path is null)
            return;
        try
        {
            using var stream = File.OpenRead(path);
            var image = new BitmapImage();
            image.BeginInit();
            image.CacheOption = BitmapCacheOption.OnLoad;
            image.StreamSource = stream;
            image.EndInit();
            image.Freeze();
            artwork = new ImageBrush(image) { Opacity = 0.65, Stretch = Stretch.UniformToFill };
            artwork.Freeze();
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or NotSupportedException or FormatException)
        {
            // The face can still be previewed over the neutral background.
        }
    }

    internal void SetAppearance(Color colour, bool glow, double size, double placement)
    {
        fill = new SolidColorBrush(colour);
        fill.Freeze();
        this.glow = glow;
        this.size = size;
        this.placement = placement;
        InvalidateVisual();
    }

    internal void SetAnimation(FaceAnimation animation)
    {
        this.animation = animation;
        clock.Restart();
        Advance();
        timer.Start();
    }

    internal void Stop()
    {
        timer.Stop();
        clock.Stop();
    }

    private void Advance()
    {
        if (animation is not { Frames.Length: > 0, Fps: > 0 })
            return;
        var index = (int)(clock.Elapsed.TotalSeconds * animation.Fps % animation.Frames.Length);
        var next = animation.Frames[index];
        if (ReferenceEquals(next, frame))
            return;
        frame = next;
        outline = new StreamGeometry { FillRule = FillRule.Nonzero };
        using (var shape = outline.Open())
        {
            foreach (var polygon in next.Shapes)
            {
                if (polygon.Length < 3)
                    continue;
                shape.BeginFigure(new Point(polygon[0][0], polygon[0][1]), isFilled: true, isClosed: true);
                for (var i = 1; i < polygon.Length; i++)
                    shape.LineTo(new Point(polygon[i][0], polygon[i][1]), isStroked: true, isSmoothJoin: true);
            }
        }
        outline.Freeze();
        InvalidateVisual();
    }

    protected override void OnRender(DrawingContext dc)
    {
        var ratio = portrait ? 9.0 / 16 : 16.0 / 9;
        var width = Math.Min(ActualWidth, ActualHeight * ratio);
        var height = width / ratio;
        if (width <= 0)
            return;

        var area = new Rect((ActualWidth - width) / 2, 0, width, height);
        dc.PushClip(new RectangleGeometry(area, 5, 5));
        dc.DrawRectangle(Brushes.Black, null, area);
        if (artwork is not null)
            dc.DrawRectangle(artwork, null, area);
        if (frame is not null && outline is not null && animation is { Unit: > 0 })
        {
            var scale = Math.Min(width, height * 1.35) * size / animation.Unit;
            var offset = frame.Offset;
            dc.PushTransform(new TranslateTransform(area.X + width / 2 + offset[0] * scale,
                area.Y + height * placement + offset[1] * scale));
            dc.PushTransform(new RotateTransform(-frame.Tilt));
            dc.PushTransform(new ScaleTransform(scale, scale));
            if (glow)
            {
                var colour = fill.Color;
                DrawGlow(dc, colour, 7 / scale, 26);
                DrawGlow(dc, colour, 3 / scale, 66);
            }
            dc.DrawGeometry(fill, null, outline);
            dc.Pop();
            dc.Pop();
            dc.Pop();
        }
        dc.Pop();
    }

    private void DrawGlow(DrawingContext dc, Color colour, double width, byte alpha)
    {
        colour.A = alpha;
        var pen = new Pen(new SolidColorBrush(colour), width) { LineJoin = PenLineJoin.Round };
        dc.DrawGeometry(null, pen, outline);
    }
}
