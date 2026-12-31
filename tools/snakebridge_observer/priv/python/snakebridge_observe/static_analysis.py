"""Author-time Python static discovery (`griffe` + typeshed) and overload/drift
oracle (`mypy --output=json` + `mypy.stubtest`).

Runs strictly in the author-time observer environment (never installed into
deployed target runtime virtualenvs). Inspects target site-packages statically
with zero third-party code execution by default.
"""
from __future__ import annotations

from .arguments import Arguments
from .native_owner import Owner
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from typing import Any

import griffe
import mypy

_SCALAR_MAP = {
    "str": "string",
    "builtins.str": "string",
    "bytes": "bytes",
    "builtins.bytes": "bytes",
    "int": "i64",
    "builtins.int": "i64",
    "bool": "boolean",
    "builtins.bool": "boolean",
    "float": "float",
    "builtins.float": "float",
    "None": "null",
    "builtins.None": "null",
    "Any": "any",
    "typing.Any": "any",
}

_SNAKE_TO_PY = {
    "string": "str",
    "bytes": "bytes",
    "i64": "int",
    "boolean": "bool",
    "float": "float",
    "json": "Any",
    "handle": "Any",
    "list": "list[Any]",
    "null": "None",
}

_PARAM_KINDS = {
    griffe.ParameterKind.positional_only: "positional_only",
    griffe.ParameterKind.positional_or_keyword: "positional_or_keyword",
    griffe.ParameterKind.var_positional: "var_positional",
    griffe.ParameterKind.keyword_only: "keyword_only",
    griffe.ParameterKind.var_keyword: "var_keyword",
}

# Structural C/Rust extension stubtest noise that does not indicate parameter/default drift
_STUBTEST_NOISE_SUBSTRINGS = (
    "__all__ is not present in stub",
    "cannot be subclassed at runtime, but isn't marked with @final",
    "is a disjoint base at runtime, but isn't marked with @disjoint_base",
)


def typeshed_stdlib_dir() -> Path | None:
    cand = Path(mypy.__file__).resolve().parent / "typeshed" / "stdlib"
    return cand if cand.is_dir() else None


def _expr_str(expr: Any) -> str | None:
    if expr is None:
        return None
    try:
        return str(expr)
    except Exception:
        return None


def _safe_resolve_alias(member: Any) -> tuple[Any, list[str] | None, str | None]:
    """Safely resolve a griffe Alias without crashing on external unresolved aliases."""
    if not getattr(member, "is_alias", False):
        target_path = getattr(member, "path", None)
        return member, target_path.split(".") if isinstance(target_path, str) else None, None
    try:
        target = member.final_target
        tpath = getattr(target, "path", None)
        return target, tpath.split(".") if isinstance(tpath, str) else None, None
    except Exception as exc:
        raw_target = getattr(member, "target_path", None)
        return None, raw_target.split(".") if isinstance(raw_target, str) else None, f"unresolved_alias:{exc}"


def _load_griffe_module(
    module_name: str,
    search_paths: list[str],
    allow_inspection: bool = False,
) -> tuple[Any | None, str, str | None]:
    """Load a module via griffe static-first, automatically merging bundled typeshed
    stubs for stdlib packages AND single-file stdlib modules (e.g. `gzip.pyi`, `re.pyi`)."""
    ts = typeshed_stdlib_dir()
    base_paths = [p for p in search_paths if p and os.path.isdir(p)]

    # 1. Try loading from target site-packages / stdlib search paths
    loaded = None
    source_kind = "static_ast"
    load_err = None
    try:
        loaded = griffe.load(
            module_name,
            search_paths=base_paths or None,
            allow_inspection=allow_inspection,
            resolve_aliases=False,
        )
    except Exception as exc:
        load_err = str(exc)

    # 2. If stdlib typeshed exists, merge package stubs or single-file .pyi stubs
    if ts is not None:
        parts = module_name.split(".")
        pkg_stub = ts.joinpath(*parts, "__init__.pyi")
        file_stub = ts.joinpath(*parts).with_suffix(".pyi")

        if loaded is None and pkg_stub.is_file():
            try:
                loaded = griffe.load(
                    module_name,
                    search_paths=[str(ts), *base_paths],
                    allow_inspection=False,
                    resolve_aliases=False,
                )
                source_kind = "typeshed"
                load_err = None
            except Exception as exc:
                load_err = str(exc)
        elif loaded is not None and file_stub.is_file():
            # Phase 1.5 proven fix for single-file stdlib stubs (`gzip.pyi`, `re.pyi`, `base64.pyi`):
            # `griffe.visit` + `griffe.merge_stubs` grafts types & @overloads while keeping docstrings!
            try:
                stub_code = file_stub.read_text(encoding="utf-8")
                stub_mod = griffe.visit(module_name, filepath=file_stub, code=stub_code)
                griffe.merge_stubs(loaded, stub_mod)
                source_kind = "typeshed"
            except Exception:
                pass
        elif loaded is not None and pkg_stub.is_file():
            try:
                stub_mod = griffe.load(
                    module_name,
                    search_paths=[str(ts)],
                    allow_inspection=False,
                    resolve_aliases=False,
                )
                griffe.merge_stubs(loaded, stub_mod)
                source_kind = "typeshed"
            except Exception:
                pass

    if loaded is not None:
        fp = getattr(loaded, "filepath", None)
        if isinstance(fp, Path) and fp.suffix == ".pyi":
            source_kind = "pyi_stub"
        elif isinstance(fp, list) and any(isinstance(p, Path) and p.suffix == ".pyi" for p in fp):
            source_kind = "pyi_stub"

    return loaded, source_kind, load_err


