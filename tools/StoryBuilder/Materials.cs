// The packs' bill and pack materials as cooked assets (build/materials/spec.json, tools/gen_materials.py):
//   textures  clones of the game's bill texture T_moneyEURO50 (BC1 1024x1024, 11 mip levels; tools/fill_textures.py
//             writes the pixels afterwards), one per side and UV side of every denomination;
//   materials one material instance per denomination, kind (bill, pack) and variant (normal, fake, rare): a child of
//             the game's material of that variant for the base denomination that sets only what NewCurrencyCore's
//             Lua set on its dynamic instances (the side texture, the UV texture, for packs the band colours);
//   FL_Visual Get Desired Bill/Pack Material: the game's map literal (built on every call) becomes a switch on the
//             tag name with the game's 14 denominations followed by the packs' ones.
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using UAssetAPI;
using UAssetAPI.ExportTypes;
using UAssetAPI.Kismet.Bytecode;
using UAssetAPI.Kismet.Bytecode.Expressions;
using UAssetAPI.PropertyTypes.Objects;
using UAssetAPI.PropertyTypes.Structs;
using UAssetAPI.UnrealTypes;
using UAssetAPI.Unversioned;

static class Materials
{
    static Usmap usmap;
    static string templates, output, root;

    public static void Run(string specPath, string usmapPath, string templatesDir, string outputDir)
    {
        usmap = Mappings.Load(usmapPath);
        templates = templatesDir;
        output = outputDir;
        var spec = JsonDocument.Parse(File.ReadAllText(specPath)).RootElement;
        root = spec.GetProperty("root").GetString();
        var textureTemplate = spec.GetProperty("textureTemplate").GetString();
        foreach (var t in spec.GetProperty("textures").EnumerateArray()) Texture(textureTemplate, t.GetProperty("name").GetString());

        var cases = new Dictionary<string, List<(string Tag, string[] Paths)>> { ["Bill"] = new(), ["Pack"] = new() };
        string[] suffixes = { "", "_Fake", "_Rare" };
        foreach (var d in spec.GetProperty("denoms").EnumerateArray())
        {
            string tag = d.GetProperty("tag").GetString(), code = d.GetProperty("code").GetString();
            int n = d.GetProperty("n").GetInt32();
            string side = d.GetProperty("base").GetString();
            string uv = d.GetProperty("uv").ValueKind == JsonValueKind.Null ? null : d.GetProperty("uv").GetString();
            foreach (var kind in cases.Keys)
            {
                var parents = d.GetProperty(kind.ToLowerInvariant()).EnumerateArray().Select(x => x.GetString()).ToArray();
                if (parents.Length != 3) throw new Exception($"{tag}: {kind} needs normal, fake and rare materials");
                var paths = new string[3];
                for (int v = 0; v < 3; v++)
                {
                    string name = $"{code}/MI_Money{kind}_{code}{n}{suffixes[v]}"; // no "_<digits>" at the end: FName would split it
                    MaterialInstance(parents[0], parents[v], name, side, uv,
                        kind == "Pack" ? Color(d, "tapeA") : null, kind == "Pack" ? Color(d, "tapeB") : null);
                    paths[v] = root + "/" + name;
                }
                cases[kind].Add((tag, paths));
            }
        }
        Visual(spec.GetProperty("visual").GetString(), cases);
    }

    static double[] Color(JsonElement d, string name) =>
        d.GetProperty(name).ValueKind == JsonValueKind.Null ? null : d.GetProperty(name).EnumerateArray().Select(x => x.GetDouble()).ToArray();

    // ------------------------------------------------------------------ helpers
    static UAsset Load(string rel) => new UAsset(Path.Combine(templates, rel + ".uasset"), EngineVersion.VER_UE5_4, usmap);

    // "/Game/Art/Money/MI_MoneyPack_EUR50.MI_MoneyPack_EUR50" -> ("/Game/Art/Money/MI_MoneyPack_EUR50", "MI_MoneyPack_EUR50")
    static (string Package, string Name) Split(string path)
    {
        int dot = path.LastIndexOf('.');
        string package = dot < 0 ? path : path.Substring(0, dot);
        return (package, package.Substring(package.LastIndexOf('/') + 1));
    }

