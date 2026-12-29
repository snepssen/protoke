using System.Globalization;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Protoke.Engine;

namespace Protoke.Windows;

/// <summary>The permanent composition preview and its transport. They stay in place when the workspace changes.</summary>
internal sealed class PreviewView : DockPanel
{
    private readonly Studio studio;
    private readonly Action addAudio;
    private readonly Action<string> showProof;
    private readonly Image picture = new() { Stretch = Stretch.Uniform };
    private readonly Sketch sketch;
    private readonly FocusHandles handles;
    private readonly ContentControl message = new() { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Foreground = Brushes.WhiteSmoke, Focusable = false };
    private readonly Border caption = Label(VerticalAlignment.Top), issue = Label(VerticalAlignment.Bottom);
    private readonly ProgressBar loading = new() { IsIndeterminate = true, Height = 3, VerticalAlignment = VerticalAlignment.Top };
    private readonly Grid stage = new() { Background = Brushes.Black, MinHeight = 200, ClipToBounds = true };
    private readonly DockPanel transport = new() { Margin = new Thickness(10, 6, 10, 6) };
    private readonly Slider position = Ui.Named(new Slider { Maximum = 1, IsMoveToPointEnabled = true, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(10, 0, 10, 0) }, "Song position");
    private readonly TextBlock now = Ui.Text(""), length = Ui.Text("");
    private readonly Button play, focus;
    private WriteableBitmap? bitmap;
    private bool moving;
    private string shown = "";

    public PreviewView(Studio studio, Action addAudio, Action toggleFocus, Action<string> showProof)
    {
        (this.studio, this.addAudio, this.showProof) = (studio, addAudio, showProof);
        Ui.Named(picture, "Composition preview");
        sketch = new Sketch(studio);
        handles = new FocusHandles(studio);
        foreach (var layer in new UIElement[] { picture, sketch, handles, message, caption, issue, loading }) stage.Children.Add(layer);
        stage.SizeChanged += (_, _) => Measure();

        play = Ui.Icon(PlayGlyph, "Play (Space)", () => studio.TogglePlayback());
        focus = Ui.Icon("\uE740", "Full-screen preview (F11)", toggleFocus);
        now.FontFamily = length.FontFamily = new FontFamily("Consolas");
        position.ValueChanged += (_, e) => { if (!moving) studio.Scrub(e.NewValue, centre: true); };
        var speed = Ui.Named(Ui.Choice([("0.5", "0.5×"), ("0.75", "0.75×"), ("1", "1×")], "1", rate => studio.SetRate(double.Parse(rate, CultureInfo.InvariantCulture))), "Playback speed");
        var part = Preferences.Get("previewScale") ?? "0";
        studio.SetPreviewScale(double.Parse(part, CultureInfo.InvariantCulture));
        var detail = Ui.Hint(Ui.Named(Ui.Choice([("0", "Automatic"), ("1", "Full"), ("0.5", "Half"), ("0.25", "Quarter")], part, chosen =>
        {
            Preferences.Set("previewScale", chosen);
            studio.SetPreviewScale(double.Parse(chosen, CultureInfo.InvariantCulture));
        }), "Preview resolution"), "Preview resolution. Exports are always full size.");
        foreach (var item in new UIElement[] { focus, detail, speed, length })
        {
            SetDock(item, Dock.Right);
            transport.Children.Add(item);
        }
        speed.Margin = new Thickness(10, 0, 8, 0);
        now.Margin = new Thickness(10, 0, 0, 0);
        transport.Children.Add(play);
        transport.Children.Add(now);
        transport.Children.Add(position);
        SetDock(transport, Dock.Bottom);
        Children.Add(transport);
        Children.Add(stage);
        studio.FrameReady += Present;
    }

    private const string PlayGlyph = "\uE768", PauseGlyph = "\uE769";

    private static Border Label(VerticalAlignment edge) => new()
    {
        Background = new SolidColorBrush(Color.FromArgb(160, 0, 0, 0)), CornerRadius = new CornerRadius(5), Padding = new Thickness(8, 3, 8, 3), Margin = new Thickness(10),
        HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = edge,
        Child = new TextBlock { Foreground = Brushes.Gainsboro, FontSize = 12, TextWrapping = TextWrapping.Wrap }
    };

