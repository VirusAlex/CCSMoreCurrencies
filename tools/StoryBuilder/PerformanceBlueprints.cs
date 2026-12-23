using UAssetAPI;
using UAssetAPI.ExportTypes;
using UAssetAPI.Kismet.Bytecode;
using UAssetAPI.Kismet.Bytecode.Expressions;
using UAssetAPI.UnrealTypes;

static class PerformanceBlueprints
{
    static FunctionExport Function(UAsset asset, string name) =>
        asset.Exports.OfType<FunctionExport>().Single(f => f.ObjectName.ToString() == name);

    static string ObjectName(UAsset asset, FPackageIndex index) =>
        index.Index < 0 ? asset.Imports[-index.Index - 1].ObjectName.ToString()
        : index.Index > 0 ? asset.Exports[index.Index - 1].ObjectName.ToString() : "";

    static string VariableName(EX_VariableBase term) =>
        term.Variable.New?.Path.Single().ToString() ?? "";

    static List<(KismetExpression Operation, uint Offset)> Tree(UAsset asset, KismetExpression[] code)
    {
        var rows = new List<(KismetExpression, uint)>();
        uint offset = 0;
        foreach (var expr in code)
            expr.Visit(asset, ref offset, (node, position) => rows.Add((node, position)));
        return rows;
    }

    static uint Size(UAsset asset, KismetExpression expression)
    {
        uint size = 0;
        expression.Visit(asset, ref size, (_, _) => { });
        return size;
    }

    static void FinishSwitches(UAsset asset, KismetExpression[] code)
    {
        foreach (var (operation, offset) in Tree(asset, code))
        {
            if (operation is not EX_SwitchValue value) continue;
            uint next = offset + 7 + Size(asset, value.IndexTerm);
            for (int i = 0; i < value.Cases.Length; i++)
            {
                var item = value.Cases[i];
                next += Size(asset, item.CaseIndexValueTerm) + 4 + Size(asset, item.CaseTerm);
                value.Cases[i].NextOffset = next;
            }
            value.EndGotoOffset = next + Size(asset, value.DefaultTerm);
        }
    }

    static EX_SwitchValue Choice(KismetExpression input, KismetExpression whenTrue, KismetExpression whenFalse) =>
        new()
        {
            IndexTerm = input,
            Cases = [new FKismetSwitchCase(new EX_True(), 0, whenTrue)],
            DefaultTerm = whenFalse,
        };

    static void PackMaterials(UAsset asset)
    {
        var f = Function(asset, "Get Desired Pack Material");
        var original = f.ScriptBytecode ?? throw new InvalidOperationException("Pack material bytecode unavailable");
        var nodes = Tree(asset, original).Select(x => x.Operation).ToArray();
        var map = original.OfType<EX_SetMap>().Single();
        if (map.Elements.Length != 28) throw new InvalidOperationException("Unexpected vanilla pack material table size");
        var getter = original.OfType<EX_LetObj>().Single(let => let.AssignmentExpression is EX_SwitchValue);
        if (getter.VariableExpression is not EX_VariableBase result || VariableName(result) != "ReturnValue")
            throw new InvalidOperationException("Unexpected pack material return value");

        EX_LocalVariable Input(string name) =>
            nodes.OfType<EX_LocalVariable>().First(term => VariableName(term) == name);

        var defaultMaterial = nodes.OfType<EX_ObjectConst>().Single(
            term => ObjectName(asset, term.Value) == "MI_MoneyPack_Invalid");
        var tagStruct = (EX_StructConst)map.Elements[0];
        if (ObjectName(asset, tagStruct.Struct) != "GameplayTag")
            throw new InvalidOperationException("Unexpected pack key type");
        var tagName = new EX_StructMemberContext
        {
            StructMemberExpression = new KismetPropertyPointer(
                new FFieldPath([FName.FromString(asset, "TagName")], tagStruct.Struct)),
            StructExpression = Input("Denomination"),
        };
        var cases = new List<FKismetSwitchCase>();
        for (int i = 0; i < map.Elements.Length; i += 2)
        {
            var key = ((EX_StructConst)map.Elements[i]).Value.OfType<EX_NameConst>().Single();
            var value = ((EX_StructConst)map.Elements[i + 1]).Value.Cast<EX_ObjectConst>().ToArray();
            if (value.Length != 3 ||
                !ObjectName(asset, value[0].Value).StartsWith("MI_MoneyPack_", StringComparison.Ordinal) ||
                ObjectName(asset, value[1].Value) != ObjectName(asset, value[0].Value) + "_Fake" ||
                ObjectName(asset, value[2].Value) != ObjectName(asset, value[0].Value) + "_Rare")
                throw new InvalidOperationException($"Unexpected material variants for {key.Value}");
            cases.Add(new FKismetSwitchCase(key, 0,
                Choice(Input("Rare"), value[2], Choice(Input("Fake"), value[1], value[0]))));
        }
        getter.AssignmentExpression = new EX_SwitchValue
        {
            IndexTerm = tagName, Cases = cases.ToArray(), DefaultTerm = defaultMaterial,
        };
        f.ScriptBytecode = [getter, original.OfType<EX_Return>().Single(), original.OfType<EX_EndOfScript>().Single()];
        FinishSwitches(asset, f.ScriptBytecode);
        Console.WriteLine($"Get Desired Pack Material: {cases.Count} tag names, {cases.Count * 3} original material references");
    }

