using System.ComponentModel;
using System.Diagnostics;
using System.Text;
using System.Text.Json;

namespace Protoke.Engine;

/// <summary>One picture of the composition, as BGRA.</summary>
public sealed record PreviewFrame(int Width, int Height, byte[] Pixels, double Milliseconds);

/// <summary>The portable renderer, held open for one composition. It draws one frame at a time.</summary>
public sealed class PreviewRenderer : IDisposable
{
    private readonly Process process;
    private readonly BufferedStream frames;

    public PreviewRenderer(string program, string recipe)
    {
        var start = new ProcessStartInfo(program)
        {
            UseShellExecute = false, CreateNoWindow = true, RedirectStandardInput = true, RedirectStandardOutput = true,
            RedirectStandardError = true, StandardInputEncoding = new UTF8Encoding(false)
        };
        start.ArgumentList.Add(recipe);
        start.ArgumentList.Add("--preview-session");
        try { process = Process.Start(start) ?? throw new StudioException("The preview renderer could not start."); }
        catch (Win32Exception error) { throw new StudioException("The preview renderer could not start.", error); }
        process.BeginErrorReadLine();
        frames = new BufferedStream(process.StandardOutput.BaseStream, 64 * 1024);
    }

    public async Task<PreviewFrame> RenderAsync(long id, long time, int width, int height, double intensity, JsonElement? patch)
    {
        using var patience = new CancellationTokenSource(TimeSpan.FromSeconds(30));
        if (patch is { } change)
        {
            var reply = await AskAsync(new { op = "patch", id, patch = change }, patience.Token);
            if (!reply.Is("patched")) throw new IOException("The renderer declined the modulation update.");
        }
        var header = await AskAsync(new { op = "frame", id, time, size = new[] { width, height }, intensity }, patience.Token);
        var pixels = new byte[width * height * 4];
        if (header.Number("id") != id || header.Number("width") != width || header.Number("height") != height || header.Number("bytes") != pixels.Length)
            throw new IOException("The renderer returned an unexpected preview frame.");
        await frames.ReadExactlyAsync(pixels, patience.Token);
        return new PreviewFrame(width, height, pixels, header.Number("renderMilliseconds") ?? 0);
    }

    private async Task<Settings> AskAsync(object command, CancellationToken cancellation)
    {
        await process.StandardInput.WriteAsync(JsonSerializer.Serialize(command) + "\n");
        await process.StandardInput.FlushAsync(cancellation);
        using var line = new MemoryStream(256);
        var next = new byte[1];
        while (line.Length < 4096)
        {
            await frames.ReadExactlyAsync(next, cancellation);
            if (next[0] == (byte)'\n') return JsonSerializer.Deserialize<Settings>(line.ToArray()) ?? [];
            line.WriteByte(next[0]);
        }
        throw new IOException("The preview header was invalid.");
    }

    public void Dispose()
    {
        try { process.Kill(); }
        catch (Exception error) when (error is InvalidOperationException or Win32Exception) { }
        process.Dispose();
    }
}
