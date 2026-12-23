using System.Collections.Concurrent;
using System.ComponentModel;
using System.Diagnostics;
using System.Text;
using System.Text.Json;

namespace Protoke.Engine;

/// <summary>Protoke's own tool, held open for this window: a JSON object on each line, both ways.</summary>
public sealed class RenderService : IAsyncDisposable
{
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);
    private static readonly UTF8Encoding Utf8 = new(false);
    private readonly CancellationToken lifetime;
    private readonly Process process;
    private readonly string directory;
    private readonly ConcurrentDictionary<long, TaskCompletionSource<JsonElement>> waiting = new();
    private readonly SemaphoreSlim writing = new(1, 1);
    private readonly Queue<string> diagnostics = new();
    private readonly Task reading;
    private long sequence;
    private volatile bool ended;

    private RenderService(Process process, string directory, CancellationToken lifetime)
    {
        this.process = process;
        this.directory = directory;
        this.lifetime = lifetime;
        process.ErrorDataReceived += (_, entry) =>
        {
            if (entry.Data is null) return;
            lock (diagnostics)
            {
                if (diagnostics.Count == 12) diagnostics.Dequeue();
                diagnostics.Enqueue(entry.Data);
            }
        };
        process.BeginErrorReadLine();
        reading = Task.Run(ReadAsync);
    }

    /// <summary>The tool beside this program, or the one PROTOKE_TOOL names in a checkout.</summary>
    public static string FindTool()
    {
        var configured = Environment.GetEnvironmentVariable("PROTOKE_TOOL");
        return !string.IsNullOrWhiteSpace(configured) ? Path.GetFullPath(configured)
            : Path.Combine(AppContext.BaseDirectory, OperatingSystem.IsWindows() ? "protoke.exe" : "protoke");
    }

    public static async Task<RenderService> StartAsync(string tool, CancellationToken cancellationToken)
    {
        if (!File.Exists(tool))
            throw new StudioException("A part of Protoke is missing. Install it again, or use windows/start.bat in a checkout.");
        var start = new ProcessStartInfo(tool)
        {
            UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            StandardInputEncoding = Utf8, StandardOutputEncoding = Utf8, StandardErrorEncoding = Utf8
        };
        start.ArgumentList.Add("studio");
        start.ArgumentList.Add("--serve");
        cancellationToken.ThrowIfCancellationRequested();
        Process process;
        try { process = Process.Start(start) ?? throw new StudioException("Protoke's engine could not be started."); }
        catch (Win32Exception error) { throw new StudioException("Protoke's engine could not be started.", error); }

        var service = new RenderService(process, Directory.CreateTempSubdirectory("protoke-").FullName, cancellationToken);
        try
        {
            using var patience = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            patience.CancelAfter(TimeSpan.FromSeconds(25));
            await service.RequestAsync<JsonElement>("api/face/presets", null, patience.Token);
            return service;
        }
        catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
        {
            await service.DisposeAsync();
            throw new StudioException("Protoke's engine did not start in time.");
        }
        catch
        {
            await service.DisposeAsync();
            throw;
        }
    }

    public async Task<T> RequestAsync<T>(string path, object? body = null, CancellationToken cancellationToken = default)
    {
        if (!path.StartsWith("api/", StringComparison.Ordinal) && !path.StartsWith("window/", StringComparison.Ordinal))
            throw new ArgumentException("Expected a relative studio API path.", nameof(path));
        var answer = await AskAsync(id => body is null ? new { id, path } : new { id, path, body }, cancellationToken);
        return answer.Deserialize<T>(Json) ?? throw new StudioException("Protoke's engine returned an empty response.");
    }

    /// <summary>A copy of a prepared song's sound or proof clip. The caller may delete it.</summary>
    public async Task<string> DownloadAsync(string job, int track, string kind)
    {
        var answer = await AskAsync(id => new { id, media = new object[] { job, track, kind } }, CancellationToken.None);
        var source = answer.ValueKind == JsonValueKind.String ? answer.GetString() : null;
        if (source is null || !File.Exists(source))
            throw new StudioException("This file is no longer available.");
        // A player keeps its file open, and the engine must be able to replace its own.
        var destination = Path.Combine(directory, $"{kind}-{Guid.NewGuid():N}{Path.GetExtension(source)}");
        await Task.Run(() => File.Copy(source, destination), lifetime);
        return destination;
    }

    private async Task<JsonElement> AskAsync(Func<long, object> question, CancellationToken cancellationToken)
    {
        using var linked = CancellationTokenSource.CreateLinkedTokenSource(lifetime, cancellationToken);
        var id = Interlocked.Increment(ref sequence);
        var answer = new TaskCompletionSource<JsonElement>(TaskCreationOptions.RunContinuationsAsynchronously);
        waiting[id] = answer;
        try
        {
            if (ended) throw Stopped();
            var line = JsonSerializer.Serialize(question(id), Json) + "\n";
            await writing.WaitAsync(linked.Token);
            try
            {
                // Never cancelled halfway: the next request would start inside this line.
                await process.StandardInput.WriteAsync(line);
                await process.StandardInput.FlushAsync();
            }
            catch (Exception error) when (error is IOException or ObjectDisposedException or InvalidOperationException) { throw Stopped(); }
            finally { writing.Release(); }
            return await answer.Task.WaitAsync(linked.Token);
        }
        finally { waiting.TryRemove(id, out _); }
    }

    private async Task ReadAsync()
    {
        try
        {
            while (await process.StandardOutput.ReadLineAsync() is { } line)
            {
                JsonElement row;
                try
                {
                    using var document = JsonDocument.Parse(line);
                    row = document.RootElement.Clone();
                }
                catch (JsonException) { continue; }
                if (row.ValueKind != JsonValueKind.Object || !row.TryGetProperty("id", out var id) || !waiting.TryRemove(id.GetInt64(), out var asked))
                    continue;
                var answer = row.GetProperty("answer");
                if (row.GetProperty("code").GetInt32() == 0) asked.TrySetResult(answer);
                else asked.TrySetException(new StudioException(answer.TryGetProperty("error", out var why) ? why.GetString() ?? "The request failed." : "The request failed."));
            }
        }
        catch (Exception error) when (error is IOException or ObjectDisposedException or InvalidOperationException) { }
        ended = true;
        foreach (var asked in waiting.Values) asked.TrySetException(Stopped());
    }

    private StudioException Stopped()
    {
        lock (diagnostics)
            return new StudioException(diagnostics.Count == 0 ? "Protoke's engine stopped. Restart Protoke to continue."
                : $"Protoke's engine stopped.{Environment.NewLine}{string.Join(Environment.NewLine, diagnostics)}");
    }

    public async ValueTask DisposeAsync()
    {
        try
        {
            process.StandardInput.Close();
            using var grace = new CancellationTokenSource(TimeSpan.FromSeconds(5));
            await process.WaitForExitAsync(grace.Token);
        }
        catch (OperationCanceledException)
        {
            try { process.Kill(entireProcessTree: true); }
            catch (InvalidOperationException) { } // Exited just before the fallback kill.
            await process.WaitForExitAsync();
        }
        catch (Exception error) when (error is InvalidOperationException or IOException) { }
        await reading;
        process.Dispose();
        try { Directory.Delete(directory, recursive: true); }
        catch (IOException) { } // The desktop player may still hold a preview file.
        catch (UnauthorizedAccessException) { }
    }
}

public sealed class StudioException(string message, Exception? inner = null) : Exception(message, inner);
