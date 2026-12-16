using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;

namespace Protoke.Windows;

public partial class StudioWindow
{
    private async void ChangeMusicPreset(object sender, RoutedEventArgs e)
    {
        await RunAsync(async () =>
        {
            if (jobId is null || track is null || defaults?.AutomationPresets is not { Length: > 0 } presets)
                return;
            var state = await Api.RequestAsync<JsonObject>("api/studio/automation-state", new { jobId, track = trackIndex });
            var dialog = new Window
            {
                Title = "Music Preset", Owner = this, WindowStartupLocation = WindowStartupLocation.CenterOwner,
                Width = 330, SizeToContent = SizeToContent.Height, ResizeMode = ResizeMode.NoResize
            };
            var form = new StackPanel { Margin = new Thickness(18) };
            var selector = new ComboBox { ItemsSource = presets, SelectedItem = state["automationPreset"]?.GetValue<string>() };
            form.Children.Add(new Label { Content = "Preset", Target = selector });
            form.Children.Add(selector);
            var apply = new Button { Content = "Apply", IsDefault = true, Margin = new Thickness(0, 12, 0, 0) };
            apply.Click += (_, _) => { dialog.DialogResult = true; };
            form.Children.Add(apply);
            dialog.Content = form;
            if (dialog.ShowDialog() != true || selector.SelectedItem is not string preset)
                return;
            await Api.RequestAsync<JsonObject>("api/studio/automation-switch", new { jobId, track = trackIndex, preset });
            if (liveRenderer is not null)
            {
                CloseLivePreview();
                await OpenLivePreviewAsync();
            }
            Notice.Text = "Music preset applied to preview and export.";
        });
    }

    private async void EditModulation(object sender, RoutedEventArgs e)
    {
        await RunAsync(async () =>
        {
            if (jobId is null || track is null) return;
            var command = new Dictionary<string, object?> { ["jobId"] = jobId, ["track"] = trackIndex };
            var settings = await Api.RequestAsync<JsonObject>("api/studio/automation-state", command);
            if (settings["automationPreset"]?.GetValue<string>() == "off" &&
                settings["automationRoutes"] is not JsonArray)
                throw new Protoke.Engine.StudioException("Choose a musical preset in Look and prepare this song.");

            var routes = settings["automationRoutes"] as JsonArray ??
                (await Api.RequestAsync<JsonObject>("api/studio/automation-defaults", command))["routes"]!.AsArray();
            if (routes.Count == 0)
                throw new Protoke.Engine.StudioException("This configuration has no modulation routes.");

            var dialog = new Window
            {
                Title = "Edit Modulation", Owner = this, WindowStartupLocation = WindowStartupLocation.CenterOwner,
                Width = 430, SizeToContent = SizeToContent.Height, ResizeMode = ResizeMode.NoResize
            };
            var form = new StackPanel { Margin = new Thickness(20) };
            dialog.Content = form;
            var choose = new ComboBox
            {
                ItemsSource = routes.Select(row => $"{row?["source"]} · {row?["feature"]} → {row?["parameter"]}").ToArray()
            };
            var strength = new Slider { Minimum = -8, Maximum = 8, TickFrequency = .005 };
            var strengthValue = new TextBlock();
            strength.ValueChanged += (_, _) => strengthValue.Text = strength.Value.ToString("0.###");
            var enabled = new CheckBox { Content = "Enabled" };
            var intensity = new Slider { Minimum = 0, Maximum = 1.5, Value = settings["automationIntensity"]?.GetValue<double>() ?? 1 };

            var previous = -1;
            void Store()
            {
                if (previous < 0 || routes[previous] is not JsonObject route) return;
                route["amount"] = strength.Value;
                route["enabled"] = enabled.IsChecked == true;
            }
            choose.SelectionChanged += (_, _) =>
            {
                Store();
                previous = choose.SelectedIndex;
                if (previous < 0 || routes[previous] is not JsonObject row) return;
                strength.Value = row["amount"]?.GetValue<double>() ?? 1;
                enabled.IsChecked = row["enabled"]?.GetValue<bool>() != false;
            };
            choose.SelectedIndex = 0;
            void Field(string name, FrameworkElement control)
            {
                form.Children.Add(new Label { Content = name, Target = control, Margin = new Thickness(0, 7, 0, 2) });
                form.Children.Add(control);
            }
            Field("Route", choose);
            Field("Strength", strength);
            form.Children.Add(strengthValue);
            form.Children.Add(enabled);
            Field("Overall intensity", intensity);
            var save = false;
            var buttons = new WrapPanel { Margin = new Thickness(0, 14, 0, 0) };
            foreach (var (label, persist) in new[] { ("Apply", false), ("Save with Song", true) })
            {
                var button = new Button { Content = label, Margin = new Thickness(0, 0, 8, 0), Padding = new Thickness(8, 3, 8, 3) };
                button.Click += (_, _) => { Store(); save = persist; dialog.DialogResult = true; };
                buttons.Children.Add(button);
            }
            form.Children.Add(buttons);
            if (dialog.ShowDialog() != true) return;
            command["automationRoutes"] = routes;
            command["automationIntensity"] = intensity.Value;
            var result = await Api.RequestAsync<JsonObject>("api/studio/" + (save ? "automation-save" : "automation"), command);
            if (liveRenderer is not null) SetLiveAutomation(result["patch"], intensity.Value);
            var unavailable = result["patch"]?["unavailable"]?.AsArray().Select(value => value?.GetValue<string>()).ToArray();
            Notice.Text = unavailable?.Length > 0 ? "Unavailable routes: " + string.Join(", ", unavailable) :
                save ? "Modulation saved with the song." : "Modulation applied to preview and export.";
        });
    }
}