    static string Rel(string package) => package.Substring("/Game/".Length);

    static FString Str(string s) => new FString(s, s.All(c => c < 128) ? Encoding.ASCII : Encoding.Unicode);

    static FName Name(UAsset a, string s)
    {
        a.AddNameReference(Str(s));
        return new FName(a, s);
    }

    // the package and its main export get the new path (/Game/... package and object name)
    static void Rename(UAsset a, string package)
    {
        var oldPackage = a.FolderName.Value;
        var oldName = oldPackage.Substring(oldPackage.LastIndexOf('/') + 1);
        string name = package.Substring(package.LastIndexOf('/') + 1);
        var names = a.GetNameMapIndexList();
        if (names.Any(x => x.Value == package || x.Value == name)) throw new Exception($"{package}: name already used");
        int renamed = 0;
        for (int i = 0; i < names.Count; i++)
        {
            if (names[i].Value == oldPackage) { a.SetNameReference(i, Str(package)); renamed++; }
            else if (names[i].Value == oldName) { a.SetNameReference(i, Str(name)); renamed++; }
        }
        if (renamed != 2) throw new Exception($"{oldPackage}: package and object names not found");
        a.FolderName = Str(package);
    }

    static void Save(UAsset a, string package)
    {
        var file = Path.Combine(output, Rel(package) + ".uasset");
        Directory.CreateDirectory(Path.GetDirectoryName(file));
        if (File.Exists(file)) throw new IOException($"{file} exists: use a fresh output directory");
        a.Write(file);
        var check = new UAsset(file, EngineVersion.VER_UE5_4, usmap);
        if (check.Exports.Count(e => e is RawExport) != a.Exports.Count(e => e is RawExport))
            throw new Exception($"{package}: exports unreadable after writing");
    }

    static NormalExport Main(UAsset a, string cls) =>
        a.Exports.OfType<NormalExport>().Single(e => e.GetExportClassType().ToString() == cls);

    static Import ImportAt(UAsset a, FPackageIndex index) =>
        index.IsImport() ? a.Imports[-index.Index - 1] : throw new Exception("not an import");

    // points an existing object import and its package import at another asset
    static void Retarget(UAsset a, FPackageIndex index, string package, string name)
    {
        var import = ImportAt(a, index);
        var outer = ImportAt(a, import.OuterIndex);
        if (outer.ClassName.ToString() != "Package") throw new Exception($"{import.ObjectName}: outer is not a package");
        import.ObjectName = Name(a, name);
        outer.ObjectName = Name(a, package);
    }

    // ------------------------------------------------------------------ textures
    static void Texture(string template, string name)
    {
        var a = Load(template);
        string package = root + "/" + name;
        Rename(a, package);
        var e = Main(a, "Texture2D");
        var guid = e.Data.OfType<StructPropertyData>().Single(p => p.Name.ToString() == "LightingGuid");
        var value = guid.Value.OfType<GuidPropertyData>().Single();
        value.Value = new Guid(MD5.HashData(Encoding.UTF8.GetBytes(package))); // unique and stable per texture
        Save(a, package);
    }

    // ------------------------------------------------------------------ material instances
    static string ParameterName(StructPropertyData entry) =>
        entry.Value.OfType<StructPropertyData>().Single(p => p.Name.ToString() == "ParameterInfo")
            .Value.OfType<NamePropertyData>().Single(p => p.Name.ToString() == "Name").Value.ToString();

    static ArrayPropertyData Parameters(NormalExport e, string name) =>
        e.Data.OfType<ArrayPropertyData>().SingleOrDefault(p => p.Name.ToString() == name);

