using System.Globalization;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using Microsoft.Win32;

namespace Protoke.Windows;

/// <summary>The controls every pane is made of.</summary>
internal static class Ui
{
    public static readonly string[] Audio = ["wav", "mp3", "m4a", "flac", "aiff", "aif", "ogg"];
    public static readonly string[] Images = ["png", "jpg", "jpeg", "webp", "tif", "tiff"];
    public static readonly string[] Lyrics = ["md", "txt", "rtf"];

    // Layout

    public static StackPanel Column(double gap, params IEnumerable<UIElement?> items) => Fill(new StackPanel(), new Thickness(0, 0, 0, gap), items);

    public static WrapPanel Row(params IEnumerable<UIElement?> items) => Fill(new WrapPanel(), new Thickness(0, 0, 8, 4), items);

    private static T Fill<T>(T panel, Thickness gap, IEnumerable<UIElement?> items) where T : Panel
    {
        foreach (var item in items.OfType<FrameworkElement>())
        {
            item.Margin = gap;
            if (panel is WrapPanel) item.VerticalAlignment = VerticalAlignment.Center;
            panel.Children.Add(item);
        }
        return panel;
    }

    /// <summary>The first part takes the room the others leave.</summary>
    public static DockPanel Spread(UIElement main, params UIElement?[] trailing)
    {
        var row = new DockPanel();
        foreach (var item in trailing.OfType<FrameworkElement>().Reverse())
        {
            item.Margin = new Thickness(8, 0, 0, 0);
            item.VerticalAlignment = VerticalAlignment.Center;
            DockPanel.SetDock(item, Dock.Right);
            row.Children.Add(item);
        }
        if (main is FrameworkElement first) first.VerticalAlignment = VerticalAlignment.Center;
        row.Children.Add(main);
        return row;
    }

    public static ScrollViewer Scroll(UIElement content) => new()
    {
        Content = content, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled
    };

    public static UIElement Section(string title, IEnumerable<UIElement?> rows, string? footer = null)
    {
        var body = Column(8, rows);
        if (footer is { Length: > 0 }) body.Children.Add(Note(footer));
        body.Margin = new Thickness(0, 0, 0, 10);
        return title.Length == 0 ? body : Column(6, Heading(title), body);
    }

    public static Expander Disclosure(string title, bool open, Action<bool> changed, params IEnumerable<UIElement?> rows)
    {
        var group = new Expander { Header = title, IsExpanded = open, Content = Pad(Column(8, rows), new Thickness(4, 8, 0, 0)) };
        group.Expanded += (_, e) => { if (e.OriginalSource == group) changed(true); };
        group.Collapsed += (_, e) => { if (e.OriginalSource == group) changed(false); };
        return group;
    }

    public static T Pad<T>(T element, Thickness margin) where T : FrameworkElement
    {
        element.Margin = margin;
        return element;
    }

    // Text

    public static TextBlock Text(string text) => new() { Text = text, TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center };

    public static TextBlock Heading(string text, double size = 14)
    {
        var heading = Text(text);
        (heading.FontSize, heading.FontWeight) = (size, FontWeights.SemiBold);
        return heading;
    }

    public static TextBlock Note(string text, bool warning = false)
    {
        var note = Text(text);
        note.FontSize = 12;
        note.SetResourceReference(TextBlock.ForegroundProperty, warning ? "SystemFillColorCautionBrush" : "TextFillColorSecondaryBrush");
        return note;
    }

    // Controls

    public static T Named<T>(T element, string name) where T : DependencyObject
    {
        AutomationProperties.SetName(element, name);
        return element;
    }

    public static T Hint<T>(T element, string text) where T : FrameworkElement
    {
        element.ToolTip = text;
        return element;
    }

    public static T Enable<T>(T element, bool enabled) where T : UIElement
    {
        element.IsEnabled = enabled;
        return element;
    }

    public static Button Button(string title, Action action, bool primary = false, bool enabled = true)
    {
        var button = new Button { Content = title, IsEnabled = enabled, Padding = new Thickness(11, 5, 11, 5) };
        if (primary) button.SetResourceReference(FrameworkElement.StyleProperty, "AccentButtonStyle");
        button.Click += (_, _) => action();
        return button;
    }