    static void OrderLayout(UAsset asset)
    {
        var f = Function(asset, "GenerateStartingMoney");
        var original = f.ScriptBytecode ?? throw new InvalidOperationException("Order bytecode unavailable");
        var redundant = new Dictionary<uint, string>
        {
            [1022] = "Splits", [1675] = "Splits", [1923] = "Splits",
            [2339] = "Splits", [2398] = "CallFunc_Array_Get_Item", [3893] = "Splits",
        };
        var changed = new List<KismetExpression>();
        uint offset = 0;
        foreach (var statement in original)
        {
            uint end = offset + Size(asset, statement);
            if (redundant.Remove(offset, out string prefix))
            {
                var terms = Tree(asset, [statement]).Select(x => x.Operation).ToArray();
                if (!terms.OfType<EX_FinalFunction>().Any(call => ObjectName(asset, call.StackNode) == "Array_Get") ||
                    !terms.OfType<EX_VariableBase>().Any(v => VariableName(v) == prefix))
                    throw new InvalidOperationException($"Unexpected order array access at {offset}");

                // Keep the existing VM offsets. The jump skips the former duplicate copy and its padding.
                changed.Add(new EX_Jump { CodeOffset = end });
                for (uint i = offset + 5; i < end; i++) changed.Add(new EX_Nothing());
            }
            else changed.Add(statement);
            offset = end;
        }
        if (redundant.Count != 0) throw new InvalidOperationException("Order layout differs from the tested build");
        if (changed.Sum(x => Size(asset, x)) != offset) throw new InvalidOperationException("Order VM offsets changed");
        f.ScriptBytecode = changed.ToArray();
        Console.WriteLine("GenerateStartingMoney: reuse 6 existing split/pack values");
    }

    static void SkipRepeatedPackAppearance(UAsset asset)
    {
        FPackageIndex ImportIndex(string name, FPackageIndex outer = null)
        {
            int found = asset.Imports.FindIndex(i => i.ObjectName.ToString() == name &&
                (outer == null || i.OuterIndex.Index == outer.Index));
            return new FPackageIndex(found < 0 ? 0 : -1 - found);
        }
        FPackageIndex Native(string name, FPackageIndex outer, string kind)
        {
            var present = ImportIndex(name, outer);
            if (present.Index != 0) return present;
            asset.Imports.Add(new Import("/Script/CoreUObject", kind, outer, name, false, asset));
            return new FPackageIndex(-asset.Imports.Count);
        }
        var engine = ImportIndex("/Script/Engine");
        var actor = Native("Actor", engine, "Class");
        var arrays = ImportIndex("KismetArrayLibrary", engine);
        var receiver = ImportIndex("Default__KismetArrayLibrary", engine);
        if (engine.Index == 0 || arrays.Index == 0 || receiver.Index == 0)
            throw new InvalidOperationException("Missing stock actor or array imports");
        var name = FName.FromString(asset, "CCSPerfPackInitScope");
        var actorHasTag = Native("ActorHasTag", actor, "Function");
        EX_NameConst Scope() => new() {Value = name};
        EX_InstanceVariable Tags() => new()
        {
            Variable = new KismetPropertyPointer(new FFieldPath([FName.FromString(asset, "Tags")], actor)),
        };
        EX_Context ArrayCall(string function, params KismetExpression[] arguments)
        {
            var call = new EX_FinalFunction {StackNode = Native(function, arrays, "Function"), Parameters = arguments};
            return new EX_Context
            {
                ObjectExpression = new EX_ObjectConst {Value = receiver},
                ContextExpression = call,
                Offset = Size(asset, call),
                RValuePointer = new KismetPropertyPointer(new FFieldPath([], new FPackageIndex(0))),
            };
        }

        var init = Function(asset, "Initialize");
        var initCode = init.ScriptBytecode;
        if (initCode.Length != 9 || Size(asset, initCode[0]) != 28)
            throw new InvalidOperationException("Unexpected pack initializer");
        init.ScriptBytecode = [
            ArrayCall("Array_Set", Tags(), ArrayCall("Array_Length", Tags()), Scope(), new EX_True()),
            initCode[0],
            ArrayCall("Array_Remove", Tags(), ArrayCall("Array_Find", Tags(), Scope())),
            .. initCode.Skip(1)
        ];

        var graph = Function(asset, "ExecuteUbergraph_BP_MoneyPack");
        var code = graph.ScriptBytecode;
        uint offset = 0;
        var positions = new Dictionary<uint, KismetExpression>();
        foreach (var operation in code)
        {
            positions.Add(offset, operation);
            offset += Size(asset, operation);
        }
        var visual = positions[89];
        var tags = positions[250];
        var materials = positions[264];
        if (visual is not EX_LocalVirtualFunction draw || draw.VirtualFunctionName.ToString() != "UpdateVisuals" ||
            tags is not EX_LocalVirtualFunction store || store.VirtualFunctionName.ToString() != "Store GameplayTags And FakeFlags" ||
            materials is not EX_LocalVirtualFunction update || update.VirtualFunctionName.ToString() != "UpdateMaterials" ||
            positions[278] is not EX_Jump {CodeOffset: 89} || code[^1] is not EX_EndOfScript)
            throw new InvalidOperationException("Unexpected volume update path");

        uint tail = offset - Size(asset, code[^1]);
        var guard = new EX_JumpIfNot
        {
            BooleanExpression = new EX_FinalFunction {StackNode = actorHasTag, Parameters = [Scope()]},
        };
        var endOfBranch = new EX_PopExecutionFlow();
        guard.CodeOffset = tail + Size(asset, guard) + Size(asset, visual) + Size(asset, endOfBranch);
        var patched = new List<KismetExpression>();
        foreach (var (position, operation) in positions)
        {
            if (position == tail) break;
            if (position == 250)
            {
                patched.Add(new EX_Jump {CodeOffset = tail});
                for (int i = 255; i < 283; i++) patched.Add(new EX_Nothing());
            }
            else if (position < 250 || position >= 283) patched.Add(operation);
        }
        if (patched.Sum(op => Size(asset, op)) != tail)
            throw new InvalidOperationException("Existing graph offsets changed");
        // Mass scale still runs in the volume event. During base initialization the
        // explicit initializer applies the final tags, materials and modifiers.
        patched.AddRange([guard, visual, endOfBranch, tags, materials, positions[278], code[^1]]);
        graph.ScriptBytecode = patched.ToArray();
        Console.WriteLine("BP_MoneyPack: one appearance update per initialization, volume scaling preserved");
    }