    static void MaterialInstance(string donor, string parent, string name, string side, string uv, double[] tapeA, double[] tapeB)
    {
        var (donorPackage, _) = Split(donor);
        var a = Load(Rel(donorPackage));
        var e = Main(a, "MaterialInstanceConstant");
        if (e.Data.OfType<BoolPropertyData>().Any(p => p.Name.ToString() == "bHasStaticPermutationResource" && p.Value))
            throw new Exception($"{donor}: a template with its own static permutation");
        var parentRef = e.Data.OfType<ObjectPropertyData>().Single(p => p.Name.ToString() == "Parent");
        var textures = Parameters(e, "TextureParameterValues") ?? throw new Exception($"{donor}: no texture parameters");
        StructPropertyData Texture(string parameter) =>
            textures.Value.Cast<StructPropertyData>().SingleOrDefault(x => ParameterName(x) == parameter);
        FPackageIndex TextureImport(StructPropertyData entry) =>
            entry.Value.OfType<ObjectPropertyData>().Single(p => p.Name.ToString() == "ParameterValue").Value;
        var sideEntry = Texture("Money BaseColor") ?? throw new Exception($"{donor}: no side texture");
        var uvEntry = Texture("MoneyFactoryMark");
        if (uv != null && uvEntry == null) throw new Exception($"{donor}: no UV texture parameter");
        string oldSide = ImportAt(a, TextureImport(sideEntry)).ObjectName.ToString();
        string oldUv = uvEntry == null ? null : ImportAt(a, TextureImport(uvEntry)).ObjectName.ToString();

        string package = root + "/" + name;
        // New names are added, the donor's stay: the normal variant's parent is the donor itself, and UAssetAPI keeps
        // finding a renamed name map entry under its old text (an in-place rename made that parent the new material
        // itself, a cycle the game hung on while loading it, 2026-11-23).
        e.ObjectName = Name(a, package.Substring(package.LastIndexOf('/') + 1));
        a.FolderName = Str(package);
        Name(a, package);
        // the parent: the game's material of this variant (the donor itself for the normal one)
        var (parentPackage, parentName) = Split(parent);
        Retarget(a, parentRef.Value, parentPackage, parentName);

        // only what the Lua set on its dynamic instances; everything else comes from the parent
        string sideName = side.Substring(side.LastIndexOf('/') + 1);
        Retarget(a, TextureImport(sideEntry), root + "/" + side, sideName);
        var keepTextures = new List<PropertyData> { sideEntry };
        string uvName = null;
        if (uv != null)
        {
            uvName = uv.Substring(uv.LastIndexOf('/') + 1);
            Retarget(a, TextureImport(uvEntry), root + "/" + uv, uvName);
            keepTextures.Add(uvEntry);
        }
        textures.Value = textures.Value.Where(keepTextures.Contains).ToArray();
        var scalars = Parameters(e, "ScalarParameterValues");
        if (scalars != null) scalars.Value = Array.Empty<PropertyData>();
        var vectors = Parameters(e, "VectorParameterValues");
        if (vectors != null)
        {
            var keep = new List<PropertyData>();
            foreach (StructPropertyData v in vectors.Value)
            {
                double[] color = ParameterName(v) switch { "TapeColorA" => tapeA, "TapeColorB" => tapeB, _ => null };
                if (color == null) continue;
                var value = v.Value.OfType<StructPropertyData>().Single(p => p.Name.ToString() == "ParameterValue")
                    .Value.OfType<LinearColorPropertyData>().Single();
                value.Value = new FLinearColor((float)color[0], (float)color[1], (float)color[2], (float)color[3]);
                keep.Add(v);
            }
            vectors.Value = keep.ToArray();
        }
        if ((tapeA != null || tapeB != null) && (vectors == null || vectors.Value.Length != (tapeA != null ? 1 : 0) + (tapeB != null ? 1 : 0)))
            throw new Exception($"{donor}: band colour parameters missing");
        // texture streaming data names the textures the material samples
        var streaming = Parameters(e, "TextureStreamingData");
        if (streaming != null)
            foreach (StructPropertyData s in streaming.Value)
            {
                var texture = s.Value.OfType<NamePropertyData>().Single(p => p.Name.ToString() == "TextureName");
                if (texture.Value.ToString() == oldSide) texture.Value = Name(a, sideName);
                else if (uvName != null && texture.Value.ToString() == oldUv) texture.Value = Name(a, uvName);
            }
        var parentImport = ImportAt(a, parentRef.Value);
        if (parentImport.ObjectName.ToString() != parentName || ImportAt(a, parentImport.OuterIndex).ObjectName.ToString() != parentPackage)
            throw new Exception($"{name}: parent import is {ImportAt(a, parentImport.OuterIndex).ObjectName}.{parentImport.ObjectName}");
        Save(a, package);
        var check = new UAsset(Path.Combine(output, Rel(package) + ".uasset"), EngineVersion.VER_UE5_4, usmap);
        var written = Main(check, "MaterialInstanceConstant");
        var writtenParent = ImportAt(check, written.Data.OfType<ObjectPropertyData>().Single(p => p.Name.ToString() == "Parent").Value);
        if (written.ObjectName.ToString() != name.Substring(name.LastIndexOf('/') + 1) || writtenParent.ObjectName.ToString() != parentName ||
            ImportAt(check, writtenParent.OuterIndex).ObjectName.ToString() != parentPackage)
            throw new Exception($"{name}: written as {written.ObjectName} with parent {writtenParent.ObjectName}");
    }

