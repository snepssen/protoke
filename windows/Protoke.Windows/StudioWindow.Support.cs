using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;
using Microsoft.Win32;
using Protoke.Engine;

namespace Protoke.Windows;

public partial class StudioWindow
{
    private async void ShowDiagnostics(object sender, RoutedEventArgs e)
    {
        await RunAsync(async () =>
        {
            var report = await Api.RequestAsync<JsonObject>("api/diagnostics");
            var window = new Window
            {
                Title = "Protoke Diagnostics", Owner = this, WindowStartupLocation = WindowStartupLocation.CenterOwner,
                Width = 740, Height = 530
            };
            var layout = new DockPanel { Margin = new Thickness(18), LastChildFill = true };
            window.Content = layout;
            var actions = new WrapPanel { Margin = new Thickness(0, 10, 0, 0) };
            DockPanel.SetDock(actions, Dock.Bottom);
            layout.Children.Add(actions);
            var status = new TextBlock { TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 6, 0, 6) };
            DockPanel.SetDock(status, Dock.Bottom);
            layout.Children.Add(status);
            var header = new TextBlock
            {
                Text = "Review the local report before sharing. The bundle includes both views and a blank reproduction form.",
                TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 10)
            };
            DockPanel.SetDock(header, Dock.Top);
            layout.Children.Add(header);
            var modes = new TabControl();
            var summary = ReportTab("Summary");
            var json = ReportTab("Complete JSON");
            layout.Children.Add(modes);
            TextBox ReportTab(string title)
            {
                var text = new TextBox { IsReadOnly = true, FontFamily = new("Consolas"),
                    VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Auto };
                modes.Items.Add(new TabItem { Header = title, Content = text });
                return text;
            }
            void Display()
            {
                summary.Text = report["summary"]?.GetValue<string>() ?? "";
                json.Text = report["reportJSON"]?.GetValue<string>() ?? "";
                if (report["report"]?["fixture"] is JsonObject fixture)
                    status.Text = string.Join(" · ", fixture.Select(row => $"{row.Key} {row.Value}"));
            }
            Display();

            void AddButton(string label, Action click)
            {
                var button = new Button { Content = label, Margin = new Thickness(0, 0, 10, 0), Padding = new Thickness(8, 3, 8, 3) };
                button.Click += (_, _) => click();
                actions.Children.Add(button);
            }
            AddButton("Copy Summary", () => Clipboard.SetText(summary.Text));
            AddButton("Run Built-in Checks", async () =>
            {
                actions.IsEnabled = false;
                status.Text = "Running the built-in checks…";
                try
                {
                    report = await Api.RequestAsync<JsonObject>("api/diagnostics/fixture", new { });
                    Display();
                }
                catch (Exception error) { status.Text = error.Message; }
                finally { actions.IsEnabled = true; }
            });
            if (jobId is null && report["recoveryAvailable"]?.GetValue<bool>() == true)
                AddButton("Reopen Last Project", async () =>
                {
                    try
                    {
                        var recovered = await Api.RequestAsync<ExpandedPaths>("api/diagnostics/recover", new { });
                        await AddPathsAsync(recovered.Paths);
                        window.Close();
                    }
                    catch (Exception error) { status.Text = error.Message; }
                });
            AddButton("Save Bundle…", async () =>
            {
                var panel = new SaveFileDialog { Filter = "Diagnostic bundle|*.zip", FileName = "Protoke Diagnostics.zip",
                    OverwritePrompt = false };
                if (panel.ShowDialog(window) != true) return;
                try
                {
                    await Api.RequestAsync<JsonObject>("api/diagnostics/save",
                        new { snapshot = report["snapshot"]?.GetValue<string>(), path = panel.FileName });
                    status.Text = "Diagnostic bundle saved.";
                }
                catch (Exception error) { status.Text = error.Message; }
            });
            window.ShowDialog();
        });
    }

    private async void SavePortableProject(object sender, RoutedEventArgs e)
    {
        if (jobId is null || track is null) return;
        var panel = new SaveFileDialog { Title = "Create a new project folder", FileName = "Protoke Project",
            AddExtension = false, OverwritePrompt = false };
        if (panel.ShowDialog(this) != true) return;
        await RunAsync(async () =>
        {
            await Api.RequestAsync<JsonObject>("api/studio/project-save",
                new { jobId, track = trackIndex, destination = panel.FileName });
            Notice.Text = "Portable project saved. Use Add Folder to reopen it.";
        });
    }
}
