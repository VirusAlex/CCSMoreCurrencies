// Builder: clones the game's story assets (dialogue, quest preset, client, avatar texture) into new
// packages under the spec's contentRoot and fills them from build/story/spec.json (tools/gen_story_spec.py).
using System.Text;
using System.Text.Json;
using UAssetAPI;
using UAssetAPI.ExportTypes;
using UAssetAPI.PropertyTypes.Objects;
using UAssetAPI.PropertyTypes.Structs;
using UAssetAPI.UnrealTypes;
using UAssetAPI.Unversioned;

static class Builder
{
    const string DialogueTemplate = "Core/Dialogue/Charts/DA_Dialogue_AGentlemanEntersTheChat";
    const string QuestTemplate = "Core/Quests/Presets/Story/DA_Quest_Side_AGentlemanEntersTheChat";
    const string FinishTemplate = "Core/Quests/Presets/Story/DA_Quest_Side_TeaOrderAndFullControl";
    const string ClientTemplate = "Core/Clients/DA_Client_GalyaTheTumblerDoll";
    const string OrdersClientTemplate = "Core/Clients/DA_Client_SIR9000";
    const string TextureTemplate = "ThirdParty/Smartphone_TEMP/TaskTracker_TEMP/T_Galja";
    const string ValidationTemplate = "Core/Objects/System/DA_ValidationData";

    static Usmap usmap;
    static string templates, output, root, ns;

    public static void Run(string specPath, string usmapPath, string templatesDir, string outputDir)
    {
        usmap = Mappings.Load(usmapPath);
        templates = templatesDir;
        output = outputDir;
        var spec = JsonDocument.Parse(File.ReadAllText(specPath, Encoding.UTF8)).RootElement;
        root = spec.GetProperty("contentRoot").GetString();
        ns = spec.GetProperty("textNamespace").GetString();
        foreach (var t in spec.GetProperty("textures").EnumerateArray()) Texture(t.GetString());
        foreach (var c in spec.GetProperty("clients").EnumerateArray()) Client(c);
        foreach (var d in spec.GetProperty("dialogues").EnumerateArray()) Dialogue(d);
        foreach (var q in spec.GetProperty("quests").EnumerateArray()) Quest(q);
        if (spec.TryGetProperty("rules", out var rules)) Rules(rules);
        if (spec.TryGetProperty("compendium", out var compendium)) { Compendium(compendium); Market(compendium); }
    }

    // ------------------------------------------------------------------ banknote compendium
    // A copy of the game's World Banknote Compendium class (BP_AllMoneyCompendium): the package, the class, its
    // default object and event graph get the pack's names, the collection tag (it also names the object kind) the
    // pack's own, and the default object the pack's name and description. Its frames, poster and title are set by
    // NewCurrencyCore at run time (the class keeps the game's frames and logic).
    const string CompendiumTemplate = "Core/Objects/BP_AllMoneyCompendium";
    const string MarketTemplate = "Core/Market/DA_Market";

    static void Compendium(JsonElement c)
    {
        var a = Load(CompendiumTemplate);
        var name = c.GetProperty("asset").GetString();
        const string from = "BP_AllMoneyCompendium";
        RenameName(a, "/Game/Core/Objects/" + from, root + "/" + name);
        RenameName(a, from + "_C", name + "_C");
        RenameName(a, "Default__" + from + "_C", "Default__" + name + "_C");
        RenameName(a, "ExecuteUbergraph_" + from, "ExecuteUbergraph_" + name);
        RenameName(a, "Object.Specific.AllMoneyCompendium", c.GetProperty("tag").GetString());
        a.FolderName = Str(root + "/" + name);
        var left = a.GetNameMapIndexList().Select(n => n.Value).Where(n => n.Contains(from)).ToList();
        if (left.Count > 0) throw new Exception($"{name}: names still of the template: {string.Join(", ", left)}");
        var cdo = a.Exports.OfType<NormalExport>().First(e => e.ObjectName.ToString() == "Default__" + name + "_C");
        foreach (var (prop, field) in new[] { ("ObjectName", "name"), ("ObjectDescription", "description") })
        {
            var t = c.GetProperty(field);
            SetText(Prop<TextPropertyData>(cdo.Data, prop), t.GetProperty("key").GetString(), t.GetProperty("text").GetString());
        }
        int count = c.GetProperty("count").GetInt32();
        CollectAllAt(a, count);
        Console.WriteLine($"  {name}: copy of {from}, collection tag {c.GetProperty("tag").GetString()}, complete at {count} denominations");
        Save(a, name);
    }