    /// <param name="glyph">A character of the Windows icon font.</param>
    public static Button Icon(string glyph, string name, Action action)
    {
        var button = Button("", action);
        button.Content = new TextBlock { Text = glyph, FontFamily = new FontFamily("Segoe Fluent Icons, Segoe MDL2 Assets"), FontSize = 14 };
        button.Padding = new Thickness(8, 6, 8, 6);
        return Hint(Named(button, name), name);
    }

    public static Button Menu(string glyph, string name, params (string Title, Action Action)[] items)
    {
        var menu = new ContextMenu();
        foreach (var (title, action) in items)
        {
            var item = new MenuItem { Header = title };
            item.Click += (_, _) => action();
            menu.Items.Add(item);
        }
        Button button = null!;
        button = Icon(glyph, name, () =>
        {
            menu.PlacementTarget = button;
            menu.Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom;
            menu.IsOpen = true;
        });
        return button;
    }

    public static CheckBox Toggle(string label, bool on, Action<bool> changed)
    {
        var box = new CheckBox { Content = Text(label), IsChecked = on };
        box.Click += (_, _) => changed(box.IsChecked == true);
        return Named(box, label);
    }

    public static ComboBox Choice(IEnumerable<(string Key, string Title)> values, string? selected, Action<string> changed)
    {
        var box = new ComboBox { DisplayMemberPath = "Value", SelectedValuePath = "Key", MinWidth = 90 };
        foreach (var (key, title) in values) box.Items.Add(KeyValuePair.Create(key, title));
        box.SelectedValue = selected;
        if (box.SelectedIndex < 0 && selected is null && box.Items.Count > 0) box.SelectedIndex = 0;
        box.SelectionChanged += (_, _) => { if (box.SelectedValue is string key) changed(key); };
        return box;
    }