def _serialize_parameter(param: Any) -> dict[str, Any]:
    kind = _PARAM_KINDS.get(param.kind, "positional_or_keyword")
    has_default = param.default is not None
    default_repr = _expr_str(param.default) if has_default else None
    ann = _expr_str(param.annotation)
    return {
        "name": param.name,
        "kind": kind,
        "has_default": has_default,
        "default_repr": default_repr,
        "type_raw": ann or "unknown",
    }


def _serialize_function(
    func: Any,
    module_name: str,
    path_parts: list[str],
    final_target: list[str] | None,
    source_kind: str,
    receiver: dict[str, Any] | None = None,
) -> dict[str, Any]:
    labels = set(getattr(func, "labels", set()) or set())
    is_async = "async" in labels
    params = [_serialize_parameter(p) for p in func.parameters]
    if receiver and params and params[0]["name"] in ("self", "cls"):
        params = params[1:]
    ret_raw = _expr_str(func.returns) or "unknown"

    overloads = []
    for ov in getattr(func, "overloads", None) or []:
        ov_params = [_serialize_parameter(p) for p in ov.parameters]
        if receiver and ov_params and ov_params[0]["name"] in ("self", "cls"):
            ov_params = ov_params[1:]
        overloads.append({
            "parameters": ov_params,
            "returns_raw": _expr_str(ov.returns) or "unknown",
        })

    loss_reasons = []
    if is_async:
        loss_reasons.append({"reason": "async_function", "detail": "async def requires activity adapter"})
    if receiver is not None:
        loss_reasons.append({"reason": "opaque_receiver", "detail": f"method on {receiver.get('owner')}"})
    if any("Callable" in (p.get("type_raw") or "") for p in params):
        loss_reasons.append({"reason": "callback_param", "detail": "Callable parameter requires callback lowering"})
    if overloads:
        loss_reasons.append({"reason": "overloaded_callable", "detail": f"{len(overloads)} @overload signatures"})

    if is_async:
        eligibility = "unsupported"
    elif receiver is not None:
        eligibility = "needs_handle"
    elif overloads or ret_raw == "unknown" or any(p["type_raw"] == "unknown" for p in params):
        eligibility = "needs_declaration"
    else:
        eligibility = "direct"

    doc_obj = getattr(func, "docstring", None)
    doc = doc_obj.value if doc_obj is not None else ""

    return {
        "identity": [module_name, *path_parts],
        "final_target": final_target or [module_name, *path_parts],
        "kind": receiver["kind"] if receiver else "call",
        "activity": "async" if is_async else "sync",
        "discovery_source": source_kind,
        "receiver": receiver,
        "parameters": params,
        "returns_raw": ret_raw,
        "overloads": overloads,
        "eligibility": eligibility,
        "loss_reasons": loss_reasons,
        "doc": doc,
    }