    // HandleCombination plays "collect all" instead of "insert" once the board has both bills of every denomination:
    // Less_IntInt(complete denominations, 14), the game's board having 14. The copy gets the pack's count.
    static void CollectAllAt(UAsset a, int count)
    {
        var f = a.Exports.OfType<FunctionExport>().Single(e => e.ObjectName.ToString() == "HandleCombination");
        if (f.ScriptBytecode == null) throw new Exception("HandleCombination: bytecode not parsed");
        var hits = new List<UAssetAPI.Kismet.Bytecode.Expressions.EX_IntConst>();
        var flags = System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.Instance;
        void Walk(object o, int depth)
        {
            if (o == null || depth > 64) return;
            if (o is UAssetAPI.Kismet.Bytecode.Expressions.EX_IntConst ic) { if (ic.Value == 14) hits.Add(ic); return; }
            if (o is not UAssetAPI.Kismet.Bytecode.KismetExpression) return;
            var values = o.GetType().GetFields(flags).Select(x => x.GetValue(o))
                .Concat(o.GetType().GetProperties(flags).Where(x => x.GetIndexParameters().Length == 0 && x.CanRead).Select(x => { try { return x.GetValue(o); } catch { return null; } }));
            foreach (var v in values.Distinct())
            {
                if (v is UAssetAPI.Kismet.Bytecode.KismetExpression k) Walk(k, depth + 1);
                else if (v is System.Collections.IEnumerable list && v is not string)
                    foreach (var x in list) if (x is UAssetAPI.Kismet.Bytecode.KismetExpression kx) Walk(kx, depth + 1);
            }
        }
        foreach (var e in f.ScriptBytecode) Walk(e, 0);
        hits = hits.Distinct().ToList();
        if (hits.Count != 1) throw new Exception($"HandleCombination: the constant 14 found {hits.Count} times");
        hits[0].Value = count;
    }

    // The market data of the pack: the game's market data with only the World Banknote Compendium product, made the
    // pack's compendium with its own product id and price. NewCurrencyCore adds the product to the game's market.
    static void Market(JsonElement c)
    {
        var m = c.GetProperty("market");
        var a = Load(MarketTemplate);
        var name = m.GetProperty("asset").GetString();
        Rename(a, name);
        var e = Main(a, "MarketData");
        var products = Prop<ArrayPropertyData>(e.Data, "Products");
        var product = products.Value.Cast<StructPropertyData>().Single(p =>
            Prop<SoftObjectPropertyData>(p.Value, "objectClass").Value.AssetPath.AssetName.ToString() == "BP_AllMoneyCompendium_C");
        var cls = c.GetProperty("asset").GetString();
        Prop<SoftObjectPropertyData>(product.Value, "objectClass").Value = Soft(a, root + "/" + cls + "." + cls + "_C");
        var id = m.GetProperty("productId").EnumerateArray().Select(x => (uint)x.GetInt64()).ToArray();
        var bytes = id.SelectMany(BitConverter.GetBytes).ToArray(); // FGuid A, B, C, D as stored
        var guid = Prop<StructPropertyData>(product.Value, "ProductId");
        guid.Value.OfType<GuidPropertyData>().Single().Value = new Guid(bytes);
        Prop<IntPropertyData>(product.Value, "Price").Value = m.GetProperty("price").GetInt32();
        products.Value = new PropertyData[] { product };
        Console.WriteLine($"  {name}: 1 product, {cls} for {m.GetProperty("price").GetInt32()}");
        Save(a, name);
    }

