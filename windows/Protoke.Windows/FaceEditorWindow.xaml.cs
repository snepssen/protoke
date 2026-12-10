using System.Globalization;
using System.Net.Http;
using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Media;
using Protoke.Engine;

namespace Protoke.Windows;

public partial class FaceEditorWindow : Window
{
    private readonly RenderService api;
    private readonly StudioDefaults defaults;
    private readonly string lyricColour;
    private FacePreset[] presets = [];
    private CancellationTokenSource? previewRequest;
    private bool syncing = true;
    private bool busy;
    private bool closed;

    public FaceOptions Options { get; private set; }

    public FaceEditorWindow(RenderService api, StudioDefaults defaults, FaceOptions options, string? artwork,
                            bool portrait, string lyricColour)
    {
        this.api = api;
        this.defaults = defaults;
        this.lyricColour = lyricColour;
        Options = options;
        InitializeComponent();
        Preview.Initialize(artwork, portrait);
        Placement.ItemsSource = defaults.FacePlacements.Select(key => KeyValuePair.Create(key, Caption(key)));
        FaceStyle.ItemsSource = defaults.FaceStyles.Select(key => KeyValuePair.Create(key, key == "matrix" ? "LED matrix" : Caption(key)));
        Placement.SelectedValue = options.FacePlacement ?? "upper";
        FaceStyle.SelectedValue = options.FaceStyle ?? "solid";
        FaceHex.Text = options.FaceColor ?? "";
        Glow.IsChecked = options.FaceGlow ?? false;
        FaceSize.Value = options.FaceScale ?? 0.62;
        Motion.Value = options.FaceMotion ?? options.FaceDials?.Motion ?? 1;
        Blink.Value = options.FaceBlink ?? 5;
        Columns.Value = options.FaceColumns ?? 36;
        syncing = false;
        UpdateStyle();
        UpdateAppearance();
        Closed += (_, _) =>
        {
            closed = true;
            previewRequest?.Cancel();
            Preview.Stop();
        };
    }

    private FacePreset? SelectedPreset => Expression.SelectedItem as FacePreset;
    private FaceDials? Dials => Options.FaceDials ?? SelectedPreset?.Dials;

    private async void LoadPresets(object sender, RoutedEventArgs e) => await UpdateCatalogue("presets", new { });

    private async Task UpdateCatalogue(string action, object data, string? select = null)
    {
        if (busy)
            return;
        busy = true;
        Controls.IsEnabled = DoneButton.IsEnabled = false;
        RetryButton.Visibility = Visibility.Collapsed;
        Issue.Text = "Updating face presets…";
        try
        {
            var catalogue = await api.RequestAsync<FaceCatalogue>($"api/face/{action}", data);
            if (closed)
                return;
            presets = catalogue.Presets;
            Issue.Text = "";
            if (select is not null && presets.FirstOrDefault(preset => preset.Name == select) is { } selected)
                SelectPreset(selected);
            else
            {
                SyncExpression();
                RebuildDials();
                SchedulePreview();
            }
        }
        catch (Exception error) when (error is StudioException or HttpRequestException or JsonException or OperationCanceledException)
        {
            if (!closed)
                Issue.Text = error.Message;
        }
        finally
        {
            busy = false;
            if (!closed)
            {
                Controls.IsEnabled = DoneButton.IsEnabled = presets.Length > 0;
                RetryButton.Visibility = presets.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
            }
        }
    }

    private void SyncExpression()
    {
        syncing = true;
        var name = Options.FaceExpression;
        Expression.ItemsSource = name is not null && Options.FaceDials is { } saved && !presets.Any(item => item.Name == name)
            ? new[] { new FacePreset(name, $"{name} · Render look", true, saved) }.Concat(presets)
            : presets;
        Expression.SelectedValue = name;
        if (Expression.SelectedIndex < 0)
            Expression.SelectedIndex = 0;
        DeleteButton.IsEnabled = SelectedPreset is { Builtin: false };
        syncing = false;
    }

    private void ChangeExpression(object sender, SelectionChangedEventArgs e)
    {
        if (!syncing && SelectedPreset is { } preset)
            SelectPreset(preset);
    }

