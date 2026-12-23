using System.Text.Json;

namespace Protoke.Engine;

/// <summary>Named JSON values, as the engine sends and takes them. A value it does not know is kept as it is.</summary>
public sealed class Settings : Dictionary<string, JsonElement>
{
    public Settings() { }
    public Settings(IEnumerable<KeyValuePair<string, JsonElement>> values) : base(values) { }

    public string? Text(string key) => TryGetValue(key, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() : null;
    public double? Number(string key) => TryGetValue(key, out var value) && value.ValueKind == JsonValueKind.Number ? value.GetDouble() : null;
    public bool? Flag(string key) => TryGetValue(key, out var value) && value.ValueKind is JsonValueKind.True or JsonValueKind.False ? value.GetBoolean() : null;
    public bool Is(string key) => Flag(key) == true;
    public JsonElement[] List(string key) => TryGetValue(key, out var value) && value.ValueKind == JsonValueKind.Array ? [.. value.EnumerateArray()] : [];
    public string[] Texts(string key) => [.. List(key).Where(item => item.ValueKind == JsonValueKind.String).Select(item => item.GetString()!)];
    public Settings? Fields(string key) => TryGetValue(key, out var value) ? From(value) : null;
    public Settings[] Rows(string key) => [.. List(key).Select(From).OfType<Settings>()];

    public static Settings? From(JsonElement value) => value.ValueKind != JsonValueKind.Object ? null
        : new(value.EnumerateObject().Select(field => KeyValuePair.Create(field.Name, field.Value)));

    public static JsonElement Value(object? value) => value is JsonElement ready ? ready : JsonSerializer.SerializeToElement(value);

    /// <summary>Sets a value, or removes it when there is none. Returns whether that changed anything.</summary>
    public bool Put(string key, object? value)
    {
        if (value is null) return Remove(key);
        var next = Value(value);
        if (TryGetValue(key, out var now) && JsonElement.DeepEquals(now, next)) return false;
        this[key] = next;
        return true;
    }

    public Settings Only(IEnumerable<string> keys) => new(keys.Distinct().Where(ContainsKey).Select(key => KeyValuePair.Create(key, this[key])));

    public Settings With(Settings other)
    {
        var merged = new Settings(this);
        foreach (var (key, value) in other) merged[key] = value;
        return merged;
    }

    public bool Matches(Settings other) => Count == other.Count && this.All(item => other.Same(item.Key, item.Value));
    public bool Same(string key, JsonElement? value) => TryGetValue(key, out var own) ? value is { } other && JsonElement.DeepEquals(own, other) : value is null;
    public JsonElement? Find(string key) => TryGetValue(key, out var value) ? value : null;
}