    public static Grid Field(string label, FrameworkElement control)
    {
        var row = new Grid();
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.5, GridUnitType.Star) });
        var title = Pad(Text(label), new Thickness(0, 0, 8, 0));
        control.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(control, 1);
        row.Children.Add(title);
        row.Children.Add(Named(control, label));
        return row;
    }

    public static StackPanel Range(string label, double value, double low, double high, Func<double, string> format, Action<double> changed)
    {
        var shown = Text(format(value));
        var slider = Named(new Slider { Minimum = low, Maximum = high, Value = value, SmallChange = (high - low) / 100, LargeChange = (high - low) / 10, IsMoveToPointEnabled = true }, label);
        slider.ValueChanged += (_, e) =>
        {
            shown.Text = format(e.NewValue);
            changed(e.NewValue);
        };
        return Column(2, Spread(Text(label), shown), slider);
    }

    /// <summary>A number with a range. Text that is not such a number changes nothing.</summary>
    public static TextBox Number(double value, double low, double high, string format, Action<double> changed)
    {
        var box = new TextBox { Text = value.ToString(format, CultureInfo.CurrentCulture), MinWidth = 70 };
        box.TextChanged += (_, _) =>
        {
            if (double.TryParse(box.Text, NumberStyles.Float, CultureInfo.CurrentCulture, out var typed) && typed >= low && typed <= high) changed(typed);
        };
        return Hint(box, $"{low} to {high}");
    }

    public static Button Colour(string label, string hex, Action<string> changed)
    {
        var sample = new Border { Width = 46, Height = 18, CornerRadius = new CornerRadius(4), Background = new SolidColorBrush(Parse(hex)) };
        Button button = null!;
        button = Button("", () =>
        {
            if (PickColour(Window.GetWindow(button)!, Parse(hex)) is not { } colour) return;
            hex = $"#{colour.R:X2}{colour.G:X2}{colour.B:X2}";
            sample.Background = new SolidColorBrush(colour);
            changed(hex);
        });
        button.Content = sample;
        button.HorizontalAlignment = HorizontalAlignment.Left;
        return Named(button, label);
    }

    public static Color Parse(string? hex)
    {
        if (hex is { Length: 7 } && hex[0] == '#' && int.TryParse(hex.AsSpan(1), NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture, out var value))
            return Color.FromRgb((byte)(value >> 16), (byte)(value >> 8), (byte)value);
        return Colors.White;
    }

    // Asking

    public static string[] PickFiles(Window owner, string title, string[] extensions, bool several = false)
    {
        var kinds = string.Join(";", extensions.Select(kind => "*." + kind));
        var dialog = new OpenFileDialog { Title = title, Multiselect = several, Filter = kinds.Length == 0 ? "All files|*.*" : $"{title}|{kinds}|All files|*.*" };
        return dialog.ShowDialog(owner) == true ? dialog.FileNames : [];
    }

    public static string? PickFolder(Window owner, string title)
    {
        var dialog = new OpenFolderDialog { Title = title };
        return dialog.ShowDialog(owner) == true ? dialog.FolderName : null;
    }

    public static Window Panel(Window owner, string title, double width, double height) => new()
    {
        Owner = owner, Title = title, Width = width, Height = height, MinWidth = Math.Min(width, 420), MinHeight = Math.Min(height, 280),
        ShowInTaskbar = false, WindowStartupLocation = WindowStartupLocation.CenterOwner
    };

    /// <summary>Asks before something happens. Answers the index of the chosen action, or none.</summary>
    public static int? Ask(Window owner, string title, string text, params string[] actions) => Ask(owner, title, text.Length == 0 ? null : Text(text), actions);

    public static int? Ask(Window owner, string title, UIElement? content, params string[] actions)
    {
        var dialog = new Window
        {
            Owner = owner, Title = title, ShowInTaskbar = false, SizeToContent = SizeToContent.WidthAndHeight, MinWidth = 360, MaxWidth = 760,
            ResizeMode = ResizeMode.NoResize, WindowStartupLocation = WindowStartupLocation.CenterOwner
        };
        int? chosen = null;
        var buttons = Row(actions.Select((action, index) => (UIElement?)Button(action, () => { chosen = index; dialog.DialogResult = true; }, primary: index == 0)));
        var cancel = Button("Cancel", () => { });
        cancel.IsCancel = true;
        buttons.Children.Add(cancel);
        buttons.HorizontalAlignment = HorizontalAlignment.Right;
        ((Button)buttons.Children[0]).IsDefault = true;
        dialog.Content = Pad(Column(12, Heading(title, 17), content, buttons), new Thickness(20));
        dialog.ShowDialog();
        return chosen;
    }

    public static string? AskName(Window owner, string title, string proposed = "", UIElement? options = null)
    {
        var input = new TextBox { MaxLength = 80, MinWidth = 280, Text = proposed };
        input.Loaded += (_, _) => { input.Focus(); input.SelectAll(); };
        var name = Ask(owner, title, Column(8, Field("Name", input), options), "Save") is null ? "" : input.Text.Trim();
        return name.Length == 0 ? null : name;
    }

    /// <summary>The colour dialog that belongs to Windows.</summary>
    private static Color? PickColour(Window owner, Color start)
    {
        var custom = Marshal.AllocHGlobal(16 * sizeof(int));
        try
        {
            for (var index = 0; index < 16; index++) Marshal.WriteInt32(custom, index * sizeof(int), 0xFFFFFF);
            var request = new ChooseColour
            {
                Size = Marshal.SizeOf<ChooseColour>(), Owner = new WindowInteropHelper(owner).Handle, Custom = custom,
                Result = start.R | start.G << 8 | start.B << 16, Flags = 0x1 | 0x2 // start from this colour, show every control
            };
            return ChooseColorW(ref request) ? Color.FromRgb((byte)request.Result, (byte)(request.Result >> 8), (byte)(request.Result >> 16)) : null;
        }
        finally { Marshal.FreeHGlobal(custom); }
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ChooseColour
    {
        public int Size;
        public nint Owner, Instance;
        public int Result;
        public nint Custom;
        public int Flags;
        public nint Data, Hook, Template;
    }

    [DllImport("comdlg32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool ChooseColorW(ref ChooseColour request);

    // Words

    public static string Percent(double value) => $"{Math.Round(value * 100)}%";
    public static string Clock(double seconds)
    {
        var hundredths = (int)Math.Round(Math.Max(0, seconds) * 100);
        return $"{hundredths / 6000}:{hundredths / 100 % 60:00}.{hundredths % 100:00}";
    }
    public static string Title(string key) => CultureInfo.InvariantCulture.TextInfo.ToTitleCase(key.Replace('-', ' '));
}