    // ------------------------------------------------------------------ FL_Visual
    static string ObjectName(UAsset a, FPackageIndex index) =>
        index.Index < 0 ? a.Imports[-index.Index - 1].ObjectName.ToString()
        : index.Index > 0 ? a.Exports[index.Index - 1].ObjectName.ToString() : "";

    static FPackageIndex MaterialImport(UAsset a, string package)
    {
        string name = package.Substring(package.LastIndexOf('/') + 1);
        a.AddNameReference(Str(package));
        a.AddNameReference(Str(name));
        a.AddNameReference(Str("MaterialInstanceConstant"));
        a.Imports.Add(new Import("/Script/CoreUObject", "Package", new FPackageIndex(0), package, false, a));
        var outer = new FPackageIndex(-a.Imports.Count);
        a.Imports.Add(new Import("/Script/Engine", "MaterialInstanceConstant", outer, name, false, a));
        return new FPackageIndex(-a.Imports.Count);
    }

    static void Visual(string rel, Dictionary<string, List<(string Tag, string[] Paths)>> ours)
    {
        var a = Load(rel);
        foreach (var (kind, rows) in ours) Table(a, kind, rows);
        Save(a, "/Game/" + rel);
    }

    static void Table(UAsset a, string kind, List<(string Tag, string[] Paths)> ours)
    {
        var f = a.Exports.OfType<FunctionExport>().Single(x => x.ObjectName.ToString() == $"Get Desired {kind} Material");
        var original = f.ScriptBytecode ?? throw new InvalidOperationException($"{kind} material bytecode unavailable");
        var nodes = new List<KismetExpression>();
        uint offset = 0;
        foreach (var expr in original) expr.Visit(a, ref offset, (node, _) => nodes.Add(node));
        var map = original.OfType<EX_SetMap>().Single();
        if (map.Elements.Length != 28) throw new InvalidOperationException($"Unexpected vanilla {kind} material table size");
        var getter = original.OfType<EX_LetObj>().Single(let => let.AssignmentExpression is EX_SwitchValue);
        if (getter.VariableExpression is not EX_VariableBase result || (result.Variable.New?.Path.Single().ToString() ?? "") != "ReturnValue")
            throw new InvalidOperationException($"Unexpected {kind} material return value");
        EX_LocalVariable Input(string name) =>
            nodes.OfType<EX_LocalVariable>().First(term => (term.Variable.New?.Path.Single().ToString() ?? "") == name);
        var invalid = nodes.OfType<EX_ObjectConst>().Single(term => ObjectName(a, term.Value) == $"MI_Money{kind}_Invalid");
        var tagStruct = (EX_StructConst)map.Elements[0];
        if (ObjectName(a, tagStruct.Struct) != "GameplayTag") throw new InvalidOperationException($"Unexpected {kind} key type");
        var tagName = new EX_StructMemberContext
        {
            StructMemberExpression = new KismetPropertyPointer(new FFieldPath([FName.FromString(a, "TagName")], tagStruct.Struct)),
            StructExpression = Input("Denomination"),
        };
        KismetExpression Choose(KismetExpression[] v) =>
            Choice(Input("Rare"), v[2], Choice(Input("Fake"), v[1], v[0]));
        var cases = new List<FKismetSwitchCase>();
        var seen = new HashSet<string>();
        for (int i = 0; i < map.Elements.Length; i += 2)
        {
            var key = ((EX_StructConst)map.Elements[i]).Value.OfType<EX_NameConst>().Single();
            var value = ((EX_StructConst)map.Elements[i + 1]).Value.Cast<EX_ObjectConst>().ToArray();
            string first = ObjectName(a, value[0].Value);
            if (value.Length != 3 || !first.StartsWith($"MI_Money{kind}_", StringComparison.Ordinal) ||
                ObjectName(a, value[1].Value) != first + "_Fake" || ObjectName(a, value[2].Value) != first + "_Rare")
                throw new InvalidOperationException($"Unexpected {kind} material variants for {key.Value}");
            seen.Add(key.Value.ToString());
            cases.Add(new FKismetSwitchCase(key, 0, Choose(value)));
        }
        foreach (var (tag, paths) in ours)
        {
            if (!seen.Add(tag)) throw new InvalidOperationException($"{tag} is already in the {kind} table");
            a.AddNameReference(Str(tag));
            var key = new EX_NameConst { Value = new FName(a, tag) };
            cases.Add(new FKismetSwitchCase(key, 0, Choose(paths.Select(p => (KismetExpression)new EX_ObjectConst { Value = MaterialImport(a, p) }).ToArray())));
        }
        getter.AssignmentExpression = new EX_SwitchValue { IndexTerm = tagName, Cases = cases.ToArray(), DefaultTerm = invalid };
        f.ScriptBytecode = [getter, original.OfType<EX_Return>().Single(), original.OfType<EX_EndOfScript>().Single()];
        FinishSwitches(a, f.ScriptBytecode);
        Console.WriteLine($"Get Desired {kind} Material: {cases.Count - ours.Count} game and {ours.Count} pack denominations");
    }