    static void ReuseCoinRollScale(UAsset asset)
    {
        var init = Function(asset, "Initialize");
        var graph = Function(asset, "ExecuteUbergraph_BP_MoneyCoinRoll");
        var visual = Function(asset, "UpdateVisuals");
        var cache = Function(asset, "CacheBaseScale").ScriptBytecode;
        var calculate = Function(asset, "CalculateBaseScale").ScriptBytecode;
        var code = visual.ScriptBytecode;
        if (init.ScriptBytecode[1] is not EX_LocalVirtualFunction { VirtualFunctionName: var cacheCall } ||
            cacheCall.ToString() != "CacheBaseScale" ||
            graph.ScriptBytecode[1] is not EX_LocalVirtualFunction { VirtualFunctionName: var graphCacheCall } ||
            graphCacheCall.ToString() != "CacheBaseScale" ||
            cache[1] is not EX_Let assign || cache[2] is not EX_LetBool ||
            code[75] is not EX_Context { ContextExpression: EX_FinalFunction scale } ||
            ObjectName(asset, scale.StackNode) != "SetWorldScale3D" ||
            code[^1] is not EX_EndOfScript)
            throw new InvalidOperationException("Unexpected coin roll scale bytecode");

        // Both functions visit every coin to compute the same scale. Cache the
        // result of the visual pass and retain the old path for a missing component.
        var cacheResult = new EX_Let { Value = assign.Value, Variable = assign.Variable, Expression = scale.Parameters.Single() };
        var compositionValid = Tree(asset, [calculate[2]]).Select(row => row.Operation).OfType<EX_CallMath>().Single();
        if (ObjectName(asset, compositionValid.StackNode) != "IsValid")
            throw new InvalidOperationException("Unexpected coin roll component validity check");

        init.ScriptBytecode = [init.ScriptBytecode[0], .. init.ScriptBytecode.Skip(2)];
        var graphCode = graph.ScriptBytecode;
        var skipCache = Enumerable.Range(0, (int)Size(asset, graphCode[1])).Select(_ => new EX_Nothing());
        graph.ScriptBytecode = [graphCode[0], .. skipCache, .. graphCode.Skip(2)];

        uint tail = (uint)code.Take(code.Length - 1).Sum(op => Size(asset, op));
        var guard = new EX_JumpIfNot { BooleanExpression = compositionValid };
        var skipFallback = new EX_Jump();
        guard.CodeOffset = tail + Size(asset, guard) + Size(asset, cacheResult) + Size(asset, cache[2]) + Size(asset, skipFallback);
        skipFallback.CodeOffset = guard.CodeOffset + Size(asset, graphCode[1]);
        int padding = checked((int)Size(asset, code[75]) - (int)Size(asset, new EX_Jump()));
        var skipScale = Enumerable.Range(0, padding).Select(_ => new EX_Nothing());
        visual.ScriptBytecode = [
            .. code.Take(75), new EX_Jump { CodeOffset = tail }, .. skipScale,
            .. code.Skip(76).Take(code.Length - 77),
            guard, cacheResult, cache[2], skipFallback, graphCode[1], code[75], new EX_PopExecutionFlow(), code[^1]
        ];
    }