    // ------------------------------------------------------------------ validation rules
    // The currency's own rules only: copies of the pound rules with the GBP tags replaced and their own
    // descriptions. NewCurrencyCore adds them to the game's DA_ValidationData at start (TMap:Add copies
    // the struct with the engine's own property code), so the rules of several currencies live together.
    static void Rules(JsonElement r)
    {
        var a = Load(ValidationTemplate);
        var name = r.GetProperty("asset").GetString();
        Rename(a, name);
        var e = Main(a, "InteractiveObjectValidationData");
        var map = Prop<MapPropertyData>(e.Data, "rules");
        var commonTags = r.GetProperty("tags").EnumerateObject().ToDictionary(p => p.Name, p => p.Value.GetString());
        var byName = map.Value.ToDictionary(kv => ((NamePropertyData)kv.Key).Value.ToString(), kv => kv);
        var result = new TMap<PropertyData, PropertyData>();
        var redirectors = e.Data.OfType<MapPropertyData>().FirstOrDefault(p => p.Name.ToString() == "Redirectors");
        if (redirectors != null) redirectors.Value = new TMap<PropertyData, PropertyData>(); // the game's stay in its asset
        // A source rule can serve several denominations. Clone the mutable fields without changing the template.
        T CopyField<T>(StructPropertyData owner, string field) where T : PropertyData
        {
            owner.Value = new List<PropertyData>(owner.Value);
            var i = owner.Value.FindIndex(property => property.Name.ToString() == field);
            var copy = (T)owner.Value[i].Clone();
            owner.Value[i] = copy;
            return copy;
        }
        foreach (var item in r.GetProperty("items").EnumerateArray())
        {
            var tagMap = commonTags;
            if (item.TryGetProperty("tagOverride", out var tagOverride))
            {
                tagMap = new Dictionary<string, string>(commonTags);
                tagMap[tagOverride.GetProperty("from").GetString()] = tagOverride.GetProperty("to").GetString();
            }
            var from = item.GetProperty("from").GetString();
            if (!byName.TryGetValue(from, out var kv)) throw new Exception($"rule {from} not found in the game's validation data");
            var key = (NamePropertyData)kv.Key.Clone();
            key.Value = new FName(a, item.GetProperty("to").GetString());
            var val = (StructPropertyData)kv.Value.Clone();
            var query = CopyField<StructPropertyData>(val, "query");
            var dictionary = CopyField<ArrayPropertyData>(query, "TagDictionary");
            dictionary.Value = dictionary.Value.Select(tag => (PropertyData)tag.Clone()).ToArray();
            int replaced = 0;
            foreach (var t in dictionary.Value.Cast<StructPropertyData>())
            {
                var tn = CopyField<NamePropertyData>(t, "TagName");
                if (tagMap.TryGetValue(tn.Value.ToString(), out var m)) { tn.Value = new FName(a, m); replaced++; }
            }
            if (replaced == 0) throw new Exception($"rule {from}: no pound tags to replace");
            var auto = query.Value.Any(p => p.Name.ToString() == "AutoDescription")
                ? CopyField<StrPropertyData>(query, "AutoDescription") : null;
            if (auto?.Value != null)
            {
                var s = auto.Value.Value;
                foreach (var (f, t) in tagMap.OrderByDescending(x => x.Key.Length)) s = s.Replace(f, t);
                auto.Value = Str(s);
            }
            var desc = item.GetProperty("description");
            SetText(CopyField<TextPropertyData>(val, "Description"), desc.GetProperty("key").GetString(), desc.GetProperty("text").GetString());
            result.Add(key, val);
        }
        map.Value = result;
        Console.WriteLine($"  {name}: {result.Count} rules of the currency");
        Save(a, name);
        if (r.GetProperty("items").EnumerateArray().Any(item => item.TryGetProperty("targetTag", out _)))
        {
            var file = Path.Combine(output, (root + "/" + name).Substring("/Game/".Length) + ".uasset");
            var check = new UAsset(file, EngineVersion.VER_UE5_4, usmap);
            var bakedRules = Prop<MapPropertyData>(Main(check, "InteractiveObjectValidationData").Data, "rules")
                .Value.ToDictionary(kv => ((NamePropertyData)kv.Key).Value.ToString(), kv => (StructPropertyData)kv.Value);
            foreach (var item in r.GetProperty("items").EnumerateArray())
            {
                var key = item.GetProperty("to").GetString();
                var query = Prop<StructPropertyData>(bakedRules[key].Value, "query");
                var tags = Prop<ArrayPropertyData>(query.Value, "TagDictionary").Value.Cast<StructPropertyData>()
                    .Select(tag => Prop<NamePropertyData>(tag.Value, "TagName").Value.ToString()).ToArray();
                var tokens = Prop<ArrayPropertyData>(query.Value, "QueryTokenStream").Value.Cast<BytePropertyData>()
                    .Select(token => token.Value).ToArray();
                // These templates require an ALL-tags clause and then exclude other currencies/denominations.
                if (tokens.Length < 8 || tokens[0] != 0 || tokens[1] != 1 || tokens[2] != 5 || tokens[4] != 2)
                    throw new Exception($"Rule {key}: unexpected required-tags query shape");
                var target = item.GetProperty("targetTag").GetString();
                var required = tokens.Skip(6).Take(tokens[5]).Select(i => tags[i]).ToList();
                if (!required.Contains(target))
                    throw new Exception($"Rule {key}: missing required tag {target} in {string.Join(", ", required)}");
            }
        }
    }

    // ------------------------------------------------------------------ helpers
    static UAsset Load(string rel) => new UAsset(Path.Combine(templates, rel + ".uasset"), EngineVersion.VER_UE5_4, usmap);

    static void Save(UAsset a, string name)
    {
        var file = Path.Combine(output, (root + "/" + name).Substring("/Game/".Length) + ".uasset");
        Directory.CreateDirectory(Path.GetDirectoryName(file));
        a.Write(file);
        // read it back: a write that UAssetAPI cannot parse again is a broken asset
        var check = new UAsset(file, EngineVersion.VER_UE5_4, usmap);
        int raw = check.Exports.Count(e => e is RawExport), rawBefore = a.Exports.Count(e => e is RawExport);
        if (raw != rawBefore) throw new Exception($"{name}: {raw - rawBefore} exports unreadable after writing");
        Console.WriteLine($"  wrote {name} ({new FileInfo(file).Length + new FileInfo(Path.ChangeExtension(file, ".uexp")).Length} bytes)");
    }

    static FString Str(string s) => new FString(s, s.All(c => c < 128) ? Encoding.ASCII : Encoding.Unicode);

    static void RenameName(UAsset a, string from, string to)
    {
        var names = a.GetNameMapIndexList();
        if (names.Any(n => n.Value == to)) throw new Exception($"name {to} already exists");
        for (int i = 0; i < names.Count; i++)
            if (names[i].Value == from) { a.SetNameReference(i, Str(to)); return; }
        throw new Exception($"name {from} not found");
    }

    // The package and its main export get the new name (/Game/... package path and the object name).
    static void Rename(UAsset a, string name)
    {
        var oldPackage = a.FolderName.Value;
        var oldName = oldPackage.Substring(oldPackage.LastIndexOf('/') + 1);
        RenameName(a, oldPackage, root + "/" + name);
        RenameName(a, oldName, name);
        a.FolderName = Str(root + "/" + name);
    }

