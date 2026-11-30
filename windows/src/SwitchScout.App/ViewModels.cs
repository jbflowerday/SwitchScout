using System.ComponentModel;
using System.Runtime.CompilerServices;
using System.Windows.Input;

namespace SwitchScout.App;

public enum Phase { Idle, Running, Done, Failed }

public enum RowKind { Normal, Heading, Note, Warning, Error, Good }

/// One line in a card: a label/value pair, or a full-width heading or note.
public sealed record RowVm(string Label, string? Value, RowKind Kind = RowKind.Normal, bool Mono = true)
{
    public string Display => string.IsNullOrEmpty(Value) ? "—" : Value!;
    public bool IsPair => Label.Length > 0 && (Kind is RowKind.Normal or RowKind.Good or RowKind.Error);
    public static RowVm Note(string text) => new("", text, RowKind.Note);
    public static RowVm Warn(string text) => new("", text, RowKind.Warning);
    public static RowVm Heading(string text) => new("", text, RowKind.Heading);
}

public abstract class Observable : INotifyPropertyChanged
{
    public event PropertyChangedEventHandler? PropertyChanged;
    protected void Raise([CallerMemberName] string? name = null) => PropertyChanged?.Invoke(this, new(name));
    protected bool Set<T>(ref T field, T value, [CallerMemberName] string? name = null)
    {
        if (EqualityComparer<T>.Default.Equals(field, value)) return false;
        field = value;
        Raise(name);
        return true;
    }
}

/// A card on the main window: title, status badge, optional button and text box, and rows.
public sealed class CardVm : Observable
{
    public CardVm(string title, string glyph) { Title = title; Glyph = glyph; }

    public string Title { get; }
    public string Glyph { get; }

    private Phase _phase;
    public Phase Phase { get => _phase; set => Set(ref _phase, value); }

    private IReadOnlyList<RowVm> _rows = Array.Empty<RowVm>();
    public IReadOnlyList<RowVm> Rows { get => _rows; set => Set(ref _rows, value); }

    public string? ActionLabel { get; init; }
    public ICommand? Action { get; init; }

    private bool _actionEnabled = true;
    public bool ActionEnabled { get => _actionEnabled; set => Set(ref _actionEnabled, value); }

    /// Optional text box (custom ping target, split-DNS name). Enter runs Action.
    public string? InputPlaceholder { get; init; }
    private string _input = "";
    public string Input { get => _input; set => Set(ref _input, value); }

    private string? _linkLabel;
    /// Optional hyperlink-style button under the rows (e.g. "Download Npcap").
    public string? LinkLabel { get => _linkLabel; set => Set(ref _linkLabel, value); }
    private ICommand? _linkAction;
    public ICommand? LinkAction { get => _linkAction; set => Set(ref _linkAction, value); }
}

public sealed class RelayCommand : ICommand
{
    private readonly Action<object?> _run;
    public RelayCommand(Action run) => _run = _ => run();
    public RelayCommand(Action<object?> run) => _run = run;
    public event EventHandler? CanExecuteChanged { add { } remove { } }
    public bool CanExecute(object? parameter) => true;
    public void Execute(object? parameter) => _run(parameter);
}
