using System.Globalization;
using System.IO;
using System.Net.Http;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using Protoke.Engine;

namespace Protoke.Windows;

public partial class StudioWindow
{
    private bool updatingColours;
    private bool updatingMotion;
    private ShuffleOption[] shuffleOptions = [];
    private FaceOptions face = new();
    private RecordedLook? appliedLook;
    private string? legacyMotionMode;

    private sealed class ShuffleOption(string key, string label, bool enabled)
    {
        public string Key { get; } = key;
        public string Label { get; } = label;
        public bool Enabled { get; set; } = enabled;
    }

    private void InitializeLook(StudioDefaults values)
    {
        PreviewSongPicker.ItemsSource = songs;
        ThemePicker.ItemsSource = LyricPalette.Themes;
        ThemePicker.SelectedValue = values.LyricPalette;
        SetColourFields(values.Accent, values.Active, values.Inactive);
        face = values.CreateFaceOptions();
        VoiceReactiveFace.IsChecked = face.FaceVocals ?? true;
        ApplyMotion(values.MotionDefaults, values.PartyEffect);
        SetTempo(values.Bpm);
    }

    private void ApplyMotion(MotionSettings motion, string partyEffect, string? legacyMode = null)
    {
        updatingMotion = true;
        FrameMotion.IsChecked = motion.Frame;
        FrameSpeed.SelectedValue = motion.FrameSpeed.ToString("0.#", CultureInfo.InvariantCulture);
        FrameStrength.Value = motion.FrameStrength;
        EdgeLighting.IsChecked = motion.Lights;
        LightsSpeed.Value = motion.LightsSpeed;
        LightsStrength.Value = motion.LightsStrength;
        HueShifts.IsChecked = motion.Hue;
        HueSpeed.Value = motion.HueSpeed;
        HueStrength.Value = motion.HueStrength;
        var choices = defaults!.MotionOptions;
        shuffleOptions = choices.Where(option => option.Key != "shuffle")
            .Select(option => new ShuffleOption(option.Key, option.Value, motion.Enabled.Contains(option.Key)))
            .ToArray();
        ShuffleEffects.ItemsSource = shuffleOptions;
        EffectPicker.ItemsSource = choices.ToArray();
        EffectPicker.SelectedValue = choices.ContainsKey(partyEffect) ? partyEffect : defaults.PartyEffect;
        updatingMotion = false;
        legacyMotionMode = legacyMode;
        LegacyMotionHint.Text = legacyMode is null ? ""
            : $"This render look uses {legacyMode} motion. Editing a channel switches to individual controls.";
        LegacyMotionHint.Visibility = Visible(legacyMode is not null);
        UpdateShuffle();
    }

    private void SetTempo(int bpm)
    {
        ManualTempo.IsChecked = bpm > 0;
        BpmInput.Text = (bpm > 0 ? bpm : 120).ToString(CultureInfo.InvariantCulture);
    }

    private void SetColourFields(string accent, string active, string inactive)
    {
        updatingColours = true;
        AccentHex.Text = accent;
        ActiveHex.Text = active;
        InactiveHex.Text = inactive;
        updatingColours = false;
        RefreshColourSwatches();
    }

    private void ChangeTheme(object sender, SelectionChangedEventArgs e)
    {
        if (updatingColours)
            return;
        if (ThemePicker.SelectedItem is LyricPalette { Colours.Length: 6 } theme)
            SetColourFields(theme.Colours[0], theme.Colours[1], theme.Colours[2]);
        else
            RefreshColourSwatches();
    }

    private void ChangeCustomColour(object sender, TextChangedEventArgs e)
    {
        if (updatingColours || ThemePicker is null)
            return;
        ThemePicker.SelectedIndex = 0;
        RefreshColourSwatches();
    }

