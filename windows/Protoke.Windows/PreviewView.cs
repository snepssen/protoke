using System.Globalization;
using System.IO;
using System.Windows;
using System.Windows.Controls;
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
        foreach (var layer in new UIElement[] { picture, sketch, message, caption, issue, loading }) stage.Children.Add(layer);
        stage.SizeChanged += (_, _) => Measure();

        play = Ui.Icon(PlayGlyph, "Play (Space)", () => studio.TogglePlayback());
        focus = Ui.Icon("\uE740", "Full-screen preview (F11)", toggleFocus);
        now.FontFamily = length.FontFamily = new FontFamily("Consolas");
        position.ValueChanged += (_, e) => { if (!moving) studio.Scrub(e.NewValue, centre: true); };
        var speed = Ui.Named(Ui.Choice([("0.5", "0.5×"), ("0.75", "0.75×"), ("1", "1×")], "1", rate => studio.SetRate(double.Parse(rate, CultureInfo.InvariantCulture))), "Playback speed");
        foreach (var item in new UIElement[] { focus, speed, length })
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
        if (studio.Track is null || studio.PreviewFallback is not null) picture.Source = null;
        if (state == shown) return;
        shown = state;
        message.Content = state switch
        {
            "" or "sketch" => null,
            "opening" => Ui.Text("Opening the studio…"),
            "closed" => Ui.Text("The studio could not start."),
            "empty" => Centred(Ui.Heading("Add a song", 20),
                Ui.Text("Drop audio, a folder or a saved Protoke project here. Artwork, lyrics and stems beside the song are found automatically."),
                Ui.Button("Add Audio…", addAudio, primary: true)),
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
            var top = settings.Text("lyricPosition") == "center" ? (height - line.Height) / 2 : height * 0.87 - line.Height;
            dc.DrawText(line, new Point(area.X + (width - line.Width) / 2, area.Y + top));
            dc.Pop();
        }
    }
}
