// The packs' denominations written into the game's denomination table: FL_InteractiveObject.GetDenominations builds
// its bills map from a literal (EX_SetMap: tag -> MoneyValue(currency, ComplexValue(value, sub))) on every call;
// NewCurrencyCore added the packs' rows to its result from Lua on each of the thousands of calls a minute. Here the
// literal gets them once, in the core's order (packs by order and code, denominations as configured), after the
// game's own entries, so a denomination's position (the heaps' renderer index) is the same as before.
using System.Reflection;
using System.Text.Json;
using UAssetAPI;
using UAssetAPI.ExportTypes;
using UAssetAPI.Kismet.Bytecode;
using UAssetAPI.Kismet.Bytecode.Expressions;
using UAssetAPI.UnrealTypes;
using UAssetAPI.Unversioned;

static class Denoms
{
    const BindingFlags F = BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Instance;

    static IEnumerable<KismetExpression> Children(object o)
    {
        var values = o.GetType().GetFields(F).Select(x => x.GetValue(o))
            .Concat(o.GetType().GetProperties(BindingFlags.Public | BindingFlags.Instance)
                .Where(x => x.GetIndexParameters().Length == 0 && x.CanRead)
                .Select(x => { try { return x.GetValue(o); } catch { return null; } }));
        foreach (var v in values.Distinct())
        {
            if (v is KismetExpression k) yield return k;
            else if (v is System.Collections.IEnumerable list && v is not string)
                foreach (var x in list) if (x is KismetExpression kx) yield return kx;
        }
    }

    static IEnumerable<KismetExpression> All(KismetExpression e, int depth = 0)
    {
        if (e == null || depth > 64) yield break;
        yield return e;
        foreach (var c in Children(e)) foreach (var x in All(c, depth + 1)) yield return x;
    }

    // deep copy of an expression tree (fields holding expressions, arrays and lists of them are copied too)
    static T Clone<T>(T e) where T : KismetExpression
    {
        var copy = (T)typeof(object).GetMethod("MemberwiseClone", F)!.Invoke(e, null)!;
        foreach (var fi in e.GetType().GetFields(F))
        {
            var v = fi.GetValue(e);
            if (v is KismetExpression k) fi.SetValue(copy, Clone(k));
            else if (v is KismetExpression[] arr) fi.SetValue(copy, arr.Select(x => x == null ? null : Clone(x)).ToArray());
            else if (v is List<KismetExpression> lst) fi.SetValue(copy, lst.Select(x => x == null ? null : Clone(x)).ToList());
        }
        return copy;
    }

    static EX_SetMap CurrencyMap(UAsset asset)
    {
        var function = asset.Exports.OfType<FunctionExport>().Single(e => e.ObjectName.ToString() == "GetCurrencies");
        return function.ScriptBytecode.SelectMany(e => All(e)).OfType<EX_SetMap>()
            .Single(m => m.Elements.Any(x => All(x).OfType<EX_NameConst>()
                .Any(n => n.Value.ToString() == "Object.Property.Denomination.USD")));
    }

    static void AddCurrencies(UAsset asset, IReadOnlyDictionary<string, string> symbols)
    {
        if (symbols.Count == 0) return;
        var map = CurrencyMap(asset);
        var keyTemplate = map.Elements[^2];
        var rows = new List<KismetExpression>(map.Elements);
        var known = new HashSet<string>(map.Elements.SelectMany(x => All(x)).OfType<EX_NameConst>()
            .Select(n => n.Value.ToString()));
        foreach (var (currency, symbol) in symbols)
        {
            if (!known.Add(currency)) throw new Exception($"{currency} is already in the currency table");
            var key = Clone(keyTemplate);
            All(key).OfType<EX_NameConst>().Single().Value = FName.FromString(asset, currency);
            rows.Add(key);
            rows.Add(new EX_UnicodeStringConst { Value = symbol });
        }
        map.Elements = rows.ToArray();
    }