def extract_module_griffe(
    module_name: str,
    search_paths: list[str],
    receivers: list[str] | None = None,
    allow_inspection: bool = False,
) -> dict[str, Any]:
    """Extract static public API facts from `module_name` via griffe + typeshed."""
    loaded, source_kind, load_err = _load_griffe_module(
        module_name, search_paths, allow_inspection=allow_inspection
    )
    if loaded is None:
        return {
            "module": module_name,
            "loaded": False,
            "source_kind": "unavailable",
            "error": load_err,
            "items": {},
            "classes": {},
            "stub_sha256": None,
        }

    # Hash adjacent or package .pyi stub if present
    stub_sha = None
    fp = getattr(loaded, "filepath", None)
    fps = fp if isinstance(fp, list) else ([fp] if isinstance(fp, Path) else [])
    for p in fps:
        if isinstance(p, Path) and p.with_suffix(".pyi").is_file():
            p = p.with_suffix(".pyi")
            stub_sha = hashlib.sha256(p.read_bytes()).hexdigest()
            break

    if source_kind == "typeshed":
        stub = typeshed_stdlib_dir().joinpath(*module_name.split("."))
        path = stub / "__init__.pyi" if stub.is_dir() else stub.with_suffix(".pyi")
        stub_sha = hashlib.sha256(path.read_bytes()).hexdigest()

    exports = getattr(loaded, "exports", None)
    if isinstance(exports, (list, tuple, set)):
        public_names = [n for n in exports if isinstance(n, str)]
    else:
        public_names = [n for n in loaded.members.keys() if not n.startswith("_")]

    items: dict[str, Any] = {}
    classes: dict[str, Any] = {}
    requested_receivers = set(receivers or [])

    for name in sorted(set(public_names)):
        if name not in loaded.members:
            continue
        member = loaded.members[name]
        target, final_target, alias_err = _safe_resolve_alias(member)
        if target is None:
            items[name] = {
                "identity": [module_name, name],
                "final_target": final_target,
                "kind": "unknown",
                "discovery_source": source_kind,
                "eligibility": "unsupported",
                "loss_reasons": [{"reason": "unresolved_alias", "detail": alias_err}],
            }
            continue

        if getattr(target, "is_function", False):
            items[name] = _serialize_function(
                target, module_name, [name], final_target, source_kind, receiver=None
            )
        elif getattr(target, "is_class", False):
            bases = [_expr_str(b) for b in getattr(target, "bases", [])]
            classes[name] = {
                "identity": [module_name, name],
                "final_target": final_target,
                "bases": [b for b in bases if b],
            }
            if name in requested_receivers or not requested_receivers:
                for mname, mmember in sorted(target.members.items()):
                    if mname.startswith("_") and mname != "__init__":
                        continue
                    mtarget, mfinal, _ = _safe_resolve_alias(mmember)
                    if mtarget is None:
                        continue
                    if getattr(mtarget, "is_attribute", False) and (
                        "instance-attribute" in mtarget.labels or "property" in mtarget.labels
                    ):
                        items[f"{name}.{mname}"] = {
                            "kind": "attr",
                            "final_target": mfinal,
                            "discovery_source": source_kind,
                            "returns_raw": _expr_str(getattr(mtarget, "annotation", None)) or "unknown",
                        }
                    if getattr(mtarget, "is_function", False):
                        labels = set(getattr(mtarget, "labels", set()) or set())
                        if mname == "__init__":
                            rkind = "constructor"
                        elif "staticmethod" in labels:
                            rkind = "static_method"
                        elif "classmethod" in labels:
                            rkind = "class_method"
                        else:
                            rkind = "method"
                        rec = {"kind": rkind, "owner": name}
                        items[f"{name}.{mname}"] = _serialize_function(
                            mtarget, module_name, [name, mname], mfinal, source_kind, receiver=rec
                        )

    return {
        "module": module_name,
        "loaded": True,
        "source_kind": source_kind,
        "error": None,
        "items": items,
        "classes": classes,
        "stub_sha256": stub_sha,
    }


def _extract_revealed_type(message: str) -> str | None:
    m = re.search(r'Revealed type is "([^"]+)"', message)
    return m.group(1) if m else None


def _normalize_mypy_type(raw: str) -> str:
    """Normalize mypy revealed type string into SnakeBridge's closed wire domain when unambiguous."""
    cleaned = raw.replace("builtins.", "").strip()
    # Strip trailing `*` inference markers emitted by mypy (e.g. `builtins.list[builtins.int*]`)
    cleaned = cleaned.replace("*", "")
    if cleaned in _SCALAR_MAP:
        return _SCALAR_MAP[cleaned]
    if cleaned in ("Any", "typing.Any"):
        return "any"
    return cleaned


def _is_excluded_mypypath(path: str) -> bool:
    p = Path(path)
    if p.name in ("site-packages", "dist-packages"):
        return True
    return (p / "os.py").is_file() and (p / "gzip.py").is_file()


