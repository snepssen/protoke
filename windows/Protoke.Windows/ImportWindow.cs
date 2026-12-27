using System.IO;
using System.Windows;
using System.Windows.Controls;
using Protoke.Engine;

namespace Protoke.Windows;

/// <summary>Add Song / Stems: how many songs, from what kind of audio, and what each file is.</summary>
public sealed class ImportWindow : Window
{
    private readonly Studio studio;
    private readonly ContentControl body = new() { Focusable = false };
    private readonly TextBlock issue = Ui.Note("", warning: true);
    private readonly List<string> paths;
    private string mode, source = "master";
    private ImportPlan? plan;

    public ImportWindow(Window owner, Studio studio, string[] paths)
    {
        (this.studio, this.paths, mode) = (studio, [.. paths], paths.Length == 0 ? "single" : "batch");
        (Owner, Title, Width, Height, MinWidth, MinHeight) = (owner, "Add Song / Stems", 720, 560, 560, 400);
        (ShowInTaskbar, WindowStartupLocation) = (false, WindowStartupLocation.CenterOwner);
        Content = Ui.Pad(body, new Thickness(18));
        Draw();
        if (paths.Length > 0) Loaded += (_, _) => Replan();
    }

    private string Explanation => (mode, source) switch
    {
        ("single", "master") => "One finished recording.",
        ("single", _) => "All files belong to one song. Add its master as well if you have it. Otherwise Protoke mixes the stems.",
        (_, "master") => "Every file is a song of its own.",
        _ => "Files are grouped into songs by their names and folders. Check the groups before adding them."
    };

    private void Draw()
    {
        if (issue.Parent is Panel before) before.Children.Remove(issue);
        var top = Ui.Column(10,
            Ui.Field("Processing", Ui.Choice([("single", "Single song"), ("batch", "Batch")], mode, key => { mode = key; Changed(); })),
            Ui.Field("Audio", Ui.Choice([("master", "Master"), ("stems", "My own stems")], source, key => { source = key; Changed(); })),
            Ui.Note(Explanation),
            Ui.Row(Ui.Button(plan is null ? "Choose Files…" : "Add Files…", () => Add(Ui.PickFiles(this, "Choose audio", Ui.Audio, several: true))),
                mode == "batch" || source == "stems" ? Ui.Button(plan is null ? "Choose Folder…" : "Add Folder…", () => Add(Ui.PickFolder(this, "Choose a folder of audio") is { } folder ? [folder] : [])) : null),
            plan?.Question is { } question ? Question(question, plan) : null);

        var count = plan?.Songs.Length ?? 0;
        var add = Ui.Button(count > 1 ? $"Add {count} Songs" : "Add Song", Finish, primary: true, enabled: plan?.CanImport == true);
        var cancel = Ui.Button("Cancel", Close);
        cancel.IsCancel = true;
        var actions = Ui.Row(add, cancel);
        actions.HorizontalAlignment = HorizontalAlignment.Right;
        var bottom = Ui.Column(6, [.. (plan?.Problems ?? []).Select(problem => Ui.Note(problem, warning: true)), issue, actions]);

        var layout = new DockPanel();
        DockPanel.SetDock(top, Dock.Top);
        DockPanel.SetDock(bottom, Dock.Bottom);
        layout.Children.Add(top);
        layout.Children.Add(bottom);
        layout.Children.Add(plan is null ? new Border() : Ui.Scroll(Songs(plan)));
        body.Content = layout;
    }

    private StackPanel Question(string question, ImportPlan import)
    {
        var stems = question == "stems";
        return Ui.Column(6, Ui.Heading(stems ? "Some of these files look like stems of the same song." : "Do these files belong to one song?"),
            Ui.Row(Ui.Button(stems ? "Group Them as Stems" : "Yes, They Are Its Stems", () => Work(() => studio.AnswerImportAsync(import, true))),
                Ui.Button(stems ? "Each Is a Song" : $"No, Add {import.Songs.Length} Songs", () => Work(() => studio.AnswerImportAsync(import, false)))));
    }

    private StackPanel Songs(ImportPlan import)
    {
        var names = import.Songs.Select(song => song.Name).ToArray();
        var left = import.Files.Where(file => file.Role == "none" && !names.Contains(file.Song)).ToArray();
        return Ui.Column(12, [.. import.Songs.Select(song => Ui.Column(4, [Ui.Heading(song.Name),
                .. import.Files.Where(file => file.Song == song.Name).Select(file => Row(file, import, names)), .. song.Notes.Select(text => Ui.Note(text))])),
            left.Length > 0 ? Ui.Column(4, [Ui.Heading("Left out"), .. left.Select(file => Row(file, import, names))]) : null]);
    }

    private DockPanel Row(ImportFile file, ImportPlan import, string[] songs)
    {
        var name = Path.GetFileName(file.Path);
        var label = Ui.Hint(new TextBlock { Text = name, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center }, file.Path);
        var row = Ui.Spread(label, file.IsFound ? Ui.Note("Found beside the stems") : null, file.Seconds is { } seconds ? Ui.Note(Ui.Clock(seconds)) : null,
            import.Source != "stems" ? null : Ui.Named(Ui.Choice([.. file.Role.Length == 0 ? new[] { ("", "Choose…") } : [], .. studio.Rules.StemRoles.Select(role => (role[0], role[1]))], file.Role,
                role => Work(() => studio.CorrectImportAsync(import, file.Path, role: role))), $"Role of {name}"),
            import.Source != "stems" || import.Mode != "batch" || songs.Length < 2 ? null : Ui.Named(Ui.Choice(songs.Union([file.Song]).Select(song => (song, song)), file.Song,
                song => Work(() => studio.CorrectImportAsync(import, file.Path, song: song))), $"Song of {name}"));
        row.IsEnabled = import.Question is null;
        return row;
    }

    // Work

    private void Changed()
    {
        if (paths.Count == 0) Draw();
        else Replan();
    }

    private void Replan() => Work(() => studio.PlanImportAsync(paths, mode, source));

    private void Add(string[] more)
    {
        if (more.Length == 0) return;
        paths.AddRange(more);
        if (plan is { } import) Work(() => studio.AddToImportAsync(import, more));
        else Replan();
    }

    private async void Work(Func<Task<ImportPlan>> change)
    {
        if (await Try(async () => plan = await change()) && plan is not null) (mode, source) = (plan.Mode, plan.Source);
        Draw();
    }

    private async void Finish()
    {
        if (plan is not { } import) return;
        if (await Try(() => studio.ImportAsync(import))) Close();
        else Draw();
    }

    private async Task<bool> Try(Func<Task> work)
    {
        (IsEnabled, issue.Text) = (false, "");
        try { await work(); return true; }
        catch (Exception error) when (Studio.Expected(error)) { issue.Text = error.Message; return false; }
        finally { IsEnabled = true; }
    }
}
