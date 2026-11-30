using System.Text.Json;

namespace SwitchScout.Core;

/// Saved port tests, kept newest first in a JSON file (by default %APPDATA%\SwitchScout\history.json).
public sealed class HistoryStore
{
    private static readonly JsonSerializerOptions Json = new() { WriteIndented = true };
    private readonly string? _path;

    public List<TestRecord> Records { get; private set; } = new();
    public event Action? Changed;

    public static string DefaultPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "SwitchScout", "history.json");

    /// `path` null keeps records in memory only.
    public HistoryStore(string? path)
    {
        _path = path;
        if (path is null || !File.Exists(path)) return;
        try { Records = JsonSerializer.Deserialize<List<TestRecord>>(File.ReadAllText(path), Json) ?? new(); }
        catch (JsonException) { File.Copy(path, path + ".corrupt", overwrite: true); }
    }

    public void Add(TestRecord r) { Records.Insert(0, r); Persist(); }

    public void Delete(IEnumerable<Guid> ids)
    {
        var set = ids.ToHashSet();
        Records.RemoveAll(r => set.Contains(r.Id));
        Persist();
    }

    public void SetLabel(Guid id, string label)
    {
        if (Records.FirstOrDefault(r => r.Id == id) is not { } r) return;
        r.Label = label;
        Persist();
    }

    private void Persist()
    {
        Changed?.Invoke();
        if (_path is null) return;
        Directory.CreateDirectory(Path.GetDirectoryName(_path)!);
        var tmp = _path + ".tmp";
        File.WriteAllText(tmp, JsonSerializer.Serialize(Records, Json));
        File.Move(tmp, _path, overwrite: true);
    }
}