    static EX_SwitchValue Choice(KismetExpression input, KismetExpression whenTrue, KismetExpression whenFalse) =>
        new() { IndexTerm = input, Cases = [new FKismetSwitchCase(new EX_True(), 0, whenTrue)], DefaultTerm = whenFalse };

    static uint Size(UAsset a, KismetExpression expression)
    {
        uint size = 0;
        expression.Visit(a, ref size, (_, _) => { });
        return size;
    }

    // StoryBuilder check-switches: every switch's stored offsets against the ones FinishSwitches computes
    public static void CheckSwitches(UAsset a)
    {
        foreach (var f in a.Exports.OfType<FunctionExport>())
        {
            if (f.ScriptBytecode == null) continue;
            var rows = new List<(KismetExpression, uint)>();
            uint offset = 0;
            foreach (var expr in f.ScriptBytecode) expr.Visit(a, ref offset, (node, position) => rows.Add((node, position)));
            int n = 0, bad = 0;
            foreach (var (operation, at) in rows)
            {
                if (operation is not EX_SwitchValue value) continue;
                n++;
                uint next = at + 7 + Size(a, value.IndexTerm);
                var want = new List<uint>();
                foreach (var item in value.Cases) { next += Size(a, item.CaseIndexValueTerm) + 4 + Size(a, item.CaseTerm); want.Add(next); }
                uint end = next + Size(a, value.DefaultTerm);
                var got = value.Cases.Select(c => c.NextOffset).ToList();
                if (!got.SequenceEqual(want) || value.EndGotoOffset != end)
                {
                    bad++;
                    if (bad <= 3) Console.WriteLine($"  {f.ObjectName} switch at {at}: stored [{string.Join(",", got)}] end {value.EndGotoOffset}, computed [{string.Join(",", want)}] end {end}");
                }
            }
            if (n > 0) Console.WriteLine($"{f.ObjectName}: {n} switches, {bad} differ");
        }
    }

    // the switch offsets (each case's next offset, the end) as the VM reads them
    static void FinishSwitches(UAsset a, KismetExpression[] code)
    {
        var rows = new List<(KismetExpression, uint)>();
        uint offset = 0;
        foreach (var expr in code) expr.Visit(a, ref offset, (node, position) => rows.Add((node, position)));
        foreach (var (operation, at) in rows)
        {
            if (operation is not EX_SwitchValue value) continue;
            uint next = at + 7 + Size(a, value.IndexTerm);
            for (int i = 0; i < value.Cases.Length; i++)
            {
                var item = value.Cases[i];
                next += Size(a, item.CaseIndexValueTerm) + 4 + Size(a, item.CaseTerm);
                value.Cases[i].NextOffset = next;
            }
            value.EndGotoOffset = next + Size(a, value.DefaultTerm);
        }
    }
}