    private static void Say(Border tag, string? text)
    {
        ((TextBlock)tag.Child).Text = text ?? "";
        tag.Visibility = text is null ? Visibility.Collapsed : Visibility.Visible;
    }

    /// <summary>Frames are asked for at the size they are shown.</summary>
    private void Measure()
    {
        var ratio = studio.Settings.Text("format") == "portrait" ? 9.0 / 16 : 16.0 / 9;
        var width = Math.Min(stage.ActualWidth, stage.ActualHeight * ratio) * VisualTreeHelper.GetDpi(this).DpiScaleX;
        if (width >= 1) studio.SetPreviewPixels((int)width);
    }

    private void Present(PreviewFrame frame)
    {
        if (bitmap is null || bitmap.PixelWidth != frame.Width || bitmap.PixelHeight != frame.Height)
            bitmap = new WriteableBitmap(frame.Width, frame.Height, 96, 96, PixelFormats.Bgr32, null);
        bitmap.WritePixels(new Int32Rect(0, 0, frame.Width, frame.Height), frame.Pixels, frame.Width * 4, 0);
        picture.Source = bitmap;
    }

    public void Moved()
    {
        moving = true;
        position.Value = studio.Cursor;
        moving = false;
        now.Text = Ui.Clock(studio.Cursor);
    }

    public void Update(bool focused)
    {
        var running = studio.Job?.Running == true;
        moving = true;
        position.Maximum = Math.Max(0.001, studio.Duration);
        moving = false;
        Moved();
        Measure();
        length.Text = Ui.Clock(studio.Duration);
        var playing = studio.Playback?.Playing == true;
        ((TextBlock)play.Content).Text = playing ? PauseGlyph : PlayGlyph;
        Ui.Hint(Ui.Named(play, playing ? "Pause (Space)" : "Play (Space)"), playing ? "Pause (Space)" : "Play (Space)");
        play.IsEnabled = studio.Playback is { Error: null } && !running;
        position.IsEnabled = studio.Track is not null && !running;
        focus.IsEnabled = studio.PreviewOpen || focused;
        loading.Visibility = studio.PreviewBusy ? Visibility.Visible : Visibility.Collapsed;
        Say(issue, studio.PreviewIssue);

        // What stands in for the composition while there is none.
        var state = studio.Track is not null ? studio.PreviewFallback ?? "" : !studio.Open ? studio.Busy ? "opening" : "closed" : studio.Songs.Count == 0 ? "empty" : "sketch";
        sketch.Visibility = state == "sketch" ? Visibility.Visible : Visibility.Collapsed;
        Say(caption, state != "sketch" ? null : running ? "Preparing · the rendered composition appears when it finishes"
            : "Layout sketch · the rendered composition appears after preparation");
        if (state == "sketch") sketch.InvalidateVisual();
        handles.Visibility = FocusPlacement.IsOn(studio.Settings) && studio.Stage == Stage.Studio && !focused && !running && state is "" or "sketch" ? Visibility.Visible : Visibility.Collapsed;
        handles.InvalidateVisual();
        if (studio.Track is null || studio.PreviewFallback is not null) picture.Source = null;
        if (state == shown) return;
        shown = state;
        message.Content = state switch
        {
            "" or "sketch" => null,
            "opening" => Ui.Text("Opening the studio…"),
            "closed" => Ui.Text("The studio could not start."),
            "empty" => Centred(Ui.Heading("Add a song", 20),
                Ui.Text("Drop a song, its stems or a saved Protoke project here. Artwork and lyrics with the same name are found beside it."),
                Ui.Button("Add Song / Stems…", addAudio, primary: true)),
            _ => Centred(Ui.Text(state), Ui.Row(Ui.Button("Render Proof Clip", () => _ = studio.RenderProofAsync(showProof)),
                Ui.Button("Retry Live Preview", () => _ = studio.RefreshPreviewAsync())))
        };
    }

    private static StackPanel Centred(params FrameworkElement[] items)
    {
        var column = Ui.Column(12, items);
        column.MaxWidth = 460;
        foreach (var item in items)
        {
            item.HorizontalAlignment = HorizontalAlignment.Center;
            if (item is TextBlock text) text.TextAlignment = TextAlignment.Center;
        }
        return column;
    }