    static FSoftObjectPath Soft(UAsset a, string path)
    {
        if (string.IsNullOrEmpty(path)) return new FSoftObjectPath(new FName(a, "None"), new FName(a, "None"), null);
        int dot = path.LastIndexOf('.');
        return new FSoftObjectPath(new FName(a, path.Substring(0, dot)), new FName(a, path.Substring(dot + 1)), null);
    }

    static T Prop<T>(IEnumerable<PropertyData> list, string name) where T : PropertyData =>
        list.OfType<T>().FirstOrDefault(p => p.Name.ToString() == name) ?? throw new Exception($"property {name} not found");

    static void SetText(TextPropertyData t, string key, string text)
    {
        t.HistoryType = TextHistoryType.Base;
        t.Namespace = Str(ns);
        t.Value = Str(key);
        t.CultureInvariantString = Str(text);
    }

    static NormalExport Main(UAsset a, string cls) =>
        a.Exports.OfType<NormalExport>().First(e => e.GetExportClassType().ToString() == cls);

    // ------------------------------------------------------------------ texture (pixels: tools/make_avatars.py)
    static void Texture(string name)
    {
        var a = Load(TextureTemplate);
        Rename(a, name);
        Save(a, name);
    }

    // ------------------------------------------------------------------ client
    static void Client(JsonElement c)
    {
        bool orders = c.TryGetProperty("orders", out var o);
        var a = Load(orders ? OrdersClientTemplate : ClientTemplate);
        var name = c.GetProperty("asset").GetString();
        Rename(a, name);
        var e = Main(a, "ClientData");
        var text = Prop<TextPropertyData>(e.Data, "Name");
        if (text.HistoryType == TextHistoryType.Base) SetText(text, name + "_Name", c.GetProperty("name").GetString());
        else text.CultureInvariantString = Str(c.GetProperty("name").GetString()); // culture invariant, as in the template
        Prop<SoftObjectPropertyData>(e.Data, "Icon").Value = Soft(a, c.GetProperty("icon").GetString());
        var tags = Prop<GameplayTagContainerPropertyData>(Prop<StructPropertyData>(e.Data, "GameplayTags").Value, "GameplayTags");
        tags.Value = c.GetProperty("tags").EnumerateArray().Select(t => new FName(a, t.GetString())).ToArray();
        if (orders) OrderClient(a, e, o, name);
        Save(a, name);
    }

    // A client of generated orders, made from SIR-9000: the quest type he asks for, reward multipliers,
    // the generator weight and level, his own quest names and start/finish messages.
    static void OrderClient(UAsset a, NormalExport e, JsonElement o, string name)
    {
        var anc = Prop<SoftObjectPropertyData>(e.Data, "Icon").Ancestry;
        T Named<T>(T p) where T : PropertyData { p.Ancestry = anc; return p; }
        SoftObjectPropertyData SoftItem(string pathName, int i) => new SoftObjectPropertyData(new FName(a, i.ToString())) { Value = Soft(a, pathName) };
        ArrayPropertyData SoftArray(string arrayName, IEnumerable<string> paths) => new ArrayPropertyData(new FName(a, arrayName))
        {
            ArrayType = new FName(a, "SoftObjectProperty"),
            Value = paths.Select((x, i) => (PropertyData)SoftItem(x, i)).ToArray(),
        };

        float mult = (float)o.GetProperty("rewardMultiplier").GetDouble();
        var names = Prop<ArrayPropertyData>(e.Data, "CustomQuestNamePool");
        var protoName = (TextPropertyData)names.Value[0];
        names.Value = o.GetProperty("names").EnumerateArray().Select(n =>
        {
            var t = (TextPropertyData)protoName.Clone();
            SetText(t, n.GetProperty("key").GetString(), n.GetProperty("text").GetString());
            return (PropertyData)t;
        }).ToArray();
        var types = Prop<GameplayTagContainerPropertyData>(Prop<StructPropertyData>(e.Data, "DesiredQuestTypes").Value, "DesiredQuestTypes");
        types.Value = o.GetProperty("questTypes").EnumerateArray().Select(t => new FName(a, t.GetString())).ToArray();

        var finish = new MapPropertyData(new FName(a, "CustomFinishDialoguePool"))
        {
            KeyType = new FName(a, "StructProperty"), ValueType = new FName(a, "StructProperty"),
            Value = new TMap<PropertyData, PropertyData>(), Ancestry = anc,
        };
        foreach (var r in o.GetProperty("finish").EnumerateObject())
        {
            var key = new StructPropertyData(new FName(a, "CustomFinishDialoguePool"), new FName(a, "GameplayTag"))
            { Value = new List<PropertyData> { new NamePropertyData(new FName(a, "TagName")) { Value = new FName(a, r.Name) } } };
            var val = new StructPropertyData(new FName(a, "CustomFinishDialoguePool"), new FName(a, "DialogueChartList"))
            { Value = new List<PropertyData> { SoftArray("Charts", r.Value.EnumerateArray().Select(x => x.GetString())) } };
            finish.Value.Add(key, val);
        }

        // schema order of ClientData; the robot typing delay of SIR-9000 is dropped
        PropertyData Take(string n) => e.Data.First(p => p.Name.ToString() == n);
        var minLevel = (IntPropertyData)Take("MinDarkNetLevel");
        minLevel.Value = o.GetProperty("minLevel").GetInt32();
        ((FloatPropertyData)Take("CryptoCurrencyRewardMultiplier")).Value = mult;
        ((FloatPropertyData)Take("ReputationRewardMultiplier")).Value = mult;
        e.Data = new List<PropertyData>
        {
            Take("Name"), Take("Icon"), Take("GameplayTags"), minLevel,
            Named(new IntPropertyData(new FName(a, "GeneratorPickWeight")) { Value = o.GetProperty("weight").GetInt32() }),
            Take("CryptoCurrencyRewardMultiplier"), Take("ReputationRewardMultiplier"), Take("DesiredQuestTypes"),
            Take("bCustomQuestNamePoolSet"), names,
            Named(new BoolPropertyData(new FName(a, "bCustomStartDialoguePoolSet")) { Value = true }),
            Named(SoftArray("CustomStartDialoguePool", o.GetProperty("start").EnumerateArray().Select(x => x.GetString()))),
            Named(new BoolPropertyData(new FName(a, "bCustomFinishDialoguePoolSet")) { Value = true }),
            finish,
        };
        Console.WriteLine($"  {name}: {names.Value.Length} quest names, {o.GetProperty("start").GetArrayLength()} start messages, {finish.Value.Count} finish pools");
    }