    private void SelectPreset(FacePreset preset)
    {
        Options = Options with { FaceExpression = preset.Name, FaceDials = preset.Dials, FaceMotion = preset.Dials.Motion };
        SyncExpression();
        syncing = true;
        Motion.Value = preset.Dials.Motion;
        syncing = false;
        RebuildDials();
        SchedulePreview();
    }

    private async void SavePreset(object sender, RoutedEventArgs e)
    {
        if (busy || Dials is not { } dials || PresetNameDialog.Ask(this, "Save Face Preset") is not { } name)
            return;
        if (presets.Any(preset => !preset.Builtin && preset.Name == name) &&
            MessageBox.Show(this, $"Replace the saved expression “{name}”?", "Replace Face Preset",
                MessageBoxButton.OKCancel, MessageBoxImage.Question, MessageBoxResult.Cancel) != MessageBoxResult.OK)
            return;
        await UpdateCatalogue("save", new { name, dials = dials with { Motion = Motion.Value } }, name);
    }

    private async void DeletePreset(object sender, RoutedEventArgs e)
    {
        if (busy || SelectedPreset is not { Builtin: false } preset ||
            MessageBox.Show(this, $"Remove “{preset.Label}” from saved expressions?", "Delete Face Preset",
                MessageBoxButton.OKCancel, MessageBoxImage.Question, MessageBoxResult.Cancel) != MessageBoxResult.OK)
            return;
        await UpdateCatalogue("delete", new { name = preset.Name }, defaults.FaceExpression ?? presets[0].Name);
    }

    private void RebuildDials()
    {
        DialGroups.Children.Clear();
        if (Dials is not { } dials)
            return;
        foreach (var (group, title) in new[] { ("eye", "Eyes"), ("mouth", "Mouth"), ("face", "Contours") })
        {
            if (!defaults.DialLimits.TryGetValue(group, out var fields))
                continue;
            var rows = new StackPanel();
            foreach (var (key, limits) in fields.Where(item => item.Key != "motion").OrderBy(item => item.Key))
            {
                if (limits is not [var min, var max] || min >= max)
                    continue;
                var value = group switch
                {
                    "eye" => dials.Eye.GetValueOrDefault(key),
                    "mouth" => dials.Mouth.GetValueOrDefault(key),
                    _ => dials.Sharpness
                };
                var slider = new Slider { Minimum = min, Maximum = max, Value = value, Style = (Style)FindResource("Amount") };
                AutomationProperties.SetName(slider, $"{title} {Caption(key)}");
                var text = new TextBlock();
                text.SetBinding(TextBlock.TextProperty, new Binding(nameof(Slider.Value))
                {
                    Source = slider, StringFormat = $"{Caption(key)} · {{0:0.00}}"
                });
                rows.Children.Add(new Label { Content = text, Target = slider, Style = (Style)FindResource("ControlLabel") });
                rows.Children.Add(slider);
                slider.ValueChanged += (_, e) => EditDial(group, key, e.NewValue);
            }
            DialGroups.Children.Add(new GroupBox
            {
                Header = title, Content = rows, Padding = new Thickness(9), Margin = new Thickness(0, 0, 0, 9)
            });
        }
    }

    private void EditDial(string group, string key, double value)
    {
        if (Dials is not { } dials)
            return;
        Options = Options with
        {
            FaceDials = group switch
            {
                "eye" => dials with { Eye = new(dials.Eye) { [key] = value } },
                "mouth" => dials with { Mouth = new(dials.Mouth) { [key] = value } },
                _ => dials with { Sharpness = value }
            }
        };
        SchedulePreview();
    }

    private void ChangePlacement(object sender, SelectionChangedEventArgs e)
    {
        if (!syncing && Placement.SelectedValue is string value)
        {
            Options = Options with { FacePlacement = value };
            UpdateAppearance();
        }
    }

    private void ChangeStyle(object sender, SelectionChangedEventArgs e)
    {
        if (!syncing && FaceStyle.SelectedValue is string value)
        {
            Options = Options with { FaceStyle = value };
            UpdateStyle();
            SchedulePreview();
        }
    }