    public static void Run(string input, string usmapPath, string output, string jsonPath)
    {
        var usmap = Mappings.Load(usmapPath);
        var a = new UAsset(input, EngineVersion.VER_UE5_4, usmap);
        var f = a.Exports.OfType<FunctionExport>().Single(e => e.ObjectName.ToString() == "GetDenominations");
        if (f.ScriptBytecode == null) throw new Exception("GetDenominations: bytecode not parsed");
        var maps = f.ScriptBytecode.SelectMany(e => All(e)).OfType<EX_SetMap>()
            .Where(m => m.Elements.Any(x => All(x).OfType<EX_NameConst>().Any(n => n.Value.ToString() == "Object.Property.Denomination.USD.10")))
            .ToList();
        if (maps.Count != 1)
        {
            foreach (var e in f.ScriptBytecode.Take(3))
                Console.WriteLine(e.GetType().Name + ": " + string.Join(", ", All(e).Take(12).Select(x => x.GetType().Name + (x is EX_NameConst nc ? "=" + nc.Value : ""))));
            throw new Exception($"GetDenominations: the bills map found {maps.Count} times");
        }
        var map = maps[0];
        int before = map.Elements.Length / 2;
        var tplKey = map.Elements[^2];
        var tplValue = map.Elements[^1];
        var have = new HashSet<string>(map.Elements.SelectMany(x => All(x)).OfType<EX_NameConst>().Select(n => n.Value.ToString()));
        var list = new List<KismetExpression>(map.Elements);
        var doc = JsonDocument.Parse(File.ReadAllText(jsonPath));
        var symbols = new Dictionary<string, string>();
        int added = 0;
        foreach (var d in doc.RootElement.EnumerateArray())
        {
            string tag = d.GetProperty("tag").GetString()!, cur = d.GetProperty("currency").GetString()!;
            if (d.TryGetProperty("symbol", out var symbol))
            {
                string text = symbol.GetString() ?? throw new Exception($"{cur}: missing symbol");
                if (!symbols.TryAdd(cur, text) && symbols[cur] != text)
                    throw new Exception($"{cur}: inconsistent currency symbols");
            }
            if (have.Contains(tag)) throw new Exception($"{tag} is already in the game's table");
            var key = Clone(tplKey);
            var keyNames = All(key).OfType<EX_NameConst>().ToList();
            if (keyNames.Count != 1) throw new Exception("template key: expected one name");
            keyNames[0].Value = FName.FromString(a, tag);
            var value = Clone(tplValue);
            var names = All(value).OfType<EX_NameConst>().ToList();
            var ints = All(value).OfType<EX_IntConst>().ToList();
            var bytes = All(value).OfType<EX_ByteConst>().ToList();
            if (names.Count != 1 || ints.Count != 1 || bytes.Count != 1)
                throw new Exception($"template value: {names.Count} names, {ints.Count} ints, {bytes.Count} bytes");
            names[0].Value = FName.FromString(a, cur);
            ints[0].Value = d.GetProperty("value").GetInt32();     // ComplexValue.Value
            bytes[0].Value = (byte)d.GetProperty("sub").GetInt32(); // ComplexValue.SubValue (hundredths)
            list.Add(key);
            list.Add(value);
            added++;
        }
        map.Elements = list.ToArray();
        AddCurrencies(a, symbols);
        int sizeBefore = f.ScriptBytecodeSize;
        Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(output))!);
        a.Write(output);
        var check = new UAsset(output, EngineVersion.VER_UE5_4, usmap);
        var g = check.Exports.OfType<FunctionExport>().Single(e => e.ObjectName.ToString() == "GetDenominations");
        var m2 = g.ScriptBytecode.SelectMany(e => All(e)).OfType<EX_SetMap>()
            .Single(m => m.Elements.Any(x => All(x).OfType<EX_NameConst>().Any(n => n.Value.ToString() == "Object.Property.Denomination.USD.10")));
        var last = All(m2.Elements[^2]).OfType<EX_NameConst>().Single().Value.ToString();
        if (symbols.Count != 0)
        {
            var currencies = CurrencyMap(check);
            int start = currencies.Elements.Length - 2 * symbols.Count;
            int index = start;
            foreach (var (currency, symbol) in symbols)
            {
                if (All(currencies.Elements[index]).OfType<EX_NameConst>().Single().Value.ToString() != currency ||
                    currencies.Elements[index + 1] is not EX_UnicodeStringConst value || value.Value != symbol)
                    throw new Exception($"GetCurrencies: readback mismatch for {currency}");
                index += 2;
            }
            Console.WriteLine($"GetCurrencies: symbol table {start / 2} -> {currencies.Elements.Length / 2} entries");
        }
        Console.WriteLine($"GetDenominations: bills map {before} -> {m2.Elements.Length / 2} entries (+{added}), last {last}; " +
                          $"bytecode size {sizeBefore} -> {g.ScriptBytecodeSize}");
    }
}
