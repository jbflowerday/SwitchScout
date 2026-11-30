using System.IO;
using System.Windows;
using System.Windows.Input;
using Microsoft.Win32;
using SwitchScout.Core;

namespace SwitchScout.App;

/// Saved results: table, per-result report, rename, CSV export, copy and delete.
/// Ported from HistoryView in macos/Sources/SwitchScout/MoreViews.swift.
public partial class HistoryWindow : Window
{
    public sealed record Row(TestRecord Record)
    {
        public string Date => Record.Date.ToString("g");
        public string Label => Record.Label.Length == 0 ? "—" : Record.Label;
        public string Switch => Record.SwitchInfo?.SystemName ?? "—";
        public string Port => Record.SwitchInfo?.PortId ?? "—";
        public string Vlan => Record.SwitchInfo?.UntaggedVlan?.ToString() ?? "—";
        public string IPv4 => Record.IP.IPv4.FirstOrDefault()?.Address ?? "—";
        public bool HasWarnings => Record.Warnings.Count > 0;
        public string WarningText => string.Join("\n", Record.Warnings);
    }

    private readonly HistoryStore _store;

    public HistoryWindow(HistoryStore store)
    {
        InitializeComponent();
        _store = store;
        _store.Changed += Reload;
        Closed += (_, _) => _store.Changed -= Reload;
        Reload();
    }

    private List<TestRecord> Selected => Grid.SelectedItems.Cast<Row>().Select(r => r.Record).ToList();

    private void Reload()
    {
        var keep = Selected.Select(r => r.Id).ToHashSet();
        var rows = _store.Records.Select(r => new Row(r)).ToList();
        Grid.ItemsSource = rows;
        foreach (var r in rows.Where(r => keep.Contains(r.Record.Id))) Grid.SelectedItems.Add(r);
        OnSelection(null, null);
    }

    private void OnSelection(object? sender, EventArgs? e)
    {
        var sel = Selected;
        bool one = sel.Count == 1;
        ReportBox.Visibility = RenameBar.Visibility = one ? Visibility.Visible : Visibility.Collapsed;
        Empty.Visibility = one ? Visibility.Collapsed : Visibility.Visible;
        Empty.Text = _store.Records.Count == 0 ? "No saved results yet.\nPress Ctrl+S in the main window to save one."
            : sel.Count == 0 ? "Select a result to see its report." : $"{sel.Count} results selected";
        if (one) { ReportBox.Text = Report.Text(sel[0]); LabelBox.Text = sel[0].Label; }
        ExportButton.IsEnabled = _store.Records.Count > 0;
        ExportButton.Content = sel.Count > 0 ? "Export Selected (CSV)" : "Export All (CSV)";
        CopyButton.IsEnabled = DeleteButton.IsEnabled = sel.Count > 0;
    }

    private void Rename(object sender, RoutedEventArgs e)
    {
        if (Selected is [var r]) _store.SetLabel(r.Id, LabelBox.Text.Trim());
    }

    private void OnLabelKey(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter) Rename(sender, e);
    }

    private void OnGridKey(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Delete) Delete(sender, e);
    }

    private void Delete(object sender, RoutedEventArgs e)
    {
        var ids = Selected.Select(r => r.Id).ToList();
        if (ids.Count == 0) return;
        if (MessageBox.Show(this, $"Delete {ids.Count} saved result{(ids.Count == 1 ? "" : "s")}?", "SwitchScout",
                MessageBoxButton.OKCancel, MessageBoxImage.Warning) != MessageBoxResult.OK) return;
        _store.Delete(ids);
    }

    private void Copy(object sender, RoutedEventArgs e) =>
        Clipboard.SetText(string.Join(Environment.NewLine + Environment.NewLine, Selected.Select(Report.Text)));

    private void ExportCsv(object sender, RoutedEventArgs e)
    {
        var set = Selected.Count > 0 ? Selected : _store.Records;
        var dlg = new SaveFileDialog
        {
            FileName = $"SwitchScout Results {DateTime.Now:yyyy-MM-dd}.csv",
            Filter = "CSV file (*.csv)|*.csv",
        };
        if (dlg.ShowDialog(this) == true) File.WriteAllText(dlg.FileName, Report.Csv(set), new System.Text.UTF8Encoding(true));
    }
}