    // ------------------------------------------------------------------ dialogue
    static void Dialogue(JsonElement d)
    {
        var a = Load(DialogueTemplate);
        var name = d.GetProperty("asset").GetString();
        Rename(a, name);
        var e = Main(a, "DialogueChart");
        Prop<SoftObjectPropertyData>(e.Data, "Client").Value = Soft(a, d.GetProperty("client").GetString());
        Prop<BoolPropertyData>(e.Data, "bUrgent").Value = d.GetProperty("urgent").GetBoolean();
        var chart = Prop<ArrayPropertyData>(e.Data, "Chart");
        var protos = chart.Value.Cast<StructPropertyData>().ToList();
        StructPropertyData Proto(string type) => protos.First(s => Prop<EnumPropertyData>(s.Value, "Type").Value.ToString().EndsWith(type));
        var cues = new List<PropertyData>();
        foreach (var cue in d.GetProperty("cues").EnumerateArray())
        {
            var s = (StructPropertyData)Proto(cue.GetProperty("type").GetString()).Clone();
            var options = Prop<ArrayPropertyData>(s.Value, "TextOptions");
            var protoText = (TextPropertyData)options.Value[0];
            var texts = new List<PropertyData>();
            foreach (var t in cue.GetProperty("texts").EnumerateArray())
            {
                var tp = (TextPropertyData)protoText.Clone();
                SetText(tp, t.GetProperty("key").GetString(), t.GetProperty("text").GetString());
                texts.Add(tp);
            }
            options.Value = texts.ToArray();
            cues.Add(s);
        }
        chart.Value = cues.ToArray();
        Save(a, name);
    }

    // ------------------------------------------------------------------ quest
    static void Quest(JsonElement q)
    {
        var a = Load(QuestTemplate);
        var name = q.GetProperty("asset").GetString();
        // The objective export is not readable by UAssetAPI (it stays raw). Its bytes reference names of
        // the name map: the currency tag and the three validation rules are changed by renaming them.
        var objective = a.Exports.OfType<RawExport>().Single(e => e.GetExportClassType().ToString() == "BP_QuestObjective_ProvideMoneyValue_C");
        RenameName(a, "Object.Property.Denomination.GBP", q.GetProperty("currency").GetString());
        var rules = q.GetProperty("rules").EnumerateArray().Select(r => r.GetString()).ToArray();
        string[] templateRules = { "money-clean-dry", "no-trash", "in-a-case" }; // order in the objective
        if (rules.Length != 3) throw new Exception($"{name}: exactly 3 validation rules are supported");
        // two-step rename avoids collisions when a rule moves to another slot
        for (int i = 0; i < 3; i++) RenameName(a, templateRules[i], "__rule" + i);
        for (int i = 0; i < 3; i++) RenameName(a, "__rule" + i, rules[i]);
        PatchInt(objective, name, 15000, q.GetProperty("value").GetInt32());
        Rename(a, name);

        var quest = Main(a, "Quest");
        var info = Prop<StructPropertyData>(quest.Data, "Info");
        var n = Prop<TextPropertyData>(info.Value, "Name");
        SetText(n, q.GetProperty("name").GetProperty("key").GetString(), q.GetProperty("name").GetProperty("text").GetString());
        Prop<GameplayTagContainerPropertyData>(Prop<StructPropertyData>(info.Value, "GameplayTags").Value, "GameplayTags").Value =
            q.GetProperty("tags").EnumerateArray().Select(t => new FName(a, t.GetString())).ToArray();
        Prop<SoftObjectPropertyData>(info.Value, "Client").Value = Soft(a, q.GetProperty("client").GetString());
        Prop<IntPropertyData>(info.Value, "Difficulty").Value = q.GetProperty("difficulty").GetInt32();
        Prop<SoftObjectPropertyData>(info.Value, "StartDialogue").Value = Soft(a, q.GetProperty("startDialogue").GetString());

        Prop<IntPropertyData>(Main(a, "BP_QuestReward_CryptoCurrency_C").Data, "CryptoCurrency").Value = q.GetProperty("crypto").GetInt32();
        Prop<IntPropertyData>(Main(a, "BP_QuestReward_Reputation_C").Data, "Reputation").Value = q.GetProperty("reputation").GetInt32();

        StartingObjects(a, info, q.GetProperty("containers"), name);
        FinishDialogue(a, info, q.GetProperty("successDialogue").GetString());
        Save(a, name);
    }