    private void RefreshColourSwatches()
    {
        if (QuietSwatch is null)
            return;
        var accent = LyricPalette.ParseHex(AccentHex.Text);
        var active = LyricPalette.ParseHex(ActiveHex.Text);
        var inactive = LyricPalette.ParseHex(InactiveHex.Text);
        AccentChip.Background = Chip(accent);
        ActiveChip.Background = Chip(active);
        InactiveChip.Background = Chip(inactive);
        HexHint.Visibility = Visible(accent is null || active is null || inactive is null);

        var theme = ThemePicker.SelectedItem as LyricPalette ?? LyricPalette.Themes[0];
        var colours = EffectColours(theme, accent ?? "", active ?? "", inactive ?? "");
        var swatches = new[] { PeakSwatch, BassSwatch, VoiceSwatch, MelodySwatch, QuietSwatch };
        for (var index = 0; index < swatches.Length; index++)
            swatches[index].Fill = Chip(colours[index]);

        static Brush Chip(string? hex) => string.IsNullOrEmpty(hex) ? Brushes.Transparent
            : new SolidColorBrush((Color)ColorConverter.ConvertFromString(hex));
    }

    private void ChangeEffect(object sender, SelectionChangedEventArgs e) => UpdateShuffle();
    private void ChangeShuffleList(object sender, RoutedEventArgs e)
    {
        ClearLegacyMotion();
        UpdateShuffle();
    }

    private void ChangeMotionToggle(object sender, RoutedEventArgs e) => ClearLegacyMotion();
    private void ChangeMotionSpeed(object sender, SelectionChangedEventArgs e) => ClearLegacyMotion();
    private void ChangeMotionAmount(object sender, RoutedPropertyChangedEventArgs<double> e) => ClearLegacyMotion();

    private void ClearLegacyMotion()
    {
        if (!updatingMotion && legacyMotionMode is not null)
        {
            legacyMotionMode = null;
            LegacyMotionHint.Visibility = Visibility.Collapsed;
        }
    }

    private void UpdateShuffle()
    {
        if (ShufflePanel is null)
            return;
        ShufflePanel.Visibility = Visible(EffectPicker.SelectedValue is "shuffle");
        EmptyShuffle.Visibility = Visible(shuffleOptions.All(option => !option.Enabled));
    }

    private void UpdateLookActions()
    {
        if (PreviewSongPicker.SelectedItem is null && songs.Count > 0)
            PreviewSongPicker.SelectedIndex = 0;
        UpdateAuditionButton();
    }

    private void ChangePreviewSong(object sender, SelectionChangedEventArgs e) => UpdateAuditionButton();

    private void UpdateAuditionButton()
    {
        if (AuditionEffectsButton != null)
            AuditionEffectsButton.IsEnabled = CanEditFiles && defaults?.Ffmpeg == true &&
                PreviewSongPicker.SelectedItem is Song song && File.Exists(song.Cover ?? fallbackCover);
    }

    private void ConfirmStrobe(object sender, RoutedEventArgs e)
    {
        if (ExtremeStrobe.IsChecked == true &&
            MessageBox.Show(this, "Rapid full-frame flashes can trigger seizures. Enable Extreme Strobe for exports?",
                "Enable Extreme Strobe", MessageBoxButton.OKCancel, MessageBoxImage.Warning, MessageBoxResult.Cancel)
            != MessageBoxResult.OK)
            ExtremeStrobe.IsChecked = false;
        if (ExtremeStrobe.IsChecked == true && legacyMotionMode is not "party")
            ClearLegacyMotion();
    }

    private async void AuditionEffects(object sender, RoutedEventArgs e)
    {
        if (!CanEditFiles || PreviewSongPicker.SelectedItem is not Song song)
            return;
        await RunAsync(async () =>
        {
            if (!WordTiming.TryParsePart(PreviewPosition.Text, out var position))
                throw new StudioException("Enter a preview position in seconds or minutes:seconds.");
            var look = ReadLook([song]);
            var includeStrobe = false;
            if (look.ExtremeMode)
            {
                var answer = MessageBox.Show(this, "Rapid full-frame flashes can trigger seizures. Include strobe in this preview?",
                    "Audition Effects", MessageBoxButton.YesNoCancel, MessageBoxImage.Warning, MessageBoxResult.No);
                if (answer == MessageBoxResult.Cancel)
                    return;
                includeStrobe = answer == MessageBoxResult.Yes;
            }

            Notice.Text = "Rendering an effects preview…";
            var preview = await Api.RequestAsync<StudioJobId>("api/studio/look-clip",
                look with { Position = position, PreviewStrobe = includeStrobe });
            try
            {
                OpenLocalFile(await Api.DownloadAsync(preview.JobId, 0, "preview"));
                Notice.Text = "";
            }
            finally
            {
                try { await Api.RequestAsync<JsonElement>("api/studio/discard", new { jobId = preview.JobId }); }
                catch (Exception error) when (error is StudioException or HttpRequestException or OperationCanceledException)
                {
                    // The service also releases its temporary previews when the studio closes.
                }
            }
        });
    }

