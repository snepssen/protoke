using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Protoke.Engine;

namespace Protoke.Windows;

public partial class StudioWindow
{
    private Process? liveRenderer;
    private BufferedStream? liveFrames;
    private WriteableBitmap? liveBitmap;
    private bool liveRendering;
    private long liveRevision;
    private long liveSequence;
    private long liveDropped;
    private double liveIntensity = 1;
    private bool liveSoftware;
    private int liveWidth;
    private int liveHeight;
    private double liveLastPosition;
    private JsonNode? livePatch;

    private async void ToggleLivePreview(object sender, RoutedEventArgs e)
    {
        if (liveRenderer is not null)
        {
            CloseLivePreview();
            return;
        }

        await RunAsync(OpenLivePreviewAsync);
    }

    private async Task OpenLivePreviewAsync()
    {
        if (jobId is null || track is null) return;
        var result = await Api.RequestAsync<JsonObject>("api/studio/portable-preview", new
        {
            jobId, track = trackIndex, position = Timeline.Position, renderer = SelectedRenderMode()
        });
        if (result["fallback"]?.GetValue<string>() is { } reason)
            throw new StudioException(reason);

        var launch = new ProcessStartInfo(result["executable"]!.GetValue<string>())
        {
            UseShellExecute = false, RedirectStandardInput = true, RedirectStandardOutput = true,
            RedirectStandardError = true, CreateNoWindow = true, StandardInputEncoding = new UTF8Encoding(false)
        };
        launch.ArgumentList.Add(result["recipe"]!.GetValue<string>());
        launch.ArgumentList.Add("--preview-session");
        var child = Process.Start(launch) ?? throw new StudioException("Could not start live preview.");
        child.BeginErrorReadLine();
        liveRenderer = child;
        liveFrames = new BufferedStream(child.StandardOutput.BaseStream, 64 * 1024);
        liveWidth = result["width"]!.GetValue<int>();
        liveHeight = result["height"]!.GetValue<int>();
        liveIntensity = result["intensity"]!.GetValue<double>();
        liveSoftware = result["software"]?.GetValue<bool>() == true;
        liveDropped = 0;
        liveLastPosition = -1;
        LiveIntensity.Value = liveIntensity;
        LivePanel.Visibility = Visibility.Visible;
        LiveButton.Content = "Close Live Preview";
        QueueLiveFrame(Timeline.Position, supersede: true);
    }

    private string? SelectedRenderMode() => RendererPicker.SelectedValue as string ?? "automatic";

    private void LiveIntensityChanged(object sender, RoutedPropertyChangedEventArgs<double> e)
    {
        liveIntensity = e.NewValue;
        if (Timeline is not null) QueueLiveFrame(Timeline.Position, supersede: true);
    }

    private void LiveSizeChanged(object sender, SizeChangedEventArgs e)
    {
        if (liveRenderer is not null) QueueLiveFrame(Timeline.Position, supersede: true);
    }

    private void SetLiveAutomation(JsonNode? patch, double intensity)
    {
        livePatch = patch;
        liveIntensity = intensity;
        LiveIntensity.Value = intensity;
        QueueLiveFrame(Timeline.Position, supersede: true);
    }

