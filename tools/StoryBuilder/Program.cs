// StoryBuilder: makes the cooked (legacy format) assets of the NewCurrencyRUB story from game templates.
//   StoryBuilder build <spec.json> <mappings.usmap> <templates Content dir> <output Content dir>
//   StoryBuilder inspect <asset.uasset> <mappings.usmap> [depth]
//   StoryBuilder api <TypeName>              reflection helper for UAssetAPI types
using System.Reflection;
using UAssetAPI;
using UAssetAPI.ExportTypes;
using UAssetAPI.PropertyTypes.Objects;
using UAssetAPI.PropertyTypes.Structs;
using UAssetAPI.UnrealTypes;
using UAssetAPI.Unversioned;

var mode = args[0];

if (mode == "api")
{
    var t = typeof(UAsset).Assembly.GetTypes().First(x => x.Name == args[1]);
    foreach (var c in t.GetConstructors()) Console.WriteLine("ctor(" + string.Join(", ", c.GetParameters().Select(p => p.ParameterType.Name + " " + p.Name)) + ")");
    foreach (var f in t.GetFields(BindingFlags.Public | BindingFlags.Instance | BindingFlags.Static)) Console.WriteLine($"field {f.FieldType.Name} {f.Name}");
    foreach (var p in t.GetProperties(BindingFlags.Public | BindingFlags.Instance)) Console.WriteLine($"prop {p.PropertyType.Name} {p.Name}");
    foreach (var m in t.GetMethods(BindingFlags.Public | BindingFlags.Instance | BindingFlags.Static | BindingFlags.DeclaredOnly))
        Console.WriteLine($"method {m.ReturnType.Name} {m.Name}(" + string.Join(", ", m.GetParameters().Select(p => p.ParameterType.Name + " " + p.Name)) + ")");
    return;
}

if (mode == "build")
{
    Builder.Run(args[1], args[2], args[3], args[4]);
    return;
}

if (mode == "denoms")
{
    // StoryBuilder denoms <FL_InteractiveObject.uasset> <mappings.usmap> <out.uasset> <denoms.json>
    // The bills map literal of FL_InteractiveObject.GetDenominations (denomination tag -> money value) gets the packs'
    // denominations appended, each a copy of the game's last entry with its tag, currency and amount.
    // When supplied, the same input's currency symbols extend GetCurrencies.
    Denoms.Run(args[1], args[2], args[3], args[4]);
    return;
}

if (mode == "materials")
{
    // StoryBuilder materials <spec.json> <mappings.usmap> <templates Content dir> <output Content dir>
    // The packs' textures, material instances and FL_Visual's material tables (tools/build_materials.sh).
    Materials.Run(args[1], args[2], args[3], args[4]);
    return;
}

if (mode is "perf-pack" or "perf-orders" or "perf-pack-init" or "perf-coin-roll" or "parallel-coin-roll" or "perf-pack-batch" or "perf-pack-wet" or "perf-stack-wet" or "perf-inventory-hints" or "rewrite" or "bytecode-size" or "dump-code")
{
    PerformanceBlueprints.Run(mode, args[1], args[2], args[3]);
    return;
}

var usmap = Mappings.Load(args[2]);
var asset = new UAsset(args[1], EngineVersion.VER_UE5_4, usmap);

if (mode == "check-switches") { Materials.CheckSwitches(asset); return; }