    static void UsePreparedCoinComposition(UAsset asset)
    {
        var visual = Function(asset, "UpdateVisuals");
        var graph = Function(asset, "ExecuteUbergraph_BP_MoneyCoinRoll");
        var probe = Function(asset, "NeedAlignOnThrown");
        var code = visual.ScriptBytecode;
        if (code[0] is not EX_PushExecutionFlow ||
            probe.ScriptBytecode.Length != 3 || probe.ScriptBytecode[0] is not EX_LetBool { AssignmentExpression: EX_True } ret ||
            code[^1] is not EX_EndOfScript)
            throw new InvalidOperationException("Unexpected coin restoration bytecode");
        var start = code[0];
        var end = code[^1];
        var positions = new uint[code.Length];
        for (int i = 1; i < positions.Length; ++i) positions[i] = positions[i - 1] + Size(asset, code[i - 1]);

        FPackageIndex Lookup(string name, FPackageIndex outer = null)
        {
            var index = asset.Imports.FindIndex(x => x.ObjectName.ToString() == name &&
                (outer == null || x.OuterIndex.Index == outer.Index));
            return new FPackageIndex(index < 0 ? 0 : -index - 1);
        }
        FPackageIndex Native(string name, FPackageIndex owner)
        {
            var present = Lookup(name, owner);
            if (present.Index != 0) return present;
            asset.Imports.Add(new Import("/Script/CoreUObject", "Function", owner, name, false, asset));
            return new FPackageIndex(-asset.Imports.Count);
        }
        var engine = Lookup("/Script/Engine");
        var actor = Lookup("Actor", engine);
        var arrayLib = Lookup("KismetArrayLibrary", engine);
        var arrayCdo = Lookup("Default__KismetArrayLibrary", engine);
        var mathLib = Lookup("KismetMathLibrary", engine);
        if (new[]{ engine, actor, arrayLib, arrayCdo, mathLib }.Any(i => i.Index == 0))
            throw new InvalidOperationException("Coin roll native imports missing");

        var marker = FName.FromString(asset, "CCSPreparedCoinComposition");
        EX_NameConst Marker() => new() { Value = marker };
        EX_InstanceVariable Tags() => new()
        {
            Variable = new KismetPropertyPointer(new FFieldPath([FName.FromString(asset, "Tags")], actor)),
        };
        EX_Context ArrayCall(string name, params KismetExpression[] args)
        {
            var call = new EX_FinalFunction { StackNode = Native(name, arrayLib), Parameters = args };
            return new EX_Context
            {
                ObjectExpression = new EX_ObjectConst { Value = arrayCdo },
                ContextExpression = call,
                Offset = Size(asset, call),
                RValuePointer = new KismetPropertyPointer(new FFieldPath([], new FPackageIndex(0))),
            };
        }
        var isProbe = new EX_JumpIfNot
        {
            BooleanExpression = new EX_FinalFunction { StackNode = Native("ActorHasTag", actor), Parameters = [Marker()] },
        };
        var falseResult = new EX_LetBool { VariableExpression = ret.VariableExpression, AssignmentExpression = new EX_False() };
        var returnValue = probe.ScriptBytecode[1];
        isProbe.CodeOffset = Size(asset, isProbe) + Size(asset, falseResult) + Size(asset, returnValue);
        probe.ScriptBytecode = [isProbe, falseResult, returnValue, .. probe.ScriptBytecode];

        var all = Tree(asset, code).Select(row => row.Operation).OfType<EX_LocalVariable>().ToArray();
        EX_LocalVariable Local(string name) => all.First(x => VariableName(x) == name);
        var usePlan = Local("CallFunc_EqualEqual_IntInt_ReturnValue");
        var count = Local("CallFunc_Array_Length_ReturnValue_2");
        var visualFlag = Tree(asset, graph.ScriptBytecode).Select(row => row.Operation).OfType<EX_InstanceVariable>()
            .First(x => VariableName(x) == "bVisual");
        var ifVisual = new EX_JumpIfNot { BooleanExpression = visualFlag };
        var setFalse = new EX_LetBool { VariableExpression = usePlan, AssignmentExpression = new EX_False() };
        var addMarker = ArrayCall("Array_Set", Tags(), ArrayCall("Array_Length", Tags()), Marker(), new EX_True());
        var readPlan = new EX_LetBool
        {
            VariableExpression = usePlan,
            AssignmentExpression = new EX_LocalVirtualFunction { VirtualFunctionName = probe.ObjectName, Parameters = [] },
        };
        var clearMarker = ArrayCall("Array_Remove", Tags(), ArrayCall("Array_Find", Tags(), Marker()));
        var currentTail = positions[^1];
        ifVisual.CodeOffset = currentTail + (uint)new KismetExpression[]{ setFalse, ifVisual, addMarker, readPlan, clearMarker }.Sum(op => Size(asset, op));

        int sumIndex = Array.FindIndex(code, op => op is EX_Let { Variable: EX_LocalVariable v } && VariableName(v) == "CallFunc_Add_DoubleDouble_ReturnValue");
        int incrementIndex = Array.FindIndex(code, op => op is EX_Let { Variable: EX_LocalVariable v } && VariableName(v) == "CallFunc_Add_IntInt_ReturnValue");
        if (sumIndex < 0 || incrementIndex < 0 || code[sumIndex] is not EX_Let { Expression: EX_CallMath add } sum ||
            ObjectName(asset, add.StackNode) != "Add_DoubleDouble" || code[incrementIndex] is not EX_Let increment)
            throw new InvalidOperationException("Coin roll accumulation instructions unavailable");

        var total = new EX_CallMath
        {
            StackNode = Native("Multiply_DoubleDouble", mathLib),
            Parameters = [add.Parameters[0], new EX_CallMath { StackNode = Native("Conv_IntToDouble", mathLib), Parameters = [count] }],
        };
        var sumOnce = new EX_Let
        {
            Value = sum.Value, Variable = sum.Variable,
            Expression = new EX_CallMath { StackNode = add.StackNode, Parameters = [Choice(usePlan, total, add.Parameters[0]), add.Parameters[1]] },
        };
        var skipRemaining = new EX_Let { Value = increment.Value, Variable = increment.Variable, Expression = Choice(usePlan, count, increment.Expression) };

        var tail = new List<KismetExpression>();
        var patched = new List<KismetExpression>();
        var jumpSize = Size(asset, new EX_Jump());
        for (int i = 0; i < code.Length - 1; ++i)
        {
            KismetExpression[] replacement = i == 0 ? [setFalse, ifVisual, addMarker, readPlan, clearMarker, start]
                : i == sumIndex ? [sumOnce] : i == incrementIndex ? [skipRemaining] : [];
            if (replacement.Length == 0)
            {
                patched.Add(code[i]);
                continue;
            }
            patched.Add(new EX_Jump { CodeOffset = currentTail });
            var padding = checked((int)(positions[i + 1] - positions[i]) - (int)jumpSize);
            patched.AddRange(Enumerable.Range(0, padding).Select(_ => new EX_Nothing()));
            tail.AddRange(replacement);
            tail.Add(new EX_Jump { CodeOffset = positions[i + 1] });
            currentTail += (uint)replacement.Sum(op => Size(asset, op)) + jumpSize;
        }
        if (patched.Sum(op => Size(asset, op)) != positions[^1])
            throw new InvalidOperationException("Coin roll branch offsets changed");
        visual.ScriptBytecode = [.. patched, .. tail, end];
        FinishSwitches(asset, visual.ScriptBytecode);
    }

