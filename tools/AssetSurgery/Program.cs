// Inspect and edit cooked (legacy-format) UE5.4 assets with UAssetAPI.
//   AssetSurgery inspect   <asset.uasset> <mappings.usmap>
//   AssetSurgery roundtrip <asset.uasset> <mappings.usmap> <out.uasset>
//   AssetSurgery variant <NS.uasset> <mappings.usmap> <out.uasset> <templateVisibility> <keepOthers 0|1> <visibilities a-b,c>
//     A renamed copy (named after <out.uasset>) with clones for the listed visibilities, with or without its own.
//   AssetSurgery add-renderers <NS.uasset> <mappings.usmap> <out.uasset> <templateVisibility> <firstNew> <count>
//     For every NiagaraEmitter: clone the mesh renderer whose RendererVisibility == templateVisibility
//     <count> times with RendererVisibility firstNew.., copy its load dependencies, append to the emitter.
using UAssetAPI;
using UAssetAPI.ExportTypes;
using UAssetAPI.PropertyTypes.Objects;
using UAssetAPI.PropertyTypes.Structs;
using UAssetAPI.UnrealTypes;
using UAssetAPI.Unversioned;

var mode = args[0];
if (mode == "schema")
{
    // AssetSurgery schema <mappings.usmap> <regex>: the classes and structs of the mappings whose name matches,
    // with their properties and types (game classes without a header dump)
    var u = new Usmap(args[1]);
    string T(UsmapPropertyData d) => d switch
    {
        UsmapStructData s => "struct " + s.StructType,
        UsmapArrayData a => d.Type + "<" + T(a.InnerType) + ">",
        UsmapMapData m => "map<" + T(m.InnerType) + ", " + T(m.ValueType) + ">",
        UsmapEnumData e => "enum " + e.Name,
        _ => d.Type.ToString()
    };
    var re = new System.Text.RegularExpressions.Regex(args[2]);
    foreach (var s in u.Schemas.Values.Where(s => re.IsMatch(s.Name)))
    {
        Console.WriteLine($"{s.Name} : {s.SuperType}");
        foreach (var p in s.Properties.Values.OrderBy(p => p.SchemaIndex))
            Console.WriteLine($"    {p.Name} : {T(p.PropertyData)}{(p.ArraySize > 1 ? " [" + p.ArraySize + "]" : "")}");
    }
    return;
}
var usmap = new Usmap(args[2]);
var asset = new UAsset(args[1], EngineVersion.VER_UE5_4, usmap);

void Dump(PropertyData p, string indent, int depth)
{
    var extra = p switch
    {
        ObjectPropertyData o => $" -> {o.Value?.Index} {(o.Value == null || o.Value.Index == 0 ? "" : o.Value.IsImport() ? o.Value.ToImport(asset).ObjectName.ToString() : o.Value.ToExport(asset).ObjectName.ToString())}",
        ArrayPropertyData a => $" [{a.Value?.Length}] of {a.ArrayType}",
        IntPropertyData i => $" = {i.Value}",
        _ => ""
    };
    Console.WriteLine($"{indent}{p.Name} : {p.PropertyType}{extra}");
    if (depth <= 0) return;
    if (p is StructPropertyData s) foreach (var c in s.Value) Dump(c, indent + "  ", depth - 1);
    if (p is ArrayPropertyData arr && arr.Value != null) foreach (var c in arr.Value.Take(arr.ArrayType.ToString() == "ObjectProperty" ? 20 : 3)) Dump(c, indent + "  ", depth - 1);
}

if (mode == "inspect")
{
    for (int i = 0; i < asset.Exports.Count; i++)
    {
        if (asset.Exports[i] is not NormalExport e) continue;
        var cls = e.GetExportClassType().ToString();
        var want = args.Length > 3 ? args[3] : "NiagaraEmitter";
        if (cls != want) continue;
        Console.WriteLine($"== export {i + 1} {e.ObjectName} ({cls}) outer {e.OuterIndex.Index} extras {e.Extras?.Length ?? 0} bytes, serial {e.SerialSize}");
        foreach (var p in e.Data) Dump(p, "  ", args.Length > 4 ? int.Parse(args[4]) : 3);
        break;
    }
}
else if (mode == "roundtrip")
{
    asset.Write(args[3]);
    foreach (var ext in new[] { ".uasset", ".uexp" })
    {
        var a = File.ReadAllBytes(Path.ChangeExtension(args[1], ext));
        var b = File.ReadAllBytes(Path.ChangeExtension(args[3], ext));
        Console.WriteLine($"{ext}: {(a.SequenceEqual(b) ? "IDENTICAL" : $"DIFFERENT ({a.Length} vs {b.Length})")}");
    }
}

