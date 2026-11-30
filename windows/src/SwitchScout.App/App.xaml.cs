using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;

namespace SwitchScout.App;

public partial class App : Application
{
}

/// Small attached behaviours: a placeholder for text boxes, and Enter-to-run.
public static class Behaviors
{
    public static readonly DependencyProperty PlaceholderProperty = DependencyProperty.RegisterAttached(
        "Placeholder", typeof(string), typeof(Behaviors), new PropertyMetadata(null, OnPlaceholderChanged));
    public static string? GetPlaceholder(DependencyObject o) => (string?)o.GetValue(PlaceholderProperty);
    public static void SetPlaceholder(DependencyObject o, string? v) => o.SetValue(PlaceholderProperty, v);

    private static void OnPlaceholderChanged(DependencyObject d, DependencyPropertyChangedEventArgs e)
    {
        if (d is not TextBox tb) return;
        void Update(object? s, EventArgs a)
        {
            if (string.IsNullOrEmpty(tb.Text) && GetPlaceholder(tb) is string p && p.Length > 0)
                tb.Background = new VisualBrush(new TextBlock { Text = p, Opacity = 0.5, Margin = new Thickness(10, 0, 0, 0),
                    Foreground = tb.Foreground, FontSize = tb.FontSize })
                { AlignmentX = AlignmentX.Left, AlignmentY = AlignmentY.Center, Stretch = Stretch.None };
            else tb.ClearValue(Control.BackgroundProperty);
        }
        tb.TextChanged -= Update;
        tb.TextChanged += Update;
        tb.Loaded += (s, a) => Update(s, a);
        Update(null, EventArgs.Empty);
    }

    public static readonly DependencyProperty EnterCommandProperty = DependencyProperty.RegisterAttached(
        "EnterCommand", typeof(ICommand), typeof(Behaviors), new PropertyMetadata(null, OnEnterChanged));
    public static ICommand? GetEnterCommand(DependencyObject o) => (ICommand?)o.GetValue(EnterCommandProperty);
    public static void SetEnterCommand(DependencyObject o, ICommand? v) => o.SetValue(EnterCommandProperty, v);

    private static void OnEnterChanged(DependencyObject d, DependencyPropertyChangedEventArgs e)
    {
        if (d is not TextBox tb) return;
        tb.KeyDown -= OnKey;
        tb.KeyDown += OnKey;
    }

    private static void OnKey(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter && sender is TextBox tb && GetEnterCommand(tb) is { } cmd) { cmd.Execute(null); e.Handled = true; }
    }
}
