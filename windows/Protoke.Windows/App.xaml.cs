using System.Windows;

namespace Protoke.Windows;

public partial class App : Application
{
    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        MainWindow = new StudioWindow(e.Args);
        MainWindow.Show();
    }
}