else if (mode == "add-renderers" || mode == "variant")
{
    // add-renderers <NS.uasset> <usmap> <out.uasset> <templateVis> <firstNew> <count> [orphan]
    // variant <NS.uasset> <usmap> <out.uasset> <templateVis> <keepOthers 0|1> <visibilities: a-b,c,...>
    //   clones for the listed visibilities; keepOthers 0 drops the emitter's own renderers from its list (their
    //   exports stay, unreferenced); the package is renamed after the output file (name map and the system export)
    int templateVis = int.Parse(args[4]);
    var newVis = new List<int>();
    bool keepOthers = true, orphan = false;
    if (mode == "add-renderers")
    {
        int firstNew0 = int.Parse(args[5]), count0 = int.Parse(args[6]);
        for (int k = 0; k < count0; k++) newVis.Add(firstNew0 + k);
        // diagnostic: "orphan" adds the cloned exports but does not reference them from the emitter
        orphan = args.Length > 7 && args[7] == "orphan";
    }
    // variant ... [bare=<emitter>,<emitter>]: those emitters keep no renderer at all (their simulation stays; their
    // renderer exports stay, unreferenced). The inside of a pile of bills (emitter Insides) is hidden by the bills
    // around it; Currency Framework 1.20 draws its bill piles without it.
    var bare = new HashSet<string>();
    if (mode == "variant" && args.Length > 7 && args[7].StartsWith("bare="))
        foreach (var name in args[7].Substring(5).Split(',', StringSplitOptions.RemoveEmptyEntries)) bare.Add(name);
    if (mode != "add-renderers")
    {
        keepOthers = args[5] == "1";
        foreach (var part in args[6].Split(',', StringSplitOptions.RemoveEmptyEntries))
        {
            var ab = part.Split('-');
            int a = int.Parse(ab[0]), b = ab.Length > 1 ? int.Parse(ab[1]) : a;
            for (int v = a; v <= b; v++) newVis.Add(v);
        }
    }
    int firstNew = newVis.Count > 0 ? newVis.Min() : int.MaxValue, count = newVis.Count;
    uint Visibility(NormalExport e) => e.Data.OfType<UInt32PropertyData>().FirstOrDefault(p => p.Name.ToString() == "RendererVisibility")?.Value ?? 0;
    int emitters = 0, added = 0;
    var original = asset.Exports.ToList();
    for (int i = 0; i < original.Count; i++)
    {
        if (original[i] is not NormalExport emitter || emitter.GetExportClassType().ToString() != "NiagaraEmitter") continue;
        var versionData = (ArrayPropertyData)emitter.Data.First(p => p.Name.ToString() == "VersionData");
        var renderers = (ArrayPropertyData)((StructPropertyData)versionData.Value[0]).Value.First(p => p.Name.ToString() == "RendererProperties");
        if (bare.Contains(emitter.ObjectName.Value.Value))
        {
            Console.WriteLine($"{emitter.ObjectName}: no renderers (bare), {renderers.Value.Length} dropped");
            renderers.Value = new PropertyData[0];
            emitters++;
            continue;
        }
        var refs = renderers.Value.Cast<ObjectPropertyData>().ToList();
        var exportsOf = refs.Select(r => (NormalExport)r.Value.ToExport(asset)).ToList();
        var template = exportsOf.FirstOrDefault(e => Visibility(e) == templateVis)
            ?? throw new Exception($"{emitter.ObjectName}: no renderer with visibility {templateVis}");
        if (exportsOf.Any(e => newVis.Contains((int)Visibility(e)))) throw new Exception($"{emitter.ObjectName}: already patched");
        var templateIndex = FPackageIndex.FromExport(asset.Exports.IndexOf(template));
        int nextNumber = exportsOf.Max(e => e.ObjectName.Number) + 1;
        var list = keepOthers ? renderers.Value.ToList() : new List<PropertyData>();
        for (int k = 0; k < count; k++)
        {
            var clone = new NormalExport(asset, new byte[0])
            {
                ClassIndex = template.ClassIndex, SuperIndex = template.SuperIndex, TemplateIndex = template.TemplateIndex,
                OuterIndex = template.OuterIndex, ObjectFlags = template.ObjectFlags,
                ObjectName = new FName(asset, template.ObjectName.Value.Value, nextNumber + k),
                bForcedExport = template.bForcedExport, bNotForClient = template.bNotForClient, bNotForServer = template.bNotForServer,
                PackageGuid = template.PackageGuid, PackageFlags = template.PackageFlags,
                bNotAlwaysLoadedForEditorGame = template.bNotAlwaysLoadedForEditorGame, bIsAsset = template.bIsAsset,
                GeneratePublicHash = template.GeneratePublicHash, IsInheritedInstance = template.IsInheritedInstance,
                Extras = template.Extras?.ToArray() ?? new byte[0],
                SerializationBeforeSerializationDependencies = template.SerializationBeforeSerializationDependencies.ToList(),
                CreateBeforeSerializationDependencies = template.CreateBeforeSerializationDependencies.ToList(),
                SerializationBeforeCreateDependencies = template.SerializationBeforeCreateDependencies.ToList(),
                CreateBeforeCreateDependencies = template.CreateBeforeCreateDependencies.ToList(),
            };
            clone.Data = template.Data.Select(p => (PropertyData)p.Clone()).ToList();
            // NormalExport keeps serialization details outside Data (HasLeadingFourNullBytes,
            // SerializationControl, Operation, ObjectGuid); without them the clone is written 4 bytes
            // short and the engine crashes reading it.
            foreach (var f in typeof(NormalExport).GetFields(System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.DeclaredOnly))
                if (f.Name != "Data") f.SetValue(clone, f.GetValue(template));
            clone.Data.OfType<UInt32PropertyData>().First(p => p.Name.ToString() == "RendererVisibility").Value = (uint)newVis[k];
            asset.Exports.Add(clone);
            var cloneIndex = FPackageIndex.FromExport(asset.Exports.Count - 1);
            if (!orphan) list.Add(new ObjectPropertyData(renderers.Value[0].Name) { Value = cloneIndex });
            // every export that waits for the template (the emitter) also waits for the clone
            foreach (var other in asset.Exports.Take(original.Count))
                foreach (var deps in new[] { other.SerializationBeforeSerializationDependencies, other.CreateBeforeSerializationDependencies,
                                             other.SerializationBeforeCreateDependencies, other.CreateBeforeCreateDependencies })
                    if (!orphan && deps.Any(d => d.Index == templateIndex.Index)) deps.Add(cloneIndex);
            added++;
        }
        renderers.Value = list.ToArray();
        emitters++;
        Console.WriteLine($"{emitter.ObjectName}: template {template.ObjectName} (vis {templateVis}), +{count} renderers -> {renderers.Value.Length}");
    }
    if (mode == "variant")
    {
        // the package takes the output file's name: its path and the system export's name in the name map
        string oldName = Path.GetFileNameWithoutExtension(args[1]), newName = Path.GetFileNameWithoutExtension(args[3]);
        var names = asset.GetNameMapIndexList();
        for (int n = 0; n < names.Count; n++)
        {
            var v = names[n].Value;
            if (v == oldName) asset.SetNameReference(n, new FString(newName));
            else if (v.EndsWith("/" + oldName)) asset.SetNameReference(n, new FString(v.Substring(0, v.Length - oldName.Length) + newName));
        }
        foreach (var e in asset.Exports)
            if (e.ObjectName.Value.Value == oldName) e.ObjectName = new FName(asset, newName, e.ObjectName.Number);
        var fold = asset.FolderName?.Value;
        if (fold != null && fold.EndsWith("/" + oldName)) asset.FolderName = new FString(fold.Substring(0, fold.Length - oldName.Length) + newName);
        foreach (var imp in asset.Imports)
            if (imp.ObjectName.Value.Value.EndsWith(oldName)) Console.WriteLine($"import still named {imp.ObjectName.Value.Value}");
        Console.WriteLine($"package folder name: {fold} -> {asset.FolderName?.Value}");
    }
    asset.Write(args[3]);
    Console.WriteLine($"patched {emitters} emitters, added {added} renderers{(keepOthers ? "" : " (own renderers dropped)")} -> {args[3]}");
    var check = new UAsset(args[3], EngineVersion.VER_UE5_4, usmap);
    var sizes = check.Exports.Where(e => e.GetExportClassType().ToString() == "NiagaraMeshRendererProperties")
        .GroupBy(e => e.SerialSize).Select(g => $"{g.Count()}x{g.Key}B");
    Console.WriteLine($"re-read OK: {check.Exports.Count} exports; renderer sizes {string.Join(", ", sizes)}");
}