    static void DeferPackAppearance(UAsset asset)
    {
        var appearance = Function(asset, "UpdateMaterials");
        var modifiers = Function(asset, "HandleModifiers");
        if (modifiers.ScriptBytecode.Length != 3 || modifiers.ScriptBytecode[1] is not EX_Return)
            throw new InvalidOperationException("Unexpected pack modifier layout");
        var probe = Function(asset, "IsReadyToBeCombined");
        var graph = Function(asset, "ExecuteUbergraph_BP_MoneyPack");
        var code = appearance.ScriptBytecode;
        if (code[0] is not EX_PushExecutionFlow || code[^2] is not EX_Return ||
            code[^1] is not EX_EndOfScript || probe.ScriptBytecode.Length != 3 ||
            probe.ScriptBytecode[0] is not EX_LetBool result || probe.ScriptBytecode[1] is not EX_Return)
            throw new InvalidOperationException("Unexpected pack appearance layout");

        FPackageIndex ImportOf(string name, FPackageIndex owner = null)
        {
            int index = asset.Imports.FindIndex(i => i.ObjectName.ToString() == name &&
                (owner == null || i.OuterIndex.Index == owner.Index));
            if (index < 0)
                throw new InvalidOperationException("Missing import " + name);
            return new FPackageIndex(-index - 1);
        }
        var engine = ImportOf("/Script/Engine");
        var actor = ImportOf("Actor", engine);
        var arrayLib = ImportOf("KismetArrayLibrary", engine);
        var arrayDefault = ImportOf("Default__KismetArrayLibrary", engine);
        var probeName = FName.FromString(asset, "CCSDeferredPackAppearanceProbe");
        var replayName = FName.FromString(asset, "CCSReplayPackAppearance");
        var pendingName = FName.FromString(asset, "CCSPendingPackAppearance");
        var cancelName = FName.FromString(asset, "CCSCancelPackAppearance");
        var hasTag = ImportOf("ActorHasTag", actor);
        EX_InstanceVariable Tags() => new()
        {
            Variable = new KismetPropertyPointer(new FFieldPath([FName.FromString(asset, "Tags")], actor)),
        };
        KismetExpression HasTag(FName name) => new EX_FinalFunction
        {
            StackNode = hasTag, Parameters = [new EX_NameConst { Value = name }],
        };
        EX_Context Context(FPackageIndex receiver, KismetExpression call) => new()
        {
            ObjectExpression = new EX_ObjectConst { Value = receiver },
            ContextExpression = call, Offset = Size(asset, call),
            RValuePointer = new KismetPropertyPointer(new FFieldPath([], new FPackageIndex(0))),
        };
        KismetExpression ArrayCall(string name, params KismetExpression[] args) =>
            Context(arrayDefault, new EX_FinalFunction { StackNode = ImportOf(name, arrayLib), Parameters = args });
        EX_NameConst Scope(FName name) => new() { Value = name };
        KismetExpression AddTag(FName name) => ArrayCall("Array_Set", Tags(),
            ArrayCall("Array_Length", Tags()), Scope(name), new EX_True());
        KismetExpression RemoveTag(FName name) => ArrayCall("Array_Remove", Tags(),
            ArrayCall("Array_Find", Tags(), Scope(name)));

        var outsideProbe = new EX_JumpIfNot { BooleanExpression = HasTag(probeName) };
        var falseResult = new EX_LetBool { VariableExpression = result.VariableExpression, AssignmentExpression = new EX_False() };
        outsideProbe.CodeOffset = Size(asset, outsideProbe) + Size(asset, falseResult) + Size(asset, probe.ScriptBytecode[1]);
        probe.ScriptBytecode = [outsideProbe, falseResult, probe.ScriptBytecode[1], .. probe.ScriptBytecode];

        var visual = Tree(asset, graph.ScriptBytecode).Select(r => r.Operation).OfType<EX_InstanceVariable>()
            .First(v => VariableName(v) == "bVisual");
        var continueModifiers = new EX_JumpIfNot { BooleanExpression = visual };
        var noPendingModifiers = new EX_JumpIfNot { BooleanExpression = HasTag(pendingName) };
        continueModifiers.CodeOffset = noPendingModifiers.CodeOffset =
            Size(asset, continueModifiers) + Size(asset, noPendingModifiers) + Size(asset, modifiers.ScriptBytecode[1]);
        modifiers.ScriptBytecode = [continueModifiers, noPendingModifiers, modifiers.ScriptBytecode[1], .. modifiers.ScriptBytecode];

        var granted = Tree(asset, code).Select(r => r.Operation).OfType<EX_LocalVariable>()
            .First(v => VariableName(v) == "bMaterialChanged");
        var mustUpdatePhysical = new EX_JumpIfNot { BooleanExpression = visual };
        var queue = new EX_LetBool
        {
            VariableExpression = granted,
            AssignmentExpression = new EX_LocalVirtualFunction { VirtualFunctionName = probe.ObjectName, Parameters = [] },
        };
        var notQueued = new EX_JumpIfNot { BooleanExpression = granted };
        uint tail = (uint)code.Take(code.Length - 1).Sum(op => Size(asset, op));
        var body = new List<KismetExpression>();
        uint Position() => tail + (uint)body.Sum(op => Size(asset, op));
        void When(FName tag, Action emit)
        {
            var skip = new EX_JumpIfNot { BooleanExpression = HasTag(tag) };
            body.Add(skip);
            emit();
            skip.CodeOffset = Position();
        }

        var replay = new EX_Jump();
        When(cancelName, () =>
        {
            body.Add(RemoveTag(cancelName));
            When(pendingName, () => body.Add(RemoveTag(pendingName)));
            body.Add(code[^2]);
        });
        When(replayName, () =>
        {
            body.Add(RemoveTag(replayName));
            When(pendingName, () => body.Add(RemoveTag(pendingName)));
            body.Add(replay);
        });
        body.Add(mustUpdatePhysical);
        When(pendingName, () => body.Add(code[^2]));
        body.AddRange([AddTag(probeName), queue, RemoveTag(probeName), notQueued, AddTag(pendingName), code[^2]]);
        mustUpdatePhysical.CodeOffset = notQueued.CodeOffset = replay.CodeOffset = Position();

        var jump = new EX_Jump { CodeOffset = tail };
        if (Size(asset, jump) != Size(asset, code[0]))
            throw new InvalidOperationException("Original pack appearance offsets would change");
        appearance.ScriptBytecode = [
            jump, .. code.Skip(1).Take(code.Length - 2),
            .. body, code[0], new EX_Jump { CodeOffset = Size(asset, code[0]) }, code[^1]
        ];
    }