    public static BitmapImage? Picture(string? path)
    {
        if (path is null) return null;
        try
        {
            using var stream = File.OpenRead(path);
            var image = new BitmapImage();
            image.BeginInit();
            image.CacheOption = BitmapCacheOption.OnLoad;
            image.DecodePixelWidth = 1280;
            image.StreamSource = stream;
            image.EndInit();
            image.Freeze();
            return image;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or NotSupportedException or FormatException or ArgumentException) { return null; }
    }

    /// <summary>The artwork and a sample line in the chosen colours, before there is anything to render.</summary>
    private sealed class Sketch(Studio studio) : FrameworkElement
    {
        private string? path;
        private BitmapImage? artwork;

        protected override void OnRender(DrawingContext dc)
        {
            var settings = studio.Settings;
            var ratio = settings.Text("format") == "portrait" ? 9.0 / 16 : 16.0 / 9;
            var width = Math.Min(ActualWidth, ActualHeight * ratio);
            var height = width / ratio;
            if (width <= 1) return;
            var area = new Rect((ActualWidth - width) / 2, (ActualHeight - height) / 2, width, height);
            dc.PushClip(new RectangleGeometry(area));
            dc.DrawRectangle(new SolidColorBrush(Color.FromRgb(13, 15, 20)), null, area);
            var chosen = studio.Previewed?.Cover ?? settings.Text("cover");
            if (chosen != path) (path, artwork) = (chosen, Picture(chosen));
            if (artwork is not null) dc.DrawRectangle(new ImageBrush(artwork) { Opacity = 0.77, Stretch = Stretch.UniformToFill }, null, area);
            var factor = settings.Text("sizeMode") switch { "big" => 0.092, "dense" => 0.052, _ => 0.072 };
            var line = new FormattedText("Sing with me", CultureInfo.CurrentUICulture, FlowDirection.LeftToRight,
                new Typeface(new FontFamily((settings.Text("font") ?? "Arial") + ", Segoe UI"), FontStyles.Normal, FontWeights.Bold, FontStretches.Normal),
                Math.Max(9, Math.Min(width, height) * factor * 1.5), new SolidColorBrush(Ui.Parse(settings.Text("active"))), VisualTreeHelper.GetDpi(this).PixelsPerDip);
            line.SetForegroundBrush(new SolidColorBrush(Ui.Parse(settings.Text("accent") ?? "#FFD400")), 0, 4);
            if (FocusPlacement.IsOn(settings))
            {
                // One word where the active text will stand, and what follows in its own place.
                FormattedText? sung = null;
                foreach (var handle in FocusPlacement.ShowsUpcoming(settings) ? new[] { FocusPlacement.Handle.Active, FocusPlacement.Handle.Next } : [FocusPlacement.Handle.Active])
                {
                    var active = handle == FocusPlacement.Handle.Active;
                    var size = (settings.Number("focusSize") ?? .12) * (active ? 1 : settings.Number("focusNextSize") ?? .42);
                    var brush = new SolidColorBrush(Ui.Parse(settings.Text(active ? "accent" : "inactive") ?? (active ? "#FFD400" : "#8A99A8"))) { Opacity = active ? 1 : settings.Number("focusOpacity") ?? .7 };
                    var text = new FormattedText(active ? "Sing" : "with me", CultureInfo.CurrentUICulture, FlowDirection.LeftToRight,
                        new Typeface(new FontFamily((settings.Text("font") ?? "Arial") + ", Segoe UI"), FontStyles.Normal, FontWeights.Bold, FontStretches.Normal),
                        Math.Max(6, Math.Min(width, height) * size), brush, VisualTreeHelper.GetDpi(this).PixelsPerDip);
                    var (x, y) = FocusPlacement.Spot(handle, settings);
                    var left = settings.Text("focusAlign") switch { "left" => 0, "right" => text.Width, _ => text.Width / 2 };
                    var top = y * height - text.Height / 2;
                    if (sung is not null && FocusPlacement.IsBeside(settings))
                    {
                        // From the left edge of its box, on the active text's line.
                        left = 0;
                        top = y * height - sung.Height / 2 + sung.Baseline - text.Baseline;
                    }
                    sung ??= text;
                    dc.DrawText(text, new Point(area.X + x * width - left, area.Y + top));
                }
                dc.Pop();
                return;
            }
            var above = settings.Text("lyricPosition") == "center" ? (height - line.Height) / 2 : height * 0.87 - line.Height;
            dc.DrawText(line, new Point(area.X + (width - line.Width) / 2, area.Y + above));
            dc.Pop();
        }
    }

