using System.Windows;
using System.Windows.Controls;

namespace Protoke.Windows;

internal static class PresetNameDialog
{
    public static string? Ask(Window owner, string title)
    {
        var dialog = new Window
        {
            Owner = owner, Title = title, ShowInTaskbar = false, Width = 352,
            SizeToContent = SizeToContent.Height, ResizeMode = ResizeMode.NoResize,
            WindowStartupLocation = WindowStartupLocation.CenterOwner
        };
        var layout = new StackPanel { Margin = new Thickness(18) };
        var input = new TextBox { MaxLength = 48, Margin = new Thickness(0, 0, 0, 14) };
        layout.Children.Add(new Label { Content = "Preset _name", Target = input });
        layout.Children.Add(input);
        var actions = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        var save = new Button { Content = "Save", IsDefault = true, IsEnabled = false, Margin = new Thickness(0) };
        input.TextChanged += (_, _) => save.IsEnabled = !string.IsNullOrWhiteSpace(input.Text);
        save.Click += (_, _) => dialog.DialogResult = true;
        actions.Children.Add(new Button { Content = "Cancel", IsCancel = true });
        actions.Children.Add(save);
        layout.Children.Add(actions);
        dialog.Content = layout;
        dialog.Loaded += (_, _) => input.Focus();
        return dialog.ShowDialog() == true ? input.Text.Trim() : null;
    }
}
