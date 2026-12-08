// Offline inspection/export tool for Cash Cleaner Simulator's IoStore paks (CUE4Parse).
// Usage (common args: <paksDir> <mappings.usmap> <oo2core.dll>):
//   list   <common> <assetRegex>                 list .uasset files whose name matches
//   export <common> <assetRegex> <outDir>        export matching Texture2D assets to PNG
//   json   <common> <pathRegex>  <outDir>        dump matching packages (full path regex) as JSON
//   names  <common> <pathRegex>  <nameRegex>     print packages whose name map contains matching names
//   files  <common> <pathRegex>                  list any file (ini, uasset, ...) whose full path matches
//   cat    <common> <exactPath>  <outFile>       save a raw file (e.g. an .ini) from the paks
//   mesh   <common> <assetRegex> <outDir>        StaticMesh LOD0 as text: per section its material index and
//                                                triangles, per vertex position and UV channels
// assetRegex is matched against the file name without extension; pathRegex against the full path.
// All regexes are case-insensitive.
using System.Text.RegularExpressions;
using CUE4Parse.Compression;
using CUE4Parse.Encryption.Aes;
using CUE4Parse.FileProvider;
using CUE4Parse.MappingsProvider.Usmap;
using CUE4Parse.UE4.Assets.Exports.Texture;
using CUE4Parse.UE4.Assets.Exports.StaticMesh;
using CUE4Parse.UE4.IO.Objects;
using CUE4Parse.UE4.Assets;
using CUE4Parse.UE4.Objects.Core.Misc;
using CUE4Parse.UE4.Versions;
using CUE4Parse_Conversion;
using CUE4Parse_Conversion.Options;
using CUE4Parse_Conversion.Textures;
using Newtonsoft.Json;

if (args.Length < 5)
{
    Console.Error.WriteLine("usage: list|export|json|names|files|cat <paksDir> <mappings.usmap> <oo2core.dll> <regex|path> [outDir|nameRegex|outFile]");
    return 2;
}
var mode = args[0];
var paks = args[1];
var usmap = args[2];
var oodle = args[3];
var arg4 = args[4];
var arg5 = args.Length > 5 ? args[5] : null;
var rx = new Regex(arg4, RegexOptions.IgnoreCase);

OodleHelper.Initialize(oodle);
var provider = new DefaultFileProvider(paks, SearchOption.TopDirectoryOnly, new VersionContainer(EGame.GAME_UE5_4));
provider.MappingsContainer = new FileUsmapTypeMappingsProvider(usmap);
provider.ReadScriptData = mode == "json"; // include Blueprint bytecode in JSON dumps
provider.Initialize();
provider.SubmitKey(new FGuid(), new FAesKey(new byte[32]));
provider.PostMount();

var failures = 0;
switch (mode)
{
    case "files":
        foreach (var k in provider.Files.Keys.Where(k => rx.IsMatch(k)).OrderBy(k => k, StringComparer.OrdinalIgnoreCase))
            Console.WriteLine(k);
        return 0;
    case "struct":
    {
        var types = provider.MappingsForGame!.Types;
        foreach (var (name, type) in types.Where(t => rx.IsMatch(t.Key)).OrderBy(t => t.Key))
        {
            Console.WriteLine($"struct {name} : {type.SuperType ?? "-"}");
            foreach (var p in type.Properties.Values.OrderBy(p => p.Index))
                Console.WriteLine($"    [{p.Index}] {p.Name} : {p.MappingType.Type}{(p.MappingType.StructType != null ? "<" + p.MappingType.StructType + ">" : "")}{(p.MappingType.InnerType != null ? "<" + p.MappingType.InnerType.Type + (p.MappingType.InnerType.StructType != null ? ":" + p.MappingType.InnerType.StructType : "") + ">" : "")}{(p.MappingType.ValueType != null ? "->" + p.MappingType.ValueType.Type + (p.MappingType.ValueType.StructType != null ? ":" + p.MappingType.ValueType.StructType : "") : "")}");
        }
        return 0;
    }
    case "cat":
    {
        var bytes = provider.SaveAsset(arg4);
        Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(arg5!))!);
        File.WriteAllBytes(arg5!, bytes);
        Console.WriteLine($"saved {bytes.Length} bytes -> {arg5}");
        return 0;
    }
}

