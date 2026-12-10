using System.ComponentModel;
using System.Diagnostics;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json;

namespace Protoke.Engine;

public sealed class RenderService : IAsyncDisposable
{
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);
    private readonly CancellationToken lifetime;
    private readonly Process process;
    private readonly string directory;
    private readonly HttpClient client;

    private RenderService(Process process, string directory, Ready file, CancellationToken lifetime)
    {
        this.process = process;
        this.directory = directory;
        this.lifetime = lifetime;
        client = new HttpClient(new HttpClientHandler { UseProxy = false, AllowAutoRedirect = false })
        {
            BaseAddress = file.Url,
            Timeout = TimeSpan.FromMinutes(3)
        };
        client.DefaultRequestHeaders.Add("X-Protoke-Token", file.Token);
    }

    private sealed record Ready(Uri Url, string Token);

    public static string FindBackend()
    {
        var configured = Environment.GetEnvironmentVariable("PROTOKE_BACKEND");
        if (!string.IsNullOrWhiteSpace(configured))
            return Path.GetFullPath(configured);
        for (var directory = new DirectoryInfo(AppContext.BaseDirectory); directory != null; directory = directory.Parent)
        {
            if (File.Exists(Path.Combine(directory.FullName, "app.py")))
                return directory.FullName;
        }

        return Environment.CurrentDirectory;
    }

    public static async Task<RenderService> StartAsync(string backend, CancellationToken cancellationToken)
    {
        var script = Path.Combine(backend, "app.py");
        if (!File.Exists(script))
            throw new StudioException("The render engine could not be found. Run windows/start.bat from the Protoke checkout.");

        var python = Environment.GetEnvironmentVariable("PROTOKE_PYTHON");
        if (string.IsNullOrWhiteSpace(python))
        {
            var venv = OperatingSystem.IsWindows() ? @".venv\Scripts\python.exe" : ".venv/bin/python";
            var candidate = Path.Combine(backend, venv);
            python = File.Exists(candidate) ? candidate : OperatingSystem.IsWindows() ? "python.exe" : "python3";
        }

        var directory = Directory.CreateTempSubdirectory("protoke-").FullName;
        Process? process = null;
        var diagnostics = new Queue<string>();
        var ready = Path.Combine(directory, "ready.json");
        try
        {
            var start = new ProcessStartInfo(python)
            {
                WorkingDirectory = backend,
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardInput = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true
            };
            start.Environment["PYTHONUTF8"] = "1";
            if (OperatingSystem.IsWindows() && Path.GetFileNameWithoutExtension(python).Equals("py", StringComparison.OrdinalIgnoreCase))
                start.ArgumentList.Add("-3");
            foreach (var argument in new[] { "-B", "-u", script, "--native-service", ready })
                start.ArgumentList.Add(argument);

            cancellationToken.ThrowIfCancellationRequested();
            try
            {
                process = Process.Start(start) ?? throw new StudioException("Python could not be started.");
            }
            catch (Win32Exception error)
            {
                throw new StudioException("Install Python 3.10 or later, or set PROTOKE_PYTHON to your interpreter.", error);
            }

            void KeepDiagnostic(object sender, DataReceivedEventArgs entry)
            {
                if (entry.Data == null)
                    return;
                lock (diagnostics)
                {
                    if (diagnostics.Count == 12)
                        diagnostics.Dequeue();
                    diagnostics.Enqueue(entry.Data);
                }
            }

            process.OutputDataReceived += KeepDiagnostic;
            process.ErrorDataReceived += KeepDiagnostic;
            process.BeginOutputReadLine();
            process.BeginErrorReadLine();
            var timer = Stopwatch.StartNew();
            while (!process.HasExited && timer.Elapsed < TimeSpan.FromSeconds(25))
            {
                cancellationToken.ThrowIfCancellationRequested();
                if (File.Exists(ready))
                {
                    await using var stream = File.OpenRead(ready);
                    var info = await JsonSerializer.DeserializeAsync<Ready>(stream, Json, cancellationToken);
                    if (info is null || info.Url.Scheme != "http" || info.Url.Host != "127.0.0.1" ||
                        !info.Url.IsLoopback || string.IsNullOrWhiteSpace(info.Token))
                        throw new StudioException("The renderer did not provide a valid local service address.");
                    return new RenderService(process, directory, info, cancellationToken);
                }

                await Task.Delay(100, cancellationToken);
            }

            if (process.HasExited)
                process.WaitForExit(); // Drain the asynchronously collected early diagnostics.
            lock (diagnostics)
            {
                throw new StudioException(diagnostics.Count == 0 ? "The render engine did not start in time."
                    : $"The render engine could not start.{Environment.NewLine}{string.Join(Environment.NewLine, diagnostics)}");
            }
        }
        catch
        {
            await StopAsync(process, directory);
            throw;
        }
    }

    public async Task<T> RequestAsync<T>(string path, object? body = null, CancellationToken cancellationToken = default)
    {
        if (!path.StartsWith("api/", StringComparison.Ordinal))
            throw new ArgumentException("Expected a relative studio API path.", nameof(path));
        using var request = new HttpRequestMessage(body is null ? HttpMethod.Get : HttpMethod.Post, path);
        if (body != null)
        {
            // The local HTTP handler reads Content-Length. JsonContent would stream chunked JSON.
            request.Content = new ByteArrayContent(JsonSerializer.SerializeToUtf8Bytes(body, Json));
            request.Content.Headers.ContentType = new MediaTypeHeaderValue("application/json");
        }
        using var linked = cancellationToken.CanBeCanceled
            ? CancellationTokenSource.CreateLinkedTokenSource(lifetime, cancellationToken) : null;
        var token = linked?.Token ?? lifetime;
        using var response = await client.SendAsync(request, token);
        await CheckResponseAsync(response, token);
        return await response.Content.ReadFromJsonAsync<T>(Json, token)
            ?? throw new StudioException("The renderer returned an empty response.");
    }

    public async Task<string> DownloadAsync(string job, int track, string kind)
    {
        using var response = await client.GetAsync($"api/studio/{job}/{track}/{kind}",
            HttpCompletionOption.ResponseHeadersRead, lifetime);
        await CheckResponseAsync(response, lifetime);
        var extension = kind == "preview" ? ".mp4" : ".wav";
        var destination = Path.Combine(directory, $"{kind}-{Guid.NewGuid():N}{extension}");
        try
        {
            await using var file = File.Create(destination);
            await response.Content.CopyToAsync(file, lifetime);
            return destination;
        }
        catch
        {
            File.Delete(destination);
            throw;
        }
    }

    private static async Task CheckResponseAsync(HttpResponseMessage response, CancellationToken token)
    {
        if (response.IsSuccessStatusCode)
            return;
        var fallback = $"The renderer returned HTTP {(int)response.StatusCode}.";
        try
        {
            var error = await response.Content.ReadFromJsonAsync<Dictionary<string, string>>(Json, token);
            throw new StudioException(error?.GetValueOrDefault("error") ?? fallback);
        }
        catch (JsonException)
        {
            throw new StudioException(fallback);
        }
    }

    public async ValueTask DisposeAsync()
    {
        client.Dispose();
        await StopAsync(process, directory);
    }

    private static async Task StopAsync(Process? process, string directory)
    {
        if (process != null)
        {
            using (process)
            {
                try
                {
                    process.StandardInput.Close();
                    using var grace = new CancellationTokenSource(TimeSpan.FromSeconds(3));
                    await process.WaitForExitAsync(grace.Token);
                }
                catch (OperationCanceledException)
                {
                    try { process.Kill(entireProcessTree: true); }
                    catch (InvalidOperationException) { } // Exited just before the fallback kill.
                    await process.WaitForExitAsync();
                }
                catch (InvalidOperationException) when (process.HasExited) { }
            }
        }

        try { Directory.Delete(directory, recursive: true); }
        catch (IOException) { } // The desktop player may still hold a preview file.
        catch (UnauthorizedAccessException) { }
    }
}

public sealed class StudioException(string message, Exception? inner = null) : Exception(message, inner);