if (mode == "inspect")
{
    int depth = args.Length > 3 ? int.Parse(args[3]) : 6;
    Console.WriteLine($"FolderName {asset.FolderName}");
    Console.WriteLine("names: " + string.Join(" | ", asset.GetNameMapIndexList().Select(n => n.ToString())));
    Console.WriteLine("soft packages: " + string.Join(", ", new string[0]));
    Console.WriteLine("soft object paths: " + string.Join(", ", asset.SoftObjectPathList?.Select(s => s.AssetPath.PackageName + "." + s.AssetPath.AssetName) ?? new string[0]));
    for (int i = 0; i < asset.Imports.Count; i++) Console.WriteLine($"import {-(i + 1)} {asset.Imports[i].ClassName} {asset.Imports[i].ObjectName} outer {asset.Imports[i].OuterIndex.Index}");
    for (int i = 0; i < asset.Exports.Count; i++)
    {
        var e = asset.Exports[i];
        Console.WriteLine($"== export {i + 1} {e.ObjectName} ({e.GetExportClassType()}) {e.GetType().Name} outer {e.OuterIndex.Index} serial {e.SerialSize} extras {(e as NormalExport)?.Extras?.Length}");
        string L(List<FPackageIndex> l) => "[" + string.Join(",", l.Select(x => x.Index)) + "]";
        Console.WriteLine($"   deps SbS{L(e.SerializationBeforeSerializationDependencies)} CbS{L(e.CreateBeforeSerializationDependencies)} SbC{L(e.SerializationBeforeCreateDependencies)} CbC{L(e.CreateBeforeCreateDependencies)}");
        if (e is NormalExport n) foreach (var p in n.Data) Dump.Prop(asset, p, "  ", depth);
        if (e is RawExport raw)
        {
            Console.WriteLine("  raw bytes: " + BitConverter.ToString(raw.Data));
            try
            {
                var ne = raw.ConvertToChildExport<NormalExport>();
                using var reader = new AssetBinaryReader(new MemoryStream(raw.Data), asset);
                ne.Read(reader, raw.Data.Length);
                foreach (var p in ne.Data) Dump.Prop(asset, p, "  parsed ", depth);
            }
            catch (Exception ex) { Console.WriteLine("  parse error: " + ex.GetType().Name + ": " + ex.Message + "\n" + ex.StackTrace?.Split('\n').Take(6).Aggregate((a, b) => a + "\n" + b)); }
        }
    }
}

static class Mappings
{
    // The game's Blueprint classes used inside the story assets add no serialized properties of their
    // own; UE4SS's usmap only has native classes, so they get a schema that just names the parent.
    public static readonly Dictionary<string, string> BlueprintParents = new()
    {
        ["BP_QuestObjective_ProvideMoneyValue_C"] = "QuestObjective_ProvideMoneyValue",
        ["BP_QuestReward_CryptoCurrency_C"] = "QuestReward_CryptoCurrency",
        ["BP_QuestReward_Reputation_C"] = "QuestReward_Reputation",
        ["BP_QuestActivity_SortPounds_C"] = "QuestActivityRoutes",
    };

    public static Usmap Load(string path)
    {
        var usmap = new Usmap(path);
        foreach (var (bp, parent) in BlueprintParents)
            if (!usmap.Schemas.ContainsKey(bp))
                usmap.Schemas[bp] = new UsmapSchema(bp, parent, 0, new System.Collections.Concurrent.ConcurrentDictionary<int, UsmapProperty>(), false, null, false);
        return usmap;
    }
}

static class Dump
{
    public static void Prop(UAsset asset, PropertyData p, string indent, int depth)
    {
        string extra = p switch
        {
            ObjectPropertyData o => $" -> {o.Value?.Index}",
            SoftObjectPropertyData s => $" = {s.Value.AssetPath.PackageName}.{s.Value.AssetPath.AssetName}",
            ArrayPropertyData a => $" [{a.Value?.Length}] of {a.ArrayType}",
            MapPropertyData m => $" {{{m.Value?.Count}}} {m.KeyType}->{m.ValueType}",
            IntPropertyData i => $" = {i.Value}",
            FloatPropertyData f => $" = {f.Value}",
            BoolPropertyData b => $" = {b.Value}",
            NamePropertyData nm => $" = {nm.Value}",
            EnumPropertyData en => $" = {en.Value}",
            BytePropertyData by => $" = {by.EnumValue}/{by.Value}",
            TextPropertyData t => $" = [{t.HistoryType}] ns '{t.Namespace}' key '{t.Value}' inv '{t.CultureInvariantString}'",
            StrPropertyData st => $" = {st.Value}",
            GameplayTagContainerPropertyData g => " = " + string.Join(", ", g.Value.Select(x => x.ToString())),
            _ => ""
        };
        Console.WriteLine($"{indent}{p.Name} : {p.PropertyType} ({p.GetType().Name}){extra}");
        if (depth <= 0) return;
        if (p is StructPropertyData s2) foreach (var c in s2.Value) Prop(asset, c, indent + "  ", depth - 1);
        if (p is ArrayPropertyData arr && arr.Value != null) foreach (var c in arr.Value.Take(4)) Prop(asset, c, indent + "  ", depth - 1);
        if (p is MapPropertyData map && map.Value != null)
            foreach (var kv in map.Value) { Prop(asset, kv.Key, indent + "  k ", depth - 1); Prop(asset, kv.Value, indent + "  v ", depth - 1); }
    }
}