    private async void QueueLiveFrame(double position, bool supersede = false)
    {
        var child = liveRenderer;
        var stream = liveFrames;
        if (child is null || stream is null || track?.Summary.Duration is not double duration) return;
        if (supersede) liveRevision++;
        if (liveRendering)
        {
            liveDropped++;
            return;
        }
        liveRendering = true;
        var revision = liveRevision;
        var id = ++liveSequence;
        try
        {
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(15));
            if (livePatch is { } patch)
            {
                livePatch = null;
                await SendLiveCommand(child, new { op = "patch", id, patch });
                using var patched = await ReadLiveHeader(stream, timeout.Token);
                if (patched.RootElement.TryGetProperty("error", out var error))
                    throw new IOException(error.GetString());
            }
            int width = Math.Clamp((int)(LiveImage.ActualWidth > 0 ? LiveImage.ActualWidth : 640), 64, 960);
            int height = (int)Math.Round(width * (double)liveHeight / liveWidth);
            if (height > 720)
            {
                width = Math.Max(1, width * 720 / height);
                height = 720;
            }
            long time = Math.Clamp((long)Math.Round(position * 1_000_000), 0,
                Math.Max(0, (long)Math.Round(duration * 1_000_000) - 1));
            liveLastPosition = position;
            await SendLiveCommand(child, new { op = "frame", id, time, size = new[] { width, height }, intensity = liveIntensity });
            using var header = await ReadLiveHeader(stream, timeout.Token);
            var frame = header.RootElement;
            if (frame.GetProperty("id").GetInt64() != id || frame.GetProperty("width").GetInt32() != width ||
                frame.GetProperty("height").GetInt32() != height || frame.GetProperty("bytes").GetInt32() != width * height * 4)
                throw new IOException("Unexpected preview frame.");
            byte[] pixels = new byte[width * height * 4];
            await stream.ReadExactlyAsync(pixels, timeout.Token);
            if (liveRenderer != child || revision != liveRevision) return;
            if (liveBitmap is null || liveBitmap.PixelWidth != width || liveBitmap.PixelHeight != height)
                LiveImage.Source = liveBitmap = new WriteableBitmap(width, height, 96, 96, PixelFormats.Bgra32, null);
            liveBitmap.WritePixels(new Int32Rect(0, 0, width, height), pixels, width * 4, 0);
            LiveStatus.Text = $"{(liveSoftware ? "Software Vulkan" : "GPU")} preview · readback · {frame.GetProperty("renderMilliseconds").GetDouble():0.0} ms render · {liveDropped} skipped";
        }
        catch (Exception error) when (error is IOException or OperationCanceledException or InvalidOperationException or JsonException or KeyNotFoundException)
        {
            if (liveRenderer != child) return;
            CloseLivePreview();
            Notice.Text = "Live Preview stopped (PREVIEW.RENDER_FAILED). Reopen it to retry or use Render Preview.";
            await RecordPreviewFailureAsync();
        }
        finally
        {
            liveRendering = false;
            if (liveRenderer != null && (revision != liveRevision || (!playing && liveLastPosition != Timeline.Position)))
                QueueLiveFrame(Timeline.Position);
        }
    }

    private static async Task SendLiveCommand(Process child, object command)
    {
        await child.StandardInput.WriteLineAsync(JsonSerializer.Serialize(command));
        await child.StandardInput.FlushAsync();
    }

    private static async Task<JsonDocument> ReadLiveHeader(Stream stream, CancellationToken token)
    {
        using var buffer = new MemoryStream(256);
        byte[] current = new byte[1];
        while (buffer.Length < 4096)
        {
            await stream.ReadExactlyAsync(current, token);
            if (current[0] == (byte)'\n') return JsonDocument.Parse(buffer.ToArray());
            buffer.WriteByte(current[0]);
        }
        throw new IOException("Invalid preview header.");
    }

    private void CloseLivePreview()
    {
        liveRevision++;
        if (liveRenderer is { } child)
        {
            liveRenderer = null;
            try { if (!child.HasExited) child.Kill(); }
            catch (Exception error) when (error is InvalidOperationException or System.ComponentModel.Win32Exception) { }
            child.Dispose();
        }
        liveFrames?.Dispose();
        liveFrames = null;
        livePatch = null;
        liveBitmap = null;
        LiveImage.Source = null;
        LiveButton.Content = "Live Preview";
        LivePanel.Visibility = Visibility.Collapsed;
    }

    private async Task RecordPreviewFailureAsync()
    {
        try { await Api.RequestAsync<JsonObject>("api/diagnostics/event", new { code = "PREVIEW.RENDER_FAILED" }); }
        catch (Exception error) when (error is IOException or System.Net.Http.HttpRequestException or StudioException) { }
    }
}