    private LookSettings ReadLook(Song[] tracks)
    {
        var values = defaults ?? throw new StudioException("The render engine is unavailable.");
        var theme = ThemePicker.SelectedItem as LyricPalette ?? LyricPalette.Themes[0];
        var accent = LyricPalette.ParseHex(AccentHex.Text);
        var active = LyricPalette.ParseHex(ActiveHex.Text);
        var inactive = LyricPalette.ParseHex(InactiveHex.Text);
        if (accent is null || active is null || inactive is null)
            throw new StudioException("Enter three six-digit hex colours in Look → Lyrics.");

        var automatic = ManualTempo.IsChecked != true;
        var bpm = 0;
        if (!automatic && (!int.TryParse(BpmInput.Text, NumberStyles.Integer, CultureInfo.InvariantCulture, out bpm)
                           || bpm is < 40 or > 240))
            throw new StudioException("Enter a tempo between 40 and 240 BPM.");

        var frameSpeed = double.TryParse(FrameSpeed.SelectedValue as string, CultureInfo.InvariantCulture, out var speed)
            ? speed : values.MotionDefaults.FrameSpeed;
        var motion = new MotionSettings(FrameMotion.IsChecked == true, frameSpeed, FrameStrength.Value,
            EdgeLighting.IsChecked == true, LightsSpeed.Value, LightsStrength.Value,
            HueShifts.IsChecked == true, HueSpeed.Value, HueStrength.Value,
            shuffleOptions.Where(item => item.Enabled).Select(item => item.Key).ToArray());
        var activeChoices = PaletteMatches(theme, accent, active, inactive) && appliedLook?.ActiveColors is { Length: > 0 } saved
            ? saved : theme.ActiveColours(accent, active, inactive);
        var look = new LookSettings(
            Tracks: tracks, Cover: fallbackCover, OutputDir: outputDirectory,
            Format: FormatPicker.SelectedValue as string ?? values.Format,
            SizeMode: SizePicker.SelectedValue as string ?? values.SizeMode,
            Waveform: EqualiserPicker.SelectedValue as string ?? values.Waveform,
            Font: string.IsNullOrWhiteSpace(Typeface.Text) ? values.Font : Typeface.Text.Trim(),
            Engine: EnginePicker.SelectedValue as string ?? values.Engine,
            LyricPalette: theme.Key, Accent: accent, Active: active, Inactive: inactive,
            ActiveColors: RandomActive.IsChecked == true ? activeChoices : [],
            EffectColors: EffectColours(theme, accent, active, inactive),
            PartyEffect: EffectPicker.SelectedValue as string ?? values.PartyEffect,
            MotionControls: legacyMotionMode is null ? motion : null, Bpm: bpm, ExtremeMode: ExtremeStrobe.IsChecked == true,
            ReuseJson: ReuseTranscripts.IsChecked == true, SeparateVocals: SeparateVocals.IsChecked == true)
        {
            VisualMode = legacyMotionMode,
            SmartSize = appliedLook?.SmartSize,
            Spacing = appliedLook?.Spacing,
            LineCount = appliedLook?.LineCount,
            LyricPosition = appliedLook?.LyricPosition,
            SeparationQuality = appliedLook?.SeparationQuality,
            Renderer = RendererPicker.SelectedValue as string ?? "automatic",
            AutomationPreset = MusicPreset.SelectedValue as string ?? "off",
            StemMode = StemPicker.SelectedValue as string ?? "automatic",
            AcousticQuality = EvidenceQuality.SelectedValue as string ?? "standard",
            AutomationIntensity = MusicIntensity.Value,
            AutomationRoutes = (MusicPreset.SelectedValue as string) == appliedLook?.AutomationPreset
                ? appliedLook?.AutomationRoutes : null,
            VisualOverride = RestoreSongLook.IsChecked != true
        };
        return look.WithFace(face with { FaceVocals = VoiceReactiveFace.IsChecked == true });
    }