    // Idle wet effects. Every pack's and stack's WetFX (a Niagara component with NS_WetMoney) is switched on only while
    // the object is wet, yet an inactive component keeps its render proxy: 15 000 dry packs cost about 10 FPS
    // (2026-11-22). After each WetFX.SetActive(x, ...) the patched Blueprint also calls WetFX.SetVisibility(x, false),
    // so the effect is visible exactly while it is active. Each call moves to a tail block (a jump there and back), so
    // the offsets of the original code, its jump targets and the ubergraph entry points stay the same. Every function
    // of the Blueprint is searched; `expected` is the number of such calls the stock Blueprint has.
    static void HideIdleWetEffect(UAsset asset, string label, int expected)
    {
        static string CallName(UAsset asset, KismetExpression call) => call switch
        {
            EX_VirtualFunction v => v.VirtualFunctionName.ToString(),
            EX_FinalFunction f => ObjectName(asset, f.StackNode),
            _ => "",
        };
        static KismetExpression[] Arguments(KismetExpression call) => call switch
        {
            EX_VirtualFunction v => v.Parameters,
            EX_FinalFunction f => f.Parameters,
            _ => [],
        };
        bool IsWetSwitch(KismetExpression op) =>
            op is EX_Context { ObjectExpression: EX_InstanceVariable wet } context &&
            VariableName(wet) == "WetFX" && CallName(asset, context.ContextExpression) == "SetActive";
        int sites = 0;
        foreach (var function in asset.Exports.OfType<FunctionExport>())
        {
            var code = function.ScriptBytecode;
            if (code == null || !code.Any(IsWetSwitch)) continue;
            string name = function.ObjectName.ToString();
            if (code[^1] is not EX_EndOfScript)
                throw new InvalidOperationException($"{name}: unexpected end of the bytecode");
            uint total = 0;
            foreach (var op in code.Take(code.Length - 1)) total += Size(asset, op);
            uint tail = total, offset = 0;
            var patched = new List<KismetExpression>();
            var tailCode = new List<KismetExpression>();
            foreach (var op in code.Take(code.Length - 1))
            {
                uint size = Size(asset, op);
                if (IsWetSwitch(op))
                {
                    var context = (EX_Context)op;
                    var wet = (EX_InstanceVariable)context.ObjectExpression;
                    var arguments = Arguments(context.ContextExpression);
                    if (arguments.Length != 2)
                        throw new InvalidOperationException($"{name}: WetFX.SetActive with {arguments.Length} arguments");
                    var jump = new EX_Jump {CodeOffset = tail};
                    patched.Add(jump);
                    for (uint i = Size(asset, jump); i < size; i++) patched.Add(new EX_Nothing());
                    // as the Blueprint compiler calls it when the asset already imports SceneComponent:SetVisibility
                    // (BP_MoneyStack does, for its Bill; the call by name crashed that one at startup), else by name
                    int imported = asset.Imports.FindIndex(i => i.ObjectName.ToString() == "SetVisibility" &&
                        i.OuterIndex.Index < 0 && asset.Imports[-i.OuterIndex.Index - 1].ObjectName.ToString() == "SceneComponent");
                    KismetExpression show = imported >= 0
                        ? new EX_FinalFunction
                        {
                            StackNode = new FPackageIndex(-imported - 1),
                            Parameters = [arguments[0], new EX_False()],
                        }
                        : new EX_VirtualFunction
                        {
                            VirtualFunctionName = FName.FromString(asset, "SetVisibility"),
                            Parameters = [arguments[0], new EX_False()],
                        };
                    var showContext = new EX_Context
                    {
                        ObjectExpression = wet,
                        ContextExpression = show,
                        Offset = Size(asset, show),
                        RValuePointer = context.RValuePointer,
                    };
                    var back = new EX_Jump {CodeOffset = offset + size};
                    // WETPATCH_DEBUG=jumponly: only the moved call and the jump back (bisecting a broken patch)
                    bool jumpOnly = Environment.GetEnvironmentVariable("WETPATCH_DEBUG") == "jumponly";
                    if (jumpOnly) tailCode.AddRange([op, back]); else tailCode.AddRange([op, showContext, back]);
                    tail += size + (jumpOnly ? 0 : Size(asset, showContext)) + Size(asset, back);
                    sites++;
                    Console.WriteLine($"{label} {name}: WetFX.SetActive at {offset} ({size} bytes, " +
                        $"{context.ContextExpression.GetType().Name}) also sets the visibility");
                }
                else patched.Add(op);
                offset += size;
            }
            uint check = 0;
            foreach (var op in patched) check += Size(asset, op);
            if (check != total) throw new InvalidOperationException($"{name}: original offsets would change");
            function.ScriptBytecode = [.. patched, .. tailCode, code[^1]];
        }
        if (sites != expected)
            throw new InvalidOperationException($"{label}: expected {expected} WetFX.SetActive calls, found {sites}");
        Console.WriteLine($"{label}: WetFX visible only while active");
    }