    /// <summary>Outlines over the preview that move the active and the upcoming text. They show under the pointer, in the Studio workspace only.</summary>
    private sealed class FocusHandles : FrameworkElement
    {
        private readonly Studio studio;
        private (FocusPlacement.Handle Handle, Settings Settings, Point From)? held;

        public FocusHandles(Studio studio)
        {
            this.studio = studio;
            Focusable = false;
            MouseEnter += (_, _) => InvalidateVisual();
            MouseLeave += (_, _) => InvalidateVisual();
            LostMouseCapture += (_, _) => Finish();
        }

        private Rect Area
        {
            get
            {
                var ratio = studio.Settings.Text("format") == "portrait" ? 9.0 / 16 : 16.0 / 9;
                var width = Math.Min(ActualWidth, ActualHeight * ratio);
                return new Rect((ActualWidth - width) / 2, (ActualHeight - width / ratio) / 2, width, width / ratio);
            }
        }

        protected override void OnRender(DrawingContext dc)
        {
            var area = Area;
            if (area.Width <= 1) return;
            // Without a fill the pointer would not find it.
            dc.DrawRectangle(Brushes.Transparent, null, area);
            if (!IsMouseOver && held is null) return;
            var settings = studio.Settings;
            if (held?.Handle == FocusPlacement.Handle.Active)
            {
                var guide = new Pen(new SolidColorBrush(Color.FromArgb(128, 255, 255, 255)), 1);
                var (x, y) = FocusPlacement.Spot(FocusPlacement.Handle.Active, settings);
                if (x == .5) dc.DrawLine(guide, new Point(area.X + area.Width / 2, area.Top), new Point(area.X + area.Width / 2, area.Bottom));
                if (y == .5) dc.DrawLine(guide, new Point(area.Left, area.Y + area.Height / 2), new Point(area.Right, area.Y + area.Height / 2));
            }
            foreach (var handle in FocusPlacement.ShowsUpcoming(settings) ? new[] { FocusPlacement.Handle.Active, FocusPlacement.Handle.Next } : [FocusPlacement.Handle.Active])
            {
                var box = FocusPlacement.Area(handle, settings);
                var on = held?.Handle == handle;
                var frame = new Rect(area.X + box.X * area.Width, area.Y + box.Y * area.Height, box.Width * area.Width, box.Height * area.Height);
                dc.DrawRoundedRectangle(null, new Pen(new SolidColorBrush(Color.FromArgb(120, 0, 0, 0)), on ? 4 : 3), frame, 4, 4);
                dc.DrawRoundedRectangle(null, new Pen(new SolidColorBrush(Color.FromArgb((byte)(on ? 255 : 190), 255, 255, 255)), on ? 2 : 1)
                    { DashStyle = handle == FocusPlacement.Handle.Active ? DashStyles.Solid : DashStyles.Dash }, frame, 4, 4);
            }
        }

        protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
        {
            base.OnMouseLeftButtonDown(e);
            var area = Area;
            var at = e.GetPosition(this);
            if (!area.Contains(at)) return;
            held = (FocusPlacement.At((at.X - area.X) / area.Width, (at.Y - area.Y) / area.Height, studio.Settings), new Settings(studio.Settings), at);
            CaptureMouse();
            InvalidateVisual();
            e.Handled = true;
        }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            base.OnMouseMove(e);
            if (held is not { } drag) return;
            var area = Area;
            var by = e.GetPosition(this) - drag.From;
            if (by.Length < 2 && studio.Settings.Matches(drag.Settings)) return;
            foreach (var (key, value) in FocusPlacement.Moved(drag.Handle, drag.Settings, by.X / area.Width, by.Y / area.Height)) studio.Set(key, value);
            InvalidateVisual();
        }

        protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
        {
            base.OnMouseLeftButtonUp(e);
            if (held is not null) ReleaseMouseCapture();
        }

        /// <summary>The controls beside the preview follow once the text is let go.</summary>
        private void Finish()
        {
            if (held is null) return;
            held = null;
            InvalidateVisual();
            studio.Refreshed();
        }
    }
}