    private bool PaletteMatches(LyricPalette theme, string accent, string active, string inactive) =>
        appliedLook is { } saved && (saved.LyricPalette ?? "custom") == theme.Key &&
        string.Equals(saved.Accent, accent, StringComparison.OrdinalIgnoreCase) &&
        string.Equals(saved.Active, active, StringComparison.OrdinalIgnoreCase) &&
        string.Equals(saved.Inactive, inactive, StringComparison.OrdinalIgnoreCase);

    private string[] EffectColours(LyricPalette theme, string accent, string active, string inactive) =>
        PaletteMatches(theme, accent, active, inactive) && appliedLook?.EffectColors is { Length: >= 5 } colours &&
            colours.All(colour => LyricPalette.ParseHex(colour) != null)
                ? [accent, .. colours.Skip(1).Take(4)]
                : theme.EqualiserColours(accent, active, inactive);

    private void EditFace(object sender, RoutedEventArgs e)
    {
        if (!CanEditFiles || defaults is not { } values)
            return;
        var sample = PreviewSongPicker.SelectedItem as Song ?? songs.FirstOrDefault();
        var editor = new FaceEditorWindow(Api, values, face, sample?.Cover ?? fallbackCover,
            FormatPicker.SelectedValue is "portrait", LyricPalette.ParseHex(AccentHex.Text) ?? values.Accent)
        { Owner = this };
        if (editor.ShowDialog() == true)
            face = editor.Options;
    }

    private void OpenStats(object sender, RoutedEventArgs e)
    {
        if (service is not { } api || defaults is not { } values || working || Running)
            return;
        PausePlayback();
        var panel = new StatsWindow(api, values.MotionOptions, CanEditFiles) { Owner = this };
        if (panel.ShowDialog() == true && panel.SelectedLook is { } look && CanEditFiles)
        {
            ApplyLook(look);
            if (songs.Count > 0) stage = Stage.Look;
            UpdateUi();
            Notice.Text = "Render look applied.";
        }
    }

    private void ApplyLook(RecordedLook look)
    {
        var values = defaults!;
        appliedLook = look;
        MusicPreset.SelectedValue = look.AutomationPreset ?? "off";
        StemPicker.SelectedValue = look.StemMode ?? "automatic";
        EvidenceQuality.SelectedValue = look.AcousticQuality ?? "standard";
        MusicIntensity.Value = look.AutomationIntensity ?? 1;
        RestoreSongLook.IsChecked = false;
        FormatPicker.SelectedValue = look.Format ?? values.Format;
        SizePicker.SelectedValue = look.SizeMode ?? values.SizeMode;
        EqualiserPicker.SelectedValue = look.Waveform ?? values.Waveform;
        Typeface.Text = look.Font ?? values.Font;
        SeparateVocals.IsChecked = look.SeparateVocals ?? values.SeparateVocals;
        updatingColours = true;
        ThemePicker.SelectedValue = LyricPalette.Themes.Any(theme => theme.Key == look.LyricPalette)
            ? look.LyricPalette : "custom";
        SetColourFields(look.Accent ?? values.Accent, look.Active ?? values.Active, look.Inactive ?? values.Inactive);
        RandomActive.IsChecked = look.ActiveColors is { Length: > 0 };
        var legacy = look.MotionControls is null ? look.VisualMode : null;
        var motion = look.MotionControls ?? (legacy is null ? values.MotionDefaults : values.MotionDefaults with
        {
            Frame = legacy == "party",
            Lights = legacy is "ambient" or "party",
            Hue = legacy == "party"
        });
        ApplyMotion(motion, look.PartyEffect ?? values.PartyEffect, legacy);
        SetTempo(look.Bpm ?? values.Bpm);
        ExtremeStrobe.IsChecked = false;
        face = values.CreateFaceOptions().Overlay(look);
        VoiceReactiveFace.IsChecked = face.FaceVocals ?? true;
    }
}