    static void PatchInt(RawExport e, string name, int from, int to)
    {
        var pattern = BitConverter.GetBytes(from);
        var hits = Enumerable.Range(0, e.Data.Length - 3).Where(i => e.Data.Skip(i).Take(4).SequenceEqual(pattern)).ToList();
        if (hits.Count != 1) throw new Exception($"{name}: value {from} found {hits.Count} times in the objective");
        Array.Copy(BitConverter.GetBytes(to), 0, e.Data, hits[0], 4);
    }

    static StructPropertyData Range(StructPropertyData proto, double min, double max, bool isFloat)
    {
        var s = (StructPropertyData)proto.Clone();
        if (isFloat) { Prop<FloatPropertyData>(s.Value, "Min").Value = (float)min; Prop<FloatPropertyData>(s.Value, "Max").Value = (float)max; }
        else { Prop<IntPropertyData>(s.Value, "Min").Value = (int)min; Prop<IntPropertyData>(s.Value, "Max").Value = (int)max; }
        return s;
    }

    // Template pieces taken from the quest template so that every new value has the right types.
    class Protos
    {
        public StructPropertyData Container, Count, TagEntry;
        public MapPropertyData Modifiers;
        public SoftObjectPropertyData Class;
        public ArrayPropertyData Tags, Generators;
        public BoolPropertyData Shuffle;
    }

    static Protos FindProtos(UAsset a, StructPropertyData info)
    {
        var p = new Protos();
        var starting = Prop<ArrayPropertyData>(info.Value, "StartingObjects");
        p.Container = (StructPropertyData)starting.Value[0];
        var gens = a.Exports.OfType<NormalExport>().Where(e => e.GetExportClassType().ToString() == "CompositionGenerator_Universal").ToList();
        foreach (var g in gens)
        {
            p.Class ??= g.Data.OfType<SoftObjectPropertyData>().FirstOrDefault(x => x.Name.ToString() == "objectClass");
            p.Count ??= g.Data.OfType<StructPropertyData>().FirstOrDefault(x => x.Name.ToString() == "ObjectsCount");
            p.Modifiers ??= g.Data.OfType<MapPropertyData>().FirstOrDefault(x => x.Name.ToString() == "Modifiers");
            p.Tags ??= g.Data.OfType<ArrayPropertyData>().FirstOrDefault(x => x.Name.ToString() == "Tags");
            p.Shuffle ??= g.Data.OfType<BoolPropertyData>().FirstOrDefault(x => x.Name.ToString() == "bShuffleComposition");
        }
        p.TagEntry = (StructPropertyData)p.Tags.Value[0];
        p.Generators = Prop<ArrayPropertyData>(p.Container.Value, "CompositionGenerators");
        p.Shuffle ??= Prop<BoolPropertyData>(p.Container.Value, "bShuffleComposition");
        foreach (var x in new object[] { p.Class, p.Count, p.Modifiers, p.Tags, p.Shuffle })
            if (x == null) throw new Exception("quest template is missing a generator property");
        return p;
    }

    static MapPropertyData Modifiers(UAsset a, Protos p, JsonElement mods)
    {
        var map = (MapPropertyData)p.Modifiers.Clone();
        var (k0, v0) = (p.Modifiers.Value.Keys.First(), p.Modifiers.Value.Values.First());
        map.Value = new TMap<PropertyData, PropertyData>();
        foreach (var m in mods.EnumerateObject())
        {
            var k = (StructPropertyData)k0.Clone();
            Prop<NamePropertyData>(k.Value, "TagName").Value = new FName(a, m.Name);
            var r = m.Value.EnumerateArray().Select(x => x.GetDouble()).ToArray();
            var v = Range((StructPropertyData)v0, r[0], r[1], true);
            map.Value.Add(k, v);
        }
        return map;
    }