bool ByName(string k) => rx.IsMatch(Path.GetFileNameWithoutExtension(k));
bool ByPath(string k) => rx.IsMatch(k);
var selector = mode is "list" or "export" or "mesh" ? (Func<string, bool>)ByName : ByPath;
var files = provider.Files.Keys
    .Where(k => k.EndsWith(".uasset", StringComparison.OrdinalIgnoreCase) || k.EndsWith(".umap", StringComparison.OrdinalIgnoreCase))
    .Where(selector)
    .OrderBy(k => k, StringComparer.OrdinalIgnoreCase)
    .ToList();
Console.WriteLine($"matched {files.Count} packages");
var nameRx = mode == "names" ? new Regex(arg5!, RegexOptions.IgnoreCase) : null;

foreach (var file in files)
{
    if (mode == "list") { Console.WriteLine(file); continue; }
    try
    {
        var package = provider.LoadPackage(file);
        switch (mode)
        {
            case "names":
            {
                var hits = package.NameMap.Select(n => n.Name).Where(n => n != null && nameRx!.IsMatch(n)).Distinct().ToList();
                if (hits.Count > 0) Console.WriteLine($"{file}: {string.Join(", ", hits)}");
                break;
            }
            case "json":
            {
                var json = JsonConvert.SerializeObject(package.GetExports(), Formatting.Indented);
                var target = Path.Combine(arg5!, Path.ChangeExtension(file, ".json").Replace('/', Path.DirectorySeparatorChar));
                Directory.CreateDirectory(Path.GetDirectoryName(target)!);
                File.WriteAllText(target, json);
                Console.WriteLine($"OK   {file} -> {target}");
                break;
            }
            case "mesh":
                foreach (var export in package.GetExports())
                {
                    if (export is not UStaticMesh sm) continue;
                    var lod = sm.RenderData!.LODs[0];
                    var w = new System.Text.StringBuilder();
                    var verts = lod.PositionVertexBuffer!.Verts;
                    var uvs = lod.VertexBuffer!.UV;
                    var inv = System.Globalization.CultureInfo.InvariantCulture;
                    w.AppendLine($"mesh {sm.Name} vertices {verts.Length} uvChannels {lod.VertexBuffer.NumTexCoords}");
                    for (var i = 0; i < verts.Length; i++)
                    {
                        var v = verts[i];
                        var line = string.Format(inv, "v {0} {1:R} {2:R} {3:R}", i, v.X, v.Y, v.Z);
                        foreach (var uv in uvs[i].UV) line += string.Format(inv, " | {0:R} {1:R}", uv.U, uv.V);
                        w.AppendLine(line);
                    }
                    var idx = lod.IndexBuffer!;
                    foreach (var section in lod.Sections)
                    {
                        w.AppendLine($"section material {section.MaterialIndex} first {section.FirstIndex} triangles {section.NumTriangles}");
                        for (var t = 0; t < section.NumTriangles; t++)
                        {
                            var b = section.FirstIndex + t * 3;
                            w.AppendLine($"t {idx[b]} {idx[b + 1]} {idx[b + 2]}");
                        }
                    }
                    var target = Path.Combine(arg5!, sm.Name + ".mesh.txt");
                    Directory.CreateDirectory(arg5!);
                    File.WriteAllText(target, w.ToString());
                    Console.WriteLine($"OK   {file} -> {target} ({verts.Length} vertices)");
                }
                break;
            case "export":
                foreach (var export in package.GetExports())
                {
                    if (export is not UTexture2D texture) continue;
                    var decoded = texture.Decode();
                    if (decoded == null) { Console.WriteLine($"SKIP {file}: cannot decode {texture.Format}"); continue; }
                    var bytes = decoded.Encode(ETextureFormat.Png, false, out var ext);
                    var target = Path.Combine(arg5!, Path.GetFileNameWithoutExtension(file) + "." + ext);
                    Directory.CreateDirectory(Path.GetDirectoryName(target)!);
                    File.WriteAllBytes(target, bytes);
                    Console.WriteLine($"OK   {file} -> {target} ({decoded.Width}x{decoded.Height}, {texture.Format})");
                }
                break;
        }
    }
    catch (Exception e)
    {
        failures++;
        Console.WriteLine($"FAIL {file}: {e.GetType().Name}: {e.Message}");
    }
}
return failures == 0 ? 0 : 1;
