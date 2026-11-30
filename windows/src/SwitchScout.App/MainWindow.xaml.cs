using System.ComponentModel;
using System.Windows;
using System.Windows.Media;

namespace SwitchScout.App;

public partial class MainWindow : Window
{
    private readonly AppModel _model;
    private HistoryWindow? _history;

    public MainWindow()
    {
        InitializeComponent();
        _model = new AppModel();
        DataContext = _model;
        _model.PropertyChanged += OnModelChanged;
        UpdateLinkDot();
        Closing += (_, _) => _model.Shutdown();
        ScheduleScreenshot();
    }

    /// `--screenshot <file.png> [seconds]` renders the window to a PNG after a delay and exits (for docs and checks).
    private void ScheduleScreenshot()
    {
        var args = Environment.GetCommandLineArgs();
        int i = Array.IndexOf(args, "--screenshot");
        if (i < 0 || i + 1 >= args.Length) return;
        var path = args[i + 1];
        double secs = i + 2 < args.Length && double.TryParse(args[i + 2], System.Globalization.CultureInfo.InvariantCulture, out var s) ? s : 8;
        var timer = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromSeconds(secs) };
        timer.Tick += async (_, _) =>
        {
            timer.Stop();
            // The live window shows the system backdrop (Mica) behind transparent panels, which a bitmap render
            // can't see, so give the root panel the Windows 11 base colour for the active theme while capturing.
            var root = (System.Windows.Controls.Panel)Content;
            bool dark = TryFindResource("TextFillColorPrimaryBrush") is SolidColorBrush t && t.Color.R > 128;
            root.Background = new SolidColorBrush(dark ? Color.FromRgb(0x20, 0x20, 0x20) : Color.FromRgb(0xF3, 0xF3, 0xF3));
            await Dispatcher.InvokeAsync(() => { }, System.Windows.Threading.DispatcherPriority.Render);
            var dpi = VisualTreeHelper.GetDpi(this);
            var bmp = new System.Windows.Media.Imaging.RenderTargetBitmap(
                (int)(root.ActualWidth * dpi.DpiScaleX), (int)(root.ActualHeight * dpi.DpiScaleY),
                dpi.PixelsPerInchX, dpi.PixelsPerInchY, PixelFormats.Pbgra32);
            bmp.Render(root);
            var enc = new System.Windows.Media.Imaging.PngBitmapEncoder();
            enc.Frames.Add(System.Windows.Media.Imaging.BitmapFrame.Create(bmp));
            using (var f = System.IO.File.Create(path)) enc.Save(f);
            Close();
        };
        timer.Start();
    }

    private void OnModelChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(AppModel.LinkUp)) UpdateLinkDot();
    }

    private void UpdateLinkDot() =>
        LinkDot.Fill = (Brush)FindResource(_model.LinkUp ? "GoodBrush" : "BadBrush");

    private void OpenHistory(object sender, RoutedEventArgs e)
    {
        if (_history is { IsLoaded: true }) { _history.Activate(); return; }
        _history = new HistoryWindow(_model.History) { Owner = this };
        _history.Show();
    }
}