else if (mode == "summary")
{
    Console.WriteLine($"exports {asset.Exports.Count}, imports {asset.Imports.Count}, DependsMap {asset.DependsMap?.Count}, " +
        $"generations [{string.Join(", ", asset.Generations.Select(g => g.ExportCount + "/" + g.NameCount))}], names {asset.GetNameMapIndexList().Count}, " +
        $"preload deps total {asset.Exports.Sum(e => e.SerializationBeforeSerializationDependencies.Count + e.CreateBeforeSerializationDependencies.Count + e.SerializationBeforeCreateDependencies.Count + e.CreateBeforeCreateDependencies.Count)}");
    foreach (var i in new[] { 0, 3, 40, 41, 44, 45, asset.Exports.Count - 1 })
    {
        if (i >= asset.Exports.Count) continue;
        var e = asset.Exports[i];
        string L(List<FPackageIndex> l) => "[" + string.Join(",", l.Select(x => x.Index)) + "]";
        Console.WriteLine($"  #{i + 1} {e.ObjectName} outer {e.OuterIndex.Index} SbS{L(e.SerializationBeforeSerializationDependencies)} CbS{L(e.CreateBeforeSerializationDependencies)} SbC{L(e.SerializationBeforeCreateDependencies)} CbC{L(e.CreateBeforeCreateDependencies)}");
    }
}

