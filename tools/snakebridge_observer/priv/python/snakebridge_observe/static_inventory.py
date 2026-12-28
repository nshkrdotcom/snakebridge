"""Read one trusted source module without importing it or evaluating defaults."""
import ast
import hashlib


def typing_forms(body):
    """Only directly imported typing forms can establish a union or overload."""
    forms = {}
    modules = ("typing", "typing_extensions")
    for item in body:
        if isinstance(item, ast.Import):
            for name in item.names:
                local = name.asname or name.name.split(".")[0]
                forms[local] = "module" if name.name in modules else None
        elif isinstance(item, ast.ImportFrom):
            trusted = not item.level and item.module in modules
            for name in item.names:
                known = trusted and name.name in ("overload", "Optional", "Union")
                forms[name.asname or name.name] = name.name if known else None
        elif isinstance(item, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
            forms[item.name] = None
        elif isinstance(item, (ast.Assign, ast.AnnAssign)):
            for target in item.targets if isinstance(item, ast.Assign) else [item.target]:
                if isinstance(target, ast.Name):
                    forms[target.id] = None
    return forms


def typing_form(node, forms):
    if isinstance(node, ast.Name):
        return forms.get(node.id)
    if (isinstance(node, ast.Attribute) and isinstance(node.value, ast.Name)
            and forms.get(node.value.id) == "module"):
        return node.attr
    return None


def annotation(node, forms, *, quoted=False):
    """Missing has no arms. An unsupported arm remains explicit evidence."""
    if node is None:
        return []
    if isinstance(node, ast.Constant) and isinstance(node.value, str) and not quoted:
        try:
            return annotation(ast.parse(node.value, mode="eval").body, forms, quoted=True)
        except SyntaxError:
            return [{"unsupported": node.value}]
    if isinstance(node, ast.Constant) and node.value is None:
        return ["None"]
    if isinstance(node, ast.Name):
        return [node.id]
    if isinstance(node, ast.BinOp) and isinstance(node.op, ast.BitOr):
        return annotation(node.left, forms, quoted=quoted) + annotation(node.right, forms, quoted=quoted)
    if isinstance(node, ast.Subscript):
        form = typing_form(node.value, forms)
        parts = node.slice.elts if isinstance(node.slice, ast.Tuple) else [node.slice]
        if form == "Union" and parts:
            return [arm for part in parts for arm in annotation(part, forms, quoted=quoted)]
        if form == "Optional" and len(parts) == 1:
            return annotation(parts[0], forms, quoted=quoted) + ["None"]
    return [{"unsupported": ast.unparse(node)}]


def inventory(module, path, *, stub=False):
    with open(path, "rb") as source:
        raw = source.read(4_194_305)
    if len(raw) > 4_194_304:
        raise ValueError("source_limit")
    evidence = {"source": "python_ast", "sha256": hashlib.sha256(raw).hexdigest()}
    symbols, failures = [], []
    body = ast.parse(raw).body
    forms = typing_forms(body) if stub else {}
    for item in body:
        if not isinstance(item, (ast.FunctionDef, ast.AsyncFunctionDef)) or item.name.startswith("_"):
            continue
        route = [module, item.name]
        overloaded = stub and len(item.decorator_list) == 1 and typing_form(item.decorator_list[0], forms) == "overload"
        if ((item.decorator_list and not overloaded) or isinstance(item, ast.AsyncFunctionDef) or
                any(isinstance(n, (ast.Yield, ast.YieldFrom)) for n in ast.walk(item))):
            failures.append({"identity": route, "availability": "inspection_error",
                             "reason": "requires_reviewed_lowering"})
            continue
        args = item.args
        parameters = []

        def add(arg, kind, optional=False):
            parameters.append({"name": arg.arg, "kind": kind,
                               "default": {"status": "present_unknown" if optional else "missing"}})

            if stub:
                parameters[-1]["alternatives"] = annotation(arg.annotation, forms)

        positional = args.posonlyargs + args.args
        for i, arg in enumerate(positional):
            add(arg, "positional_only" if i < len(args.posonlyargs) else "positional_or_keyword",
                i >= len(positional) - len(args.defaults))
        if args.vararg:
            add(args.vararg, "var_positional")
        for arg, default in zip(args.kwonlyargs, args.kw_defaults):
            add(arg, "keyword_only", default is not None)
        if args.kwarg:
            add(args.kwarg, "var_keyword")
        symbols.append({"identity": route, "route": {"module": module, "path": [item.name]},
                        "kind": "call", "provenance": evidence,
                        "signatures": [{"parameters": parameters, "provenance": evidence}],
                        "doc": ast.get_docstring(item) or ""})
        if stub:
            symbols[-1]["overload"] = overloaded
            symbols[-1]["signatures"][0]["alternatives"] = annotation(item.returns, forms)
    return {**({"sha256": evidence["sha256"]} if stub else {}), "schema": "snakebridge.observation/2", "root": module, "symbols": symbols,
            "failures": failures, "coverage": "source_module_public_functions"}