def run_mypy_oracle(
    target_python: str,
    projections: list[dict[str, Any]],
    search_paths: list[str] | None = None,
    *, owner=None,
) -> dict[str, Any]:
    """Batched `mypy --follow-imports=silent --output=json` call-site overload oracle.

    Each projection entry:
      {
        "id": "<route key>",
        "module": "gzip",
        "symbol": "open",
        "positional": ["str", "Literal['rb']"],
        "keywords": {"compresslevel": "int"},
        "split_bool_kw": "in_place" | null,
        "literal_discriminants": ["rb"] | [],
        "expected_return": "bytes" | null
      }
    """
    if not projections:
        return {"ok": True, "results": {}, "definition_overlaps": {}}
    if owner is None:
        receipt = Path(tempfile.mkdtemp(prefix="snakebridge-mypy-owner-")) / "owner.json"
        with Owner(60000, receipt, [sys.executable, target_python]) as original:
            return run_mypy_oracle(target_python, projections, search_paths, owner=original)

    lines = [
        "from __future__ import annotations",
        "from typing import Any, Literal, Sequence, Mapping",
    ]
    modules_set = {p["module"] for p in projections}
    for p in projections:
        for extra in p.get("extra_modules") or []:
            modules_set.add(extra)
    modules = sorted(modules_set)
    for idx, mod in enumerate(modules):
        lines.append(f"import {mod} as _mod_{idx}")
    mod_alias = {mod: f"_mod_{idx}" for idx, mod in enumerate(modules)}

    def _rewrite_type_expr(ty_expr: str) -> str:
        # Replace longest module prefixes first so `xml.etree.ElementTree.Element` -> `_mod_0.Element`
        out = ty_expr
        for mod in sorted(mod_alias.keys(), key=len, reverse=True):
            out = out.replace(mod + ".", mod_alias[mod] + ".")
        return out

    # Collect parameter declarations for `def _verify(...) -> None:` (Phase 1.5 harness rule:
    # typed function parameters prevent Unbound errors and keep mypy/pyright consistent)
    probe_meta: dict[int, tuple[str, str]] = {}  # line_no -> (proj_id, variant_tag)
    fn_params: list[str] = []
    body_lines: list[str] = []
    p_counter = 0

    for proj in projections:
        pid = proj["id"]
        alias = mod_alias[proj["module"]]
        sym = proj["symbol"]
        receiver = proj.get("receiver")
        pos_types: list[str] = proj.get("positional", [])
        kw_types: dict[str, str] = proj.get("keywords", {})
        split_bool_kw = proj.get("split_bool_kw")

        variants = [("true", "True"), ("false", "False")] if split_bool_kw else [("main", None)]
        for vtag, bool_lit in variants:
            call_args = []
            recv_name = None
            if receiver:
                recv_name = f"_r{p_counter}"
                p_counter += 1
                fn_params.append(f"{recv_name}: {_rewrite_type_expr(receiver)}")
            for ty in pos_types:
                if ty.startswith("Literal[") and ty.endswith("]"):
                    inner = ty[len("Literal[") : -1]
                    if "," not in inner:
                        call_args.append(inner)
                        continue
                pname = f"_p{p_counter}"
                p_counter += 1
                fn_params.append(f"{pname}: {_rewrite_type_expr(ty)}")
                call_args.append(pname)
            for k, ty in sorted(kw_types.items()):
                if split_bool_kw and k == split_bool_kw and bool_lit is not None:
                    call_args.append(f"{k}={bool_lit}")
                elif ty.startswith("Literal[") and ty.endswith("]") and "," not in ty:
                    inner = ty[len("Literal[") : -1]
                    call_args.append(f"{k}={inner}")
                else:
                    pname = f"_p{p_counter}"
                    p_counter += 1
                    fn_params.append(f"{pname}: {_rewrite_type_expr(ty)}")
                    call_args.append(f"{k}={pname}")
            if recv_name is not None:
                meth = sym.split(".")[-1]
                body_lines.append((pid, vtag, f"    reveal_type({recv_name}.{meth}({', '.join(call_args)}))"))
            else:
                body_lines.append((pid, vtag, f"    reveal_type({alias}.{sym}({', '.join(call_args)}))"))

    lines.append(f"def _verify({', '.join(fn_params)}) -> None:")
    for pid, vtag, code_line in body_lines:
        line_no = len(lines) + 1
        lines.append(code_line)
        probe_meta[line_no] = (pid, vtag)

    with tempfile.TemporaryDirectory(prefix="sb-mypy-") as tmpdir:
        probe_file = Path(tmpdir) / "_verify.py"
        probe_file.write_text("\n".join(lines) + "\n", encoding="utf-8")

        env = dict(os.environ)
        env.pop("MYPYPATH", None)
        if search_paths:
            # Never pass stdlib or site-packages in MYPYPATH — mypy --python-executable
            # discovers both automatically and rejects site-packages in MYPYPATH.
            parts = [p for p in search_paths if p and os.path.isdir(p) and not _is_excluded_mypypath(p)]
            if parts:
                env["MYPYPATH"] = os.pathsep.join(parts)

        cmd = [
            sys.executable,
            "-m",
            "mypy",
            "--python-executable",
            target_python,
            "--follow-imports=silent",
            "--output=json",
            "--no-error-summary",
            "--show-error-codes",
            "--cache-dir",
            str(Path(tmpdir) / ".mypy_cache"),
            str(probe_file),
        ]
        proc = owner.run(cmd, env=env)
        proc.stdout, proc.stderr = proc.stdout.decode("utf8", errors="replace"), proc.stderr.decode("utf8", errors="replace")
        if proc.returncode == 2:
            return {
                "ok": False,
                "error": (proc.stderr or proc.stdout).strip() or "mypy_fatal_error",
                "results": {},
            }

    by_proj: dict[str, dict[str, Any]] = {
        p["id"]: {
            "ok": True,
            "revealed_raw": [],
            "revealed_normalized": [],
            "errors": [],
            "overload_policy": "monomorphic",
            "warnings": [],
        }
        for p in projections
    }

    for line in proc.stdout.splitlines():
        line = line.strip()
        if not line or not line.startswith("{"):
            continue
        try:
            diag = json.loads(line)
        except json.JSONDecodeError:
            continue
        line_no = diag.get("line")
        if Path(diag.get("file", "")).name != "_verify.py" or line_no not in probe_meta:
            if diag.get("severity") == "error":
                return {"ok": False, "error": diag.get("message"), "results": {}}
            continue
        pid, _vtag = probe_meta[line_no]
        entry = by_proj[pid]
        sev = diag.get("severity")
        msg = diag.get("message", "")
        code = diag.get("code")
        if sev == "note" and "Revealed type is" in msg:
            rev = _extract_revealed_type(msg)
            if rev:
                entry["revealed_raw"].append(rev)
                entry["revealed_normalized"].append(_normalize_mypy_type(rev))
        elif sev == "error":
            entry["ok"] = False
            entry["errors"].append({"code": code, "message": msg})

    def _is_multi_type_union(raw_ty: str) -> bool:
        if "|" not in raw_ty:
            return False
        arms = [a.strip() for a in raw_ty.split("|")]
        non_none = [a for a in arms if a not in ("None", "builtins.NoneType", "NoneType")]
        # Optional[T] (`T | None`) on a single revealed type is monomorphic, not a multi-type union.
        return len(non_none) != 1

    # Post-process bool-split unions and catch-all overload fallback guardrail
    for proj in projections:
        pid = proj["id"]
        entry = by_proj[pid]
        uniq_raw = list(dict.fromkeys(entry["revealed_raw"]))
        uniq_norm = list(dict.fromkeys(entry["revealed_normalized"]))
        entry["revealed_raw"] = uniq_raw
        entry["revealed_normalized"] = uniq_norm
        if not uniq_raw or any(re.search(r"\bAny\b", r) for r in uniq_raw):
            entry["overload_policy"] = "unverified"
        elif len(uniq_raw) > 1 or any(_is_multi_type_union(r) for r in uniq_raw):
            entry["overload_policy"] = "union_fallback"
        # Catch-all guardrail: if a Literal discriminant (e.g. mode="rb") yielded a union
        # return type (meaning mypy fell through to a wide `mode: str` catch-all overload), flag it!
        if proj.get("literal_discriminants") and any(_is_multi_type_union(r) for r in uniq_raw):
            entry["warnings"].append({
                "reason": "catchall_overload_fallback",
                "detail": f"Literal discriminant fell through to union return `{uniq_raw[0]}`",
            })

    return {"ok": True, "results": by_proj}