else if (mode == "exports")
{
    var t = typeof(UAssetAPI.ExportTypes.Export);
    var members = t.GetFields().Select(f => f.Name).Concat(t.GetProperties().Select(q => q.Name)).ToList();
    Console.WriteLine("Export members: " + string.Join(", ", members));
    foreach (var i in args.Skip(3).Select(int.Parse))
    {
        var e = asset.Exports[i - 1];
        var vals = t.GetFields().Where(f => f.FieldType.IsPrimitive || f.FieldType == typeof(long) || f.FieldType == typeof(int))
            .Select(f => $"{f.Name}={f.GetValue(e)}");
        Console.WriteLine($"#{i} {e.ObjectName}: " + string.Join(" ", vals));
    }
}

else if (mode == "bytes")
{
    // raw serialized bytes of exports (from the .uexp) as hex, to compare clones with their template
    var uexp = File.ReadAllBytes(Path.ChangeExtension(args[1], ".uexp"));
    long headerSize = new FileInfo(args[1]).Length;
    foreach (var i in args.Skip(3).Select(int.Parse))
    {
        var e = asset.Exports[i - 1];
        var start = e.SerialOffset - headerSize;
        var bytes = uexp.Skip((int)start).Take((int)e.SerialSize).ToArray();
        Console.WriteLine($"#{i} {e.ObjectName} size {e.SerialSize}: {Convert.ToHexString(bytes)}");
        var zero = e is NormalExport ne ? ne.Data.Count(p => p.IsZero) : -1;
        Console.WriteLine($"     props {(e as NormalExport)?.Data.Count} zero-flagged {zero}");
    }
}

else if (mode == "values")
{
    // AssetSurgery values <asset.uasset> <mappings.usmap> <ExportClass>: every export of that class with all its
    // property values as "path = value" lines (enums, names, strings, numbers, bools, object references)
    void Walk(PropertyData p, string path)
    {
        var here = path + "." + p.Name;
        switch (p)
        {
            case StructPropertyData s: foreach (var c in s.Value) Walk(c, here); break;
            case ArrayPropertyData a:
                if (a.Value == null) break;
                for (int k = 0; k < a.Value.Length && k < 400; k++) Walk(a.Value[k], here + "[" + k + "]");
                break;
            case EnumPropertyData en: Console.WriteLine($"{here} = {en.Value}"); break;
            case NamePropertyData n: Console.WriteLine($"{here} = {n.Value}"); break;
            case StrPropertyData st: Console.WriteLine($"{here} = {st.Value}"); break;
            case BoolPropertyData b: Console.WriteLine($"{here} = {b.Value}"); break;
            case IntPropertyData i: Console.WriteLine($"{here} = {i.Value}"); break;
            case UInt32PropertyData u: Console.WriteLine($"{here} = {u.Value}"); break;
            case FloatPropertyData f: Console.WriteLine($"{here} = {f.Value}"); break;
            case ObjectPropertyData o:
                var target = o.Value == null || o.Value.Index == 0 ? "null" : o.Value.IsImport() ? o.Value.ToImport(asset).ObjectName.ToString() : o.Value.ToExport(asset).ObjectName.ToString();
                Console.WriteLine($"{here} -> {target}");
                break;
            case BytePropertyData: break;
            default: Console.WriteLine($"{here} : {p.PropertyType}"); break;
        }
    }
    for (int i = 0; i < asset.Exports.Count; i++)
    {
        if (asset.Exports[i] is not NormalExport e || e.GetExportClassType().ToString() != args[3]) continue;
        Console.WriteLine($"== export {i + 1} {e.ObjectName} ({args[3]})");
        foreach (var p in e.Data) Walk(p, e.ObjectName.ToString());
    }
}

else if (mode == "fields")
{
    foreach (var i in args.Skip(3).Select(int.Parse))
    {
        var e = asset.Exports[i - 1];
        Console.WriteLine($"#{i} {e.ObjectName} ({e.GetType().Name})");
        for (var t = e.GetType(); t != null && t != typeof(object); t = t.BaseType)
        {
            foreach (var f in t.GetFields(System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.DeclaredOnly))
            {
                var v = f.GetValue(e);
                var text = v is byte[] b ? $"byte[{b.Length}] {Convert.ToHexString(b.Take(16).ToArray())}" : v is System.Collections.ICollection c ? $"[{c.Count}]" : v?.ToString();
                Console.WriteLine($"   {t.Name}.{f.Name} = {text}");
            }
        }
    }
}