    static ArrayPropertyData Tags(UAsset a, Protos p, JsonElement tags)
    {
        var arr = (ArrayPropertyData)p.Tags.Clone();
        var entries = new List<PropertyData>();
        foreach (var t in tags.EnumerateArray())
        {
            var s = (StructPropertyData)p.TagEntry.Clone();
            var sel = Prop<EnumPropertyData>(s.Value, "Selector");
            sel.Value = new FName(a, t.GetProperty("selector").GetString());
            Prop<IntPropertyData>(s.Value, "Count").Value = t.GetProperty("count").GetInt32();
            var c = Prop<GameplayTagContainerPropertyData>(Prop<StructPropertyData>(s.Value, "Tags").Value, "Tags");
            c.Value = t.GetProperty("tags").EnumerateArray().Select(x => new FName(a, x.GetString())).ToArray();
            entries.Add(s);
        }
        arr.Value = entries.ToArray();
        return arr;
    }

    static void StartingObjects(UAsset a, StructPropertyData info, JsonElement containers, string name)
    {
        var p = FindProtos(a, info);
        var pool = a.Exports.Select((e, i) => (e, i)).Where(x => x.e is NormalExport n && n.GetExportClassType().ToString() == "CompositionGenerator_Universal").ToList();
        int used = 0;
        // More generators than the template has: new exports are cloned from a pristine copy of the first
        // one (export fields, the NormalExport serialization fields, dependencies), and every export that
        // waits for it (the quest) waits for the clone too.
        var proto = (NormalExport)pool[0].e;
        var protoIndex = FPackageIndex.FromExport(pool[0].i);
        var protoData = proto.Data.Select(x => (PropertyData)x.Clone()).ToList();
        var protoDeps = new[] { proto.SerializationBeforeSerializationDependencies.ToList(), proto.CreateBeforeSerializationDependencies.ToList(),
                                proto.SerializationBeforeCreateDependencies.ToList(), proto.CreateBeforeCreateDependencies.ToList() };
        var original = a.Exports.ToList();
        int nextNumber = pool.Max(x => x.e.ObjectName.Number) + 1;
        (Export, int) Clone()
        {
            var c = new NormalExport(a, new byte[0])
            {
                ClassIndex = proto.ClassIndex, SuperIndex = proto.SuperIndex, TemplateIndex = proto.TemplateIndex,
                OuterIndex = proto.OuterIndex, ObjectFlags = proto.ObjectFlags,
                ObjectName = new FName(a, proto.ObjectName.Value.Value, nextNumber++),
                bForcedExport = proto.bForcedExport, bNotForClient = proto.bNotForClient, bNotForServer = proto.bNotForServer,
                PackageGuid = proto.PackageGuid, PackageFlags = proto.PackageFlags,
                bNotAlwaysLoadedForEditorGame = proto.bNotAlwaysLoadedForEditorGame, bIsAsset = proto.bIsAsset,
                GeneratePublicHash = proto.GeneratePublicHash, IsInheritedInstance = proto.IsInheritedInstance,
                Extras = proto.Extras?.ToArray() ?? new byte[0],
                SerializationBeforeSerializationDependencies = protoDeps[0].ToList(),
                CreateBeforeSerializationDependencies = new List<FPackageIndex>(),
                SerializationBeforeCreateDependencies = protoDeps[2].ToList(),
                CreateBeforeCreateDependencies = protoDeps[3].ToList(),
            };
            foreach (var f in typeof(NormalExport).GetFields(System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.DeclaredOnly))
                if (f.Name != "Data") f.SetValue(c, f.GetValue(proto));
            c.Data = protoData.Select(x => (PropertyData)x.Clone()).ToList();
            a.Exports.Add(c);
            var idx = FPackageIndex.FromExport(a.Exports.Count - 1);
            foreach (var other in original)
                foreach (var deps in new[] { other.SerializationBeforeSerializationDependencies, other.CreateBeforeSerializationDependencies,
                                             other.SerializationBeforeCreateDependencies, other.CreateBeforeCreateDependencies })
                    if (deps.Any(d => d.Index == protoIndex.Index) && !deps.Any(d => d.Index == idx.Index)) deps.Add(idx);
            return (c, a.Exports.Count - 1);
        }
        int cloned = 0;
        // takes a generator export (from the template's pool, then clones) and fills it; nested ("inner")
        // generators get the parent as outer and the dependencies the game's own nested generators have
        int Allocate(JsonElement g, int parent)
        {
            var (export, index) = used < pool.Count ? pool[used] : Clone();
            if (used >= pool.Count) cloned++;
            used++;
            var e = (NormalExport)export;
            Generator(a, p, e, g);
            if (parent >= 0)
            {
                e.OuterIndex = FPackageIndex.FromExport(parent);
                e.CreateBeforeCreateDependencies = new List<FPackageIndex> { FPackageIndex.FromExport(parent) };
            }
            var children = new List<PropertyData>();
            foreach (var inner in g.GetProperty("inner").EnumerateArray())
            {
                int child = Allocate(inner, index);
                var r = (ObjectPropertyData)p.Generators.Value[0].Clone();
                r.Value = FPackageIndex.FromExport(child);
                children.Add(r);
                var dep = FPackageIndex.FromExport(child);
                if (!e.CreateBeforeSerializationDependencies.Any(x => x.Index == dep.Index)) e.CreateBeforeSerializationDependencies.Add(dep);
            }
            if (children.Count > 0)
            {
                var arr = (ArrayPropertyData)p.Generators.Clone();
                arr.Value = children.ToArray();
                e.Data.Add(arr); // last in the schema order (after bShuffleComposition)
            }
            return index;
        }
        var list = new List<PropertyData>();
        foreach (var c in containers.EnumerateArray())
        {
            // container: objectClass, ObjectsCount, ModifierRule (kept from the template), Modifiers, Tags, bShuffleComposition, CompositionGenerators
            var s = (StructPropertyData)p.Container.Clone();
            var props = new List<PropertyData>();
            var cls = (SoftObjectPropertyData)Prop<SoftObjectPropertyData>(s.Value, "objectClass").Clone();
            cls.Value = Soft(a, c.GetProperty("class").GetString());
            props.Add(cls);
            var cnt = c.GetProperty("count").EnumerateArray().Select(x => x.GetDouble()).ToArray();
            var count = Range(Prop<StructPropertyData>(s.Value, "ObjectsCount"), cnt[0], cnt[1], false);
            props.Add(count);
            var rule = s.Value.FirstOrDefault(x => x.Name.ToString() == "ModifierRule");
            if (rule != null) props.Add(rule);
            if (c.GetProperty("modifiers").EnumerateObject().Any())
            {
                var m = Modifiers(a, p, c.GetProperty("modifiers"));
                m.Name = new FName(a, "Modifiers");
                props.Add(m);
            }
            props.Add(p.Shuffle.Clone() as PropertyData);
            ((BoolPropertyData)props[^1]).Value = true;
            var refs = new List<PropertyData>();
            foreach (var g in c.GetProperty("generators").EnumerateArray())
            {
                int index = Allocate(g, -1);
                var r = (ObjectPropertyData)p.Generators.Value[0].Clone();
                r.Value = FPackageIndex.FromExport(index);
                refs.Add(r);
            }
            var gens = (ArrayPropertyData)p.Generators.Clone();
            gens.Value = refs.ToArray();
            props.Add(gens);
            s.Value = props;
            list.Add(s);
        }
        // generators of the template that are not used get no objects
        for (int i = Math.Min(used, pool.Count); i < pool.Count; i++)
        {
            var g = (NormalExport)pool[i].e;
            g.Data = g.Data.Where(x => x.Name.ToString() == "objectClass").ToList();
            g.Data.Add(Range(p.Count, 0, 0, false));
        }
        Prop<ArrayPropertyData>(info.Value, "StartingObjects").Value = list.ToArray();
        Console.WriteLine($"  {name}: {list.Count} containers, {used} generators ({cloned} new)");
    }