    // The widget's Tick stub calls its ubergraph at 2180. Keep the two persistent frame assignments
    // and the unmodified graph, including direct refreshes from Construct and inventory events.
    static void PaceInventoryHints(UAsset asset)
    {
        var tick = Function(asset, "Tick");
        var code = tick.ScriptBytecode;
        const string graphName = "ExecuteUbergraph_W_InventoryHint";
        var graph = Function(asset, graphName);
        if (code.Length != 5 || tick.ScriptBytecodeSize != 54 ||
            code[0] is not EX_LetValueOnPersistentFrame || code[1] is not EX_LetValueOnPersistentFrame ||
            code[2] is not EX_LocalFinalFunction entry || ObjectName(asset, entry.StackNode) != graphName ||
            entry.Parameters is not [EX_IntConst { Value: 2180 }] ||
            code[3] is not EX_Return || code[4] is not EX_EndOfScript ||
            !Tree(asset, graph.ScriptBytecode).Any(t => t.Offset == 2180 &&
                t.Operation is EX_LocalVirtualFunction call && call.VirtualFunctionName.ToString() == "UpdatePrompts"))
            throw new InvalidOperationException("Unexpected inventory hint Tick");

        int engine = asset.Imports.FindIndex(e => e.ObjectName.ToString() == "/Script/Engine");
        if (engine < 0) throw new InvalidOperationException("Engine import missing");
        FPackageIndex Native(string name, FPackageIndex parent, string kind)
        {
            int i = asset.Imports.FindIndex(e => e.ObjectName.ToString() == name && e.OuterIndex.Index == parent.Index);
            if (i >= 0) return new FPackageIndex(-1 - i);
            asset.Imports.Add(new Import("/Script/CoreUObject", kind, parent, name, false, asset));
            return new FPackageIndex(-asset.Imports.Count);
        }
        var kismet = Native("KismetSystemLibrary", new FPackageIndex(-1 - engine), "Class");
        var gameplay = Native("GameplayStatics", new FPackageIndex(-1 - engine), "Class");
        var stock = new EX_JumpIfNot {BooleanExpression = new EX_CallMath {
            StackNode = Native("K2_IsTimerActive", kismet, "Function"),
            Parameters = [new EX_Self(), new EX_StringConst {Value = "UpdatePrompts"}]}};
        // World timers stop during pause. Continue ticking the menu UI in that case.
        var skip = new EX_JumpIfNot {BooleanExpression = new EX_CallMath {
            StackNode = Native("IsGamePaused", gameplay, "Function"), Parameters = [new EX_Self()]}};
        stock.CodeOffset = Size(asset, code[0]) + Size(asset, code[1]) + Size(asset, stock) + Size(asset, skip);
        skip.CodeOffset = stock.CodeOffset + Size(asset, entry);
        // Loaded with this script, after Return. Lua checks this name before starting any timers.
        var marker = new EX_NameConst {Value = FName.FromString(asset, "CCSPerfInventoryTickV1")};
        tick.ScriptBytecode = [code[0], code[1], stock, skip, entry, code[3], marker, code[4]];
    }