def run_stubtest_drift(
    target_python: str,
    module_name: str,
    search_paths: list[str] | None = None,
    *, owner=None,
) -> dict[str, Any]:
    """Run `mypy.stubtest` to detect `.py` vs `.pyi` parameter/default drift that
    `griffe.merge_stubs` silently drops (`merger.py:48-57`)."""
    if owner is None:
        receipt = Path(tempfile.mkdtemp(prefix="snakebridge-stubtest-owner-")) / "owner.json"
        with Owner(30000, receipt, [sys.executable, target_python]) as original:
            return run_stubtest_drift(target_python, module_name, search_paths, owner=original)
    # Use the target interpreter with author-only checker modules.
    env = dict(os.environ)
    env.pop("MYPYPATH", None)
    if search_paths:
        py_parts = [p for p in search_paths if p and os.path.isdir(p)]
        mypy_parts = [p for p in py_parts if not _is_excluded_mypypath(p)]
        if mypy_parts:
            env["MYPYPATH"] = os.pathsep.join(mypy_parts)

    env["PYTHONPATH"] = os.pathsep.join([str(Path(mypy.__file__).resolve().parent.parent),
                                        *list(search_paths or [])])
    cmd = [
        target_python,
        "-B",
        "-m",
        "mypy.stubtest",
        "--ignore-missing-stub",
        "--concise",
        module_name,
    ]
    try:
        with tempfile.TemporaryDirectory(prefix="sb-stubs-") as work:
            proc = owner.run(cmd, env=env, cwd=work)
            proc.stdout, proc.stderr = proc.stdout.decode("utf8", errors="replace"), proc.stderr.decode("utf8", errors="replace")
    except RuntimeError as error:
        if str(error) != "observation_timeout":
            raise
        return {"checked": False, "drifts": [], "error": "stubtest_timeout"}

    if proc.returncode not in (0, 1) or (proc.returncode and not proc.stdout.strip()):
        return {"checked": False, "drifts": [], "error": proc.stderr.strip() or "stubtest_failed"}
    drifts = []
    for line in proc.stdout.splitlines():
        line = line.strip()
        if not line:
            continue
        if any(noise in line for noise in _STUBTEST_NOISE_SUBSTRINGS):
            continue
        # Handle both `error: pkg.fn is inconsistent...` and `--concise` `pkg.fn is inconsistent...`
        if line.startswith(("error: not checking", "error: failed", "error: cannot")) or "failed to find stubs" in line:
            return {"checked": False, "drifts": [], "error": line}
        if proc.returncode:
            cleaned = line[len("error:") :].strip() if line.startswith("error:") else line
            m = re.match(r"([^\s]+)\s+(.*)", cleaned)
            symbol = m.group(1) if m else module_name
            detail = m.group(2) if m else cleaned
            drifts.append({"symbol": symbol, "detail": detail})

    return {"checked": True, "exit_code": proc.returncode, "drifts": drifts}