    static void Generator(UAsset a, Protos p, NormalExport g, JsonElement spec)
    {
        // objectClass, ObjectsCount, Modifiers, Tags, bShuffleComposition (schema order)
        var data = new List<PropertyData>();
        var cls = (SoftObjectPropertyData)p.Class.Clone();
        cls.Value = Soft(a, spec.GetProperty("class").GetString());
        data.Add(cls);
        var cnt = spec.GetProperty("count").EnumerateArray().Select(x => x.GetDouble()).ToArray();
        data.Add(Range(p.Count, cnt[0], cnt[1], false));
        if (spec.GetProperty("modifiers").EnumerateObject().Any()) data.Add(Modifiers(a, p, spec.GetProperty("modifiers")));
        if (spec.GetProperty("tags").GetArrayLength() > 0) data.Add(Tags(a, p, spec.GetProperty("tags")));
        var shuffle = (BoolPropertyData)p.Shuffle.Clone();
        shuffle.Value = true;
        data.Add(shuffle);
        g.Data = data;
    }

    // Info.FinishDialogues = {Quest.Resolution.Succeeded: success dialogue}; the template quest has none,
    // so the map is taken from the pound finale (TeaOrderAndFullControl) and rebuilt with our names.
    static void FinishDialogue(UAsset a, StructPropertyData info, string dialogue)
    {
        var donor = Load(FinishTemplate);
        var donorInfo = Prop<StructPropertyData>(Main(donor, "Quest").Data, "Info");
        var src = Prop<MapPropertyData>(donorInfo.Value, "FinishDialogues");
        var map = new MapPropertyData(new FName(a, "FinishDialogues"))
        {
            KeyType = src.KeyType == null ? null : new FName(a, src.KeyType.ToString()),
            ValueType = src.ValueType == null ? null : new FName(a, src.ValueType.ToString()),
            Value = new TMap<PropertyData, PropertyData>(),
            Ancestry = src.Ancestry,
        };
        var srcKey = (StructPropertyData)src.Value.Keys.First();
        var key = new StructPropertyData(new FName(a, "FinishDialogues"), new FName(a, srcKey.StructType?.ToString() ?? "GameplayTag"))
        {
            Value = new List<PropertyData> { new NamePropertyData(new FName(a, "TagName")) { Value = new FName(a, "Quest.Resolution.Succeeded") } },
            Ancestry = srcKey.Ancestry,
        };
        var val = new SoftObjectPropertyData(new FName(a, "FinishDialogues")) { Value = Soft(a, dialogue), Ancestry = src.Value.Values.First().Ancestry };
        map.Value.Add(key, val);
        info.Value.Add(map);
    }
}
