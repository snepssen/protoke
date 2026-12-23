using System.IO;
using System.Text.Json;
using System.Windows;
using Protoke.Engine;

namespace Protoke.Windows;

public partial class App : Application
{
    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        Preferences.Apply();
        MainWindow = new StudioWindow(e.Args);
        MainWindow.Show();
    }
}

/// <summary>Choices about this window. They never reach a project or a video.</summary>
internal static class Preferences
{
    private static readonly string File = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "protoke", "window.json");
    private static readonly Settings Values = Load();

    public static string? Get(string key) => Values.Text(key);

    public static void Set(string key, string value)
    {
        if (!Values.Put(key, value)) return;
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(File)!);
            System.IO.File.WriteAllText(File + ".new", JsonSerializer.Serialize(Values));
            System.IO.File.Move(File + ".new", File, overwrite: true);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { } // Only convenience is lost.
    }

    public static void Apply() =>
        Application.Current.ThemeMode = Get("appearance") switch { "light" => ThemeMode.Light, "dark" => ThemeMode.Dark, _ => ThemeMode.System };

    private static Settings Load()
    {
        try { return JsonSerializer.Deserialize<Settings>(System.IO.File.ReadAllText(File)) ?? []; }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException) { return []; }
    }
}