def main() -> None:
    parser = Arguments(repeatable=('--search-path', '--receiver'), description="Author-time Python static analysis (griffe + mypy)")
    parser.add_argument("--module", required=True)
    parser.add_argument("--owner-receipt", required=True)
    parser.add_argument("--timeout-ms", required=True, type=int)
    parser.add_argument("--original-end-ns", type=int)
    parser.add_argument("--target-python", required=True)
    parser.add_argument("--search-path", action="append", default=[])
    parser.add_argument("--receiver", action="append", default=[])
    parser.add_argument("--projections-json")
    parser.add_argument("--check-stubtest", action="store_true")
    opts = parser.parse_args()

    with Owner(opts.timeout_ms, opts.owner_receipt, [sys.executable, opts.target_python], deadline_ns=opts.original_end_ns) as owner:
        griffe_data = extract_module_griffe(
            opts.module,
            opts.search_path,
            receivers=opts.receiver,
            allow_inspection=False,
        )

        # Only Griffe needs the target's sys.path. Both checkers discover installed
        # packages from the selected interpreter. MYPYPATH is for extra source roots.
        projections = json.loads(opts.projections_json) if opts.projections_json else []
        mypy_data = (
            run_mypy_oracle(opts.target_python, projections, owner=owner)
            if projections
            else {"ok": True, "results": {}}
        )

        stubtest_data = (
            run_stubtest_drift(opts.target_python, opts.module, owner=owner)
            if opts.check_stubtest and griffe_data.get("stub_sha256")
            else {"checked": False, "applicable": False, "drifts": []}
        )

        out = {
            "schema": "snakebridge.python.static/2",
            "module": opts.module,
            "griffe": griffe_data,
            "mypy_oracle": mypy_data,
            "stubtest": stubtest_data,
        }
        output = json.dumps(out, ensure_ascii=False, separators=(",", ":"))
    sys.stdout.write(output)


if __name__ == "__main__":
    main()