    public static void Run(string mode, string input, string mappings, string output)
    {
        static string Hash(string path) => Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(File.ReadAllBytes(path)));
        if (mode == "perf-inventory-hints" &&
            (Hash(input) != "5E672A8B1CDDB5171B4228D6FE345076375CC6F91B75228DF2333CFA360F0805" ||
             Hash(Path.ChangeExtension(input, ".uexp")) != "D0FAD8635CB30F95DE46D1D1124F797942C484A39B66A743E00F7559E99A0AAB"))
            throw new InvalidOperationException("Unverified stock inventory hint widget");
        if (mode == "perf-coin-roll")
        {
            if (Hash(input) != "4459F0A17DF9269DF16150E6D5BF60886C9F8B26CA7137172EF496978B3F2D48" ||
                Hash(Path.ChangeExtension(input, ".uexp")) != "82FB4A0BE77D17512FDD4234F1DB778B322B4EB2C7F3126D2D165D02C1C6D83C")
                throw new InvalidOperationException("The stock coin roll asset differs from the verified scale implementation");
        }
        var asset = new UAsset(input, EngineVersion.VER_UE5_4, Mappings.Load(mappings));
        if (mode == "perf-pack") PackMaterials(asset);
        else if (mode == "perf-inventory-hints") PaceInventoryHints(asset);
        else if (mode == "perf-pack-init") SkipRepeatedPackAppearance(asset);
        else if (mode == "perf-coin-roll") ReuseCoinRollScale(asset);
        else if (mode == "parallel-coin-roll") UsePreparedCoinComposition(asset);
        else if (mode == "perf-pack-batch") DeferPackAppearance(asset);
        else if (mode == "perf-pack-wet") HideIdleWetEffect(asset, "BP_MoneyPack", 3);
        else if (mode == "perf-stack-wet") HideIdleWetEffect(asset, "BP_MoneyStack", 1);
        else if (mode == "rewrite") { }  // no change: checks that UAssetAPI writes the asset back as it was
        else if (mode == "dump-code")
        {
            // the ubergraph's statements from offset 3000 on: offset, size, type, jump targets, called function
            foreach (var f in asset.Exports.OfType<FunctionExport>())
            {
                string only = Environment.GetEnvironmentVariable("DUMP_FN") ?? "";
                if (f.ScriptBytecode == null || !f.ObjectName.ToString().StartsWith(only == "" ? "ExecuteUbergraph" : only)) continue;
                uint at = 0;
                foreach (var op in f.ScriptBytecode)
                {
                    uint size = Size(asset, op);
                    if (at >= 3000 || only != "")
                    {
                        string extra = op switch
                        {
                            EX_Jump j => $" -> {j.CodeOffset}",
                            EX_JumpIfNot j => $" ifnot -> {j.CodeOffset}",
                            EX_PushExecutionFlow p => $" push {p.PushingAddress}",
                            EX_Context c => $" ctx offset {c.Offset} call {c.ContextExpression.GetType().Name} " +
                                (c.ContextExpression is EX_VirtualFunction v ? v.VirtualFunctionName.ToString() :
                                 c.ContextExpression is EX_FinalFunction ff ? ObjectName(asset, ff.StackNode) : "") +
                                $" rvalue {c.RValuePointer?.New?.Path?.Length ?? -1}/{c.RValuePointer?.Old?.Index ?? 0}",
                            _ => "",
                        };
                        Console.WriteLine($"{f.ObjectName} {at,5} {size,4} {op.GetType().Name}{extra}");
                    }
                    at += size;
                }
            }
            return;
        }
        else if (mode == "bytecode-size")
        {
            // per function: the in-memory bytecode size stored in the asset against the sum of the visited sizes
            foreach (var f in asset.Exports.OfType<FunctionExport>())
            {
                if (f.ScriptBytecode == null) continue;
                uint sum = 0;
                foreach (var op in f.ScriptBytecode) sum += Size(asset, op);
                Console.WriteLine($"{f.ObjectName}: stored {f.ScriptBytecodeSize}, visited {sum}{(sum != f.ScriptBytecodeSize ? "  MISMATCH" : "")}");
            }
            return;
        }
        else OrderLayout(asset);
        Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(output))!);
        if (File.Exists(output) || File.Exists(Path.ChangeExtension(output, ".uexp")))
            throw new IOException("Choose a fresh Blueprint output path");
        asset.Write(output);
        var verify = new UAsset(output, EngineVersion.VER_UE5_4, Mappings.Load(mappings));
        if (mode == "perf-inventory-hints")
        {
            var tick = Function(verify, "Tick");
            var code = tick.ScriptBytecode;
            if (code.Length != 8 || code[2] is not EX_JumpIfNot stock || code[3] is not EX_JumpIfNot skip ||
                code[6] is not EX_NameConst tag || tag.Value.ToString() != "CCSPerfInventoryTickV1" ||
                stock.CodeOffset != code.Take(4).Sum(op => Size(verify, op)) ||
                skip.CodeOffset != code.Take(5).Sum(op => Size(verify, op)) ||
                tick.ScriptBytecodeSize != code.Sum(op => Size(verify, op)))
                throw new InvalidOperationException("Inventory hint branch verification failed");
            Console.WriteLine($"Inventory hint Tick verified, {tick.ScriptBytecodeSize} bytes");
            return;
        }
        var function = Function(verify, mode == "perf-pack-batch" ? "UpdateMaterials" : mode == "perf-pack-wet" ? "Deinitialize" : mode is "perf-stack-wet" or "rewrite" ? "ExecuteUbergraph_BP_MoneyStack" :
            mode is "perf-coin-roll" or "parallel-coin-roll" ? "UpdateVisuals" : mode == "perf-pack-init" ? "Initialize" :
            mode == "perf-pack" ? "Get Desired Pack Material" : "GenerateStartingMoney");
        if (function.ScriptBytecode == null || function.ScriptBytecode.Length == 0)
            throw new InvalidOperationException("Saved Blueprint could not be read back");
    }
}