    private void ChangeColumns(object sender, RoutedPropertyChangedEventArgs<double> e)
    {
        if (!syncing)
        {
            Options = Options with { FaceColumns = (int)e.NewValue };
            SchedulePreview();
        }
    }

    private void ChangeMotion(object sender, RoutedPropertyChangedEventArgs<double> e)
    {
        if (!syncing)
        {
            Options = Options with { FaceMotion = e.NewValue };
            SchedulePreview();
        }
    }

    private void ChangeSize(object sender, RoutedPropertyChangedEventArgs<double> e)
    {
        if (!syncing)
        {
            Options = Options with { FaceScale = e.NewValue };
            UpdateAppearance();
        }
    }

    private void ChangeBlink(object sender, RoutedPropertyChangedEventArgs<double> e)
    {
        if (!syncing)
            Options = Options with { FaceBlink = e.NewValue };
    }

    private void ChangeGlow(object sender, RoutedEventArgs e)
    {
        Options = Options with { FaceGlow = Glow.IsChecked == true };
        UpdateAppearance();
    }

    private void ChangeColour(object sender, TextChangedEventArgs e)
    {
        if (syncing)
            return;
        var colour = ReadColour();
        Issue.Text = colour is null ? "Enter a six-digit face colour such as #FFD400." : "";
        if (colour is not null)
        {
            Options = Options with { FaceColor = colour };
            UpdateAppearance();
        }
    }

    private void UseThemeAccent(object sender, RoutedEventArgs e) => FaceHex.Clear();
    private string? ReadColour() => string.IsNullOrWhiteSpace(FaceHex.Text) ? "" : LyricPalette.ParseHex(FaceHex.Text);
    private static string Caption(string label) => CultureInfo.CurrentCulture.TextInfo.ToTitleCase(label.Replace('-', ' '));

    private void UpdateStyle() => ColumnsRow.Visibility = Options.FaceStyle == "matrix" ? Visibility.Visible : Visibility.Collapsed;

    private void UpdateAppearance()
    {
        var hex = LyricPalette.ParseHex(Options.FaceColor ?? "") ?? lyricColour;
        var colour = (Color)ColorConverter.ConvertFromString(hex);
        ColourChip.Background = new SolidColorBrush(colour);
        var placement = defaults.FacePlacementRatios.GetValueOrDefault(Options.FacePlacement ?? "upper", 0.34);
        Preview.SetAppearance(colour, Options.FaceGlow == true, Options.FaceScale ?? 0.62, placement);
    }

    private async void SchedulePreview()
    {
        if (Dials is not { } dials)
            return;
        previewRequest?.Cancel();
        using var request = new CancellationTokenSource();
        previewRequest = request;
        try
        {
            await Task.Delay(200, request.Token);
            var expression = presets.FirstOrDefault(preset => preset.Builtin && preset.Name == Options.FaceExpression);
            var motion = Motion.Value * (expression?.Dials.Motion ?? 1);
            var animation = await api.RequestAsync<FaceAnimation>("api/face/preview", new
            {
                dials, style = Options.FaceStyle ?? "solid", columns = (int)Columns.Value, motion
            }, request.Token);
            if (!request.IsCancellationRequested)
            {
                Preview.SetAnimation(animation);
                PreviewStatus.Text = "";
            }
        }
        catch (OperationCanceledException) when (request.IsCancellationRequested) { }
        catch (Exception error) when (error is StudioException or HttpRequestException or JsonException or OperationCanceledException)
        {
            if (!request.IsCancellationRequested)
                PreviewStatus.Text = error.Message;
        }
        finally
        {
            if (previewRequest == request)
                previewRequest = null;
        }
    }

    private void Done(object sender, RoutedEventArgs e)
    {
        if (ReadColour() is null)
        {
            Issue.Text = "Enter a six-digit face colour such as #FFD400.";
            FaceHex.Focus();
            return;
        }
        if (Options.FaceDials is { } dials)
            Options = Options with { FaceDials = dials with { Motion = Motion.Value } };
        DialogResult = true;
    }
}
