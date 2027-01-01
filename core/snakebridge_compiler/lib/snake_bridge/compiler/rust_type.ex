defmodule SnakeBridge.Compiler.RustType do
  @moduledoc """
  Structured Rust type AST, canonical resource matching, generic substitution,
  and single recursive compositional codec lowering/emission (Phase 3.875).

  Observer outputs structured JSON type ASTs (`arg_types_ast`, `result_ast`) with
  canonical crate and module path identities. Author-declared Rust types
  (`resources`, `monomorphize`) and synthetic fixtures parse into the same AST
  via recursive descent with zero string/regex type rewriting.
  """

  @primitives ~w(bool i8 i16 i32 i64 isize u8 u16 u32 u64 usize f32 f64 str)

  @int_wires %{
    "i8" => "i8",
    "i16" => "i16",
    "i32" => "i32",
    "i64" => "i64",
    "isize" => "i64",
    "u8" => "u8",
    "u16" => "u16",
    "u32" => "u32",
    "u64" => "u64",
    "usize" => "u64",
    "f32" => "f32",
    "f64" => "f64",
    "bool" => "boolean"
  }

  @type ast ::
          {:primitive, String.t()}
          | {:const, String.t()}
          | {:ref, boolean(), String.t() | nil, ast()}
          | {:slice, ast()}
          | {:tuple, [ast()]}
          | {:path, String.t() | nil, [String.t()], [ast()]}
          | {:generic, String.t(), String.t() | nil, non_neg_integer() | nil}
          | {:self, String.t() | nil}
          | {:unsupported, String.t()}

  # ---------------------------------------------------------------------------
  # 1. Ingestion: observer JSON AST & recursive-descent string parser
  # ---------------------------------------------------------------------------

  @doc "Convert a rustdoc observer JSON type AST map into a canonical RustType AST."
  @spec from_observer(term()) :: ast()
  def from_observer(%{"kind" => "primitive", "name" => name}) when name in @primitives do
    {:primitive, name}
  end

  def from_observer(%{"kind" => "const", "expr" => expr}) when is_binary(expr) and expr != "" do
    {:const, expr}
  end

  def from_observer(%{"kind" => "borrowed_ref", "inner" => inner} = m) do
    {:ref, m["mutable"] == true, m["lifetime"], from_observer(inner)}
  end

  def from_observer(%{"kind" => "slice", "inner" => inner}) do
    {:slice, from_observer(inner)}
  end

  def from_observer(%{"kind" => "tuple", "elems" => elems}) when is_list(elems) do
    {:tuple, Enum.map(elems, &from_observer/1)}
  end

  def from_observer(%{"kind" => "resolved_path"} = m) do
    segs =
      case m["path"] do
        list when is_list(list) and list != [] -> list
        _ -> if is_binary(m["short"]) and m["short"] != "", do: [m["short"]], else: []
      end

    args = Enum.map(m["args"] || [], &from_observer/1)
    {:path, m["crate"], segs, args}
  end

  def from_observer(%{"kind" => "generic", "name" => name} = m) when is_binary(name) do
    {:generic, name, m["binder"], m["index"]}
  end

  def from_observer(%{"kind" => "self"} = m) do
    {:self, m["mode"]}
  end

  def from_observer(%{"kind" => "unsupported", "reason" => reason}) do
    {:unsupported, to_string(reason)}
  end

  def from_observer(_), do: {:unsupported, "unknown_ast"}

  @doc "Parse a Rust type string into a canonical RustType AST via recursive descent."
  @spec parse(String.t() | ast()) :: {:ok, ast()} | :error
  def parse(ast) when is_tuple(ast), do: {:ok, ast}

  def parse(str) when is_binary(str) do
    with {:ok, tokens} <- tokenize(str),
         {:ok, ast, []} <- parse_type(tokens) do
      {:ok, ast}
    else
      _ -> :error
    end
  end

  def parse(_), do: :error

  defp tokenize(str) do
    do_tokenize(String.trim(str), [])
  end

  defp do_tokenize("", acc), do: {:ok, Enum.reverse(acc)}

  defp do_tokenize(<<c, rest::binary>>, acc) when c in [?\s, ?\t, ?\n, ?\r] do
    do_tokenize(rest, acc)
  end

  defp do_tokenize("::" <> rest, acc), do: do_tokenize(rest, [:dcolon | acc])
  defp do_tokenize("&" <> rest, acc), do: do_tokenize(rest, [:amp | acc])
  defp do_tokenize("<" <> rest, acc), do: do_tokenize(rest, [:lt | acc])
  defp do_tokenize(">" <> rest, acc), do: do_tokenize(rest, [:gt | acc])
  defp do_tokenize("(" <> rest, acc), do: do_tokenize(rest, [:lparen | acc])
  defp do_tokenize(")" <> rest, acc), do: do_tokenize(rest, [:rparen | acc])
  defp do_tokenize("[" <> rest, acc), do: do_tokenize(rest, [:lbrack | acc])
  defp do_tokenize("]" <> rest, acc), do: do_tokenize(rest, [:rbrack | acc])
  defp do_tokenize("," <> rest, acc), do: do_tokenize(rest, [:comma | acc])

  defp do_tokenize("'" <> rest, acc) do
    {ident, rem} = take_ident(rest, [])

    if ident == "" do
      :error
    else
      do_tokenize(rem, [{:lifetime, "'" <> ident} | acc])
    end
  end

  defp do_tokenize(<<c, _::binary>> = bin, acc)
       when (c >= ?a and c <= ?z) or (c >= ?A and c <= ?Z) or c == ?_ do
    {ident, rem} = take_ident(bin, [])
    do_tokenize(rem, [{:ident, ident} | acc])
  end

  defp do_tokenize(<<c, _::binary>> = bin, acc) when c >= ?0 and c <= ?9 do
    {digits, rem} = take_digits(bin, [])
    do_tokenize(rem, [{:int, digits} | acc])
  end

  defp do_tokenize(_, _acc), do: :error

  defp take_digits(<<c, rest::binary>>, acc) when (c >= ?0 and c <= ?9) or c == ?_ do
    take_digits(rest, if(c == ?_, do: acc, else: [c | acc]))
  end

  defp take_digits(rest, acc) do
    {acc |> Enum.reverse() |> List.to_string(), rest}
  end

  defp take_ident(<<c, rest::binary>>, acc)
       when (c >= ?a and c <= ?z) or (c >= ?A and c <= ?Z) or
              (c >= ?0 and c <= ?9) or c == ?_ do
    take_ident(rest, [c | acc])
  end

  defp take_ident(rest, acc) do
    {acc |> Enum.reverse() |> List.to_string(), rest}
  end

  defp parse_type([:amp | rest]) do
    {lt, rest} =
      case rest do
        [{:lifetime, l} | r] -> {l, r}
        _ -> {nil, rest}
      end

    {mut?, rest} =
      case rest do
        [{:ident, "mut"} | r] -> {true, r}
        _ -> {false, rest}
      end

    with {:ok, inner, rem} <- parse_type(rest) do
      {:ok, {:ref, mut?, lt, inner}, rem}
    end
  end

  defp parse_type([:lbrack | rest]) do
    with {:ok, inner, [:rbrack | rem]} <- parse_type(rest) do
      {:ok, {:slice, inner}, rem}
    else
      _ -> :error
    end
  end

  defp parse_type([:lparen, :rparen | rem]), do: {:ok, {:tuple, []}, rem}

  defp parse_type([:lparen | rest]) do
    with {:ok, elems, rem} <- parse_tuple_elems(rest, []) do
      {:ok, {:tuple, elems}, rem}
    end
  end

  defp parse_type([:dcolon | rest]), do: parse_path(rest, [])

  defp parse_type([{:ident, "Self"} | rem]), do: {:ok, {:self, nil}, rem}

  defp parse_type([{:ident, name} | rem]) when name in @primitives do
    case rem do
      [:dcolon | _] -> parse_path([{:ident, name} | rem], [])
      _ -> {:ok, {:primitive, name}, rem}
    end
  end

  defp parse_type([{:ident, _} | _] = tokens), do: parse_path(tokens, [])
  defp parse_type(_), do: :error

  defp parse_tuple_elems(tokens, acc) do
    with {:ok, elem, rem} <- parse_type(tokens) do
      case rem do
        [:comma, :rparen | tail] -> {:ok, Enum.reverse([elem | acc]), tail}
        [:comma | tail] -> parse_tuple_elems(tail, [elem | acc])
        [:rparen | tail] -> {:ok, Enum.reverse([elem | acc]), tail}
        _ -> :error
      end
    end
  end

  defp parse_path([{:ident, seg}, :dcolon | rest], acc) do
    parse_path(rest, [seg | acc])
  end

  defp parse_path([{:ident, seg} | rest], acc) do
    segs = Enum.reverse([seg | acc])

    {args, rem} =
      case rest do
        [:lt | after_lt] ->
          case parse_generic_args(after_lt, []) do
            {:ok, parsed_args, tail} -> {parsed_args, tail}
            :error -> {:error, []}
          end

        _ ->
          {[], rest}
      end

    if args == :error do
      :error
    else
      crate = if length(segs) >= 2, do: hd(segs), else: nil
      {:ok, {:path, crate, segs, args}, rem}
    end
  end

  defp parse_path(_, _), do: :error

  defp parse_generic_args([:gt | tail], acc), do: {:ok, Enum.reverse(acc), tail}

  defp parse_generic_args([{:lifetime, _}, :comma | tail], acc),
    do: parse_generic_args(tail, acc)

  defp parse_generic_args([{:lifetime, _}, :gt | tail], acc),
    do: {:ok, Enum.reverse(acc), tail}

  defp parse_generic_args([{:int, digits}, :comma, :gt | tail], acc),
    do: {:ok, Enum.reverse([{:const, digits} | acc]), tail}

  defp parse_generic_args([{:int, digits}, :comma | tail], acc),
    do: parse_generic_args(tail, [{:const, digits} | acc])

  defp parse_generic_args([{:int, digits}, :gt | tail], acc),
    do: {:ok, Enum.reverse([{:const, digits} | acc]), tail}

  defp parse_generic_args([{:ident, b}, :comma, :gt | tail], acc) when b in ["true", "false"],
    do: {:ok, Enum.reverse([{:const, b} | acc]), tail}

  defp parse_generic_args([{:ident, b}, :comma | tail], acc) when b in ["true", "false"],
    do: parse_generic_args(tail, [{:const, b} | acc])

  defp parse_generic_args([{:ident, b}, :gt | tail], acc) when b in ["true", "false"],
    do: {:ok, Enum.reverse([{:const, b} | acc]), tail}

  defp parse_generic_args(tokens, acc) do
    with {:ok, arg, rem} <- parse_type(tokens) do
      case rem do
        [:comma, :gt | tail] -> {:ok, Enum.reverse([arg | acc]), tail}
        [:comma | tail] -> parse_generic_args(tail, [arg | acc])
        [:gt | tail] -> {:ok, Enum.reverse([arg | acc]), tail}
        _ -> :error
      end
    end
  end

  # ---------------------------------------------------------------------------
  # 2. Formatting & Structural Generic Substitution (zero regexes)
  # ---------------------------------------------------------------------------

  @doc "Render a canonical RustType AST to deterministic Rust syntax."
  @spec format(ast()) :: String.t()
  def format({:primitive, name}), do: name
  def format({:const, expr}), do: expr

  def format({:ref, mut?, lt, inner}) do
    lt_str = if is_binary(lt) and lt != "", do: lt <> " ", else: ""
    mut_str = if mut?, do: "mut ", else: ""
    "&" <> lt_str <> mut_str <> format(inner)
  end

  def format({:slice, inner}), do: "[" <> format(inner) <> "]"
  def format({:tuple, []}), do: "()"
  def format({:tuple, [one]}), do: "(" <> format(one) <> ",)"
  def format({:tuple, elems}), do: "(" <> Enum.map_join(elems, ", ", &format/1) <> ")"

  def format({:path, _crate, segs, []}), do: Enum.join(segs, "::")

  def format({:path, _crate, segs, args}) do
    Enum.join(segs, "::") <> "<" <> Enum.map_join(args, ", ", &format/1) <> ">"
  end

  def format({:generic, name, _, _}), do: name
  def format({:self, "borrow"}), do: "&Self"
  def format({:self, "borrow_mut"}), do: "&mut Self"
  def format({:self, _}), do: "Self"
  def format({:unsupported, reason}), do: "/* unsupported: #{reason} */"

  @doc """
  Structurally substitute `Self`, owner generic binders, and method generic binders
  across arbitrary AST nesting.
  """
  @spec substitute(ast(), map()) :: ast()
  def substitute(ast, env) do
    do_substitute(ast, env, true)
  end

  defp do_substitute({:self, mode}, env, _top?) do
    case Map.get(env, :owner_ast) do
      nil -> {:unsupported, "unresolved_self"}
      owner_ast -> wrap_self_mode(owner_ast, mode)
    end
  end

  defp do_substitute({:generic, name, "owner", idx}, env, _top?) do
    resolve_indexed(Map.get(env, :owner_type_args, []), idx, name, env)
  end

  defp do_substitute({:generic, name, "method", idx}, env, top?) do
    resolved = resolve_indexed(Map.get(env, :method_type_args, []), idx, name, env)

    if top? and Map.get(env, :borrow_method_arg, false) and not match?({:ref, _, _, _}, resolved) do
      {:ref, false, nil, resolved}
    else
      resolved
    end
  end

  defp do_substitute({:generic, name, _binder, _idx}, env, top?) do
    case Map.fetch(Map.get(env, :named_generics, %{}), name) do
      {:ok, {kind, concrete}} ->
        if top? and kind == :method and Map.get(env, :borrow_method_arg, false) and
             not match?({:ref, _, _, _}, concrete) do
          {:ref, false, nil, concrete}
        else
          concrete
        end

      :error ->
        {:generic, name, nil, nil}
    end
  end

  defp do_substitute({:path, nil, [name], []}, env, top?) do
    case Map.fetch(Map.get(env, :named_generics, %{}), name) do
      {:ok, {kind, concrete}} ->
        if top? and kind == :method and Map.get(env, :borrow_method_arg, false) and
             not match?({:ref, _, _, _}, concrete) do
          {:ref, false, nil, concrete}
        else
          concrete
        end

      :error ->
        {:path, nil, [name], []}
    end
  end

  defp do_substitute({:path, crate, segs, args}, env, _top?) do
    {:path, crate, segs, Enum.map(args, &do_substitute(&1, env, false))}
  end

  defp do_substitute({:ref, mut?, lt, inner}, env, _top?) do
    {:ref, mut?, lt, do_substitute(inner, env, false)}
  end

  defp do_substitute({:slice, inner}, env, _top?) do
    {:slice, do_substitute(inner, env, false)}
  end

  defp do_substitute({:tuple, elems}, env, _top?) do
    {:tuple, Enum.map(elems, &do_substitute(&1, env, false))}
  end

  defp do_substitute(other, _env, _top?), do: other

  defp resolve_indexed(list, idx, name, env) when is_integer(idx) and idx >= 0 do
    case Enum.at(list, idx) do
      nil ->
        case Map.fetch(Map.get(env, :named_generics, %{}), name) do
          {:ok, {_, concrete}} -> concrete
          :error -> {:unsupported, "unresolved_generic_#{name}"}
        end

      concrete ->
        concrete
    end
  end

  defp resolve_indexed(_list, _idx, name, env) do
    case Map.fetch(Map.get(env, :named_generics, %{}), name) do
      {:ok, {_, concrete}} -> concrete
      :error -> {:unsupported, "unresolved_generic_#{name}"}
    end
  end

  defp wrap_self_mode(owner_ast, "borrow"), do: {:ref, false, nil, owner_ast}
  defp wrap_self_mode(owner_ast, "borrow_mut"), do: {:ref, true, nil, owner_ast}
  defp wrap_self_mode(owner_ast, _), do: owner_ast

  # ---------------------------------------------------------------------------
  # 3. Canonical Standard Type & Resource Recognition
  # ---------------------------------------------------------------------------

  # An import is evidence only for the exact public path observed in this inventory.
  def bind_resources(resources, modules) do
    routes =
      for m <- modules,
          item <- m["items"],
          name = item["owner_name"],
          is_binary(name),
          path = item["owner_canon"],
          is_list(path) and path != [],
          do: {String.split(m["namespace"], "::") ++ [name], path}

    imports = routes |> Enum.uniq() |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    Map.new(resources, fn {key, entry} ->
      case parse(entry["rust_type"]) do
        {:ok, {:path, _, public, _}} ->
          case Map.get(imports, public, []) do
            [canonical] -> {key, Map.put(entry, :observed_path, canonical)}
            [] -> {key, entry}
            _ -> {key, :ambiguous}
          end

        _ ->
          {key, entry}
      end
    end)
  end

  def path_matches?({:path, _, _, _} = a, {:path, _, _, _} = b), do: type_equiv?(a, b)
  def path_matches?(_, _), do: false

  @doc "Extract generic type argument ASTs from a resource declaration's `rust_type`."
  @spec owner_type_args(map() | nil) :: [ast()]
  def owner_type_args(%{"rust_type" => rust_ty}) when is_binary(rust_ty) do
    case parse(rust_ty) do
      {:ok, {:path, _, _, args}} -> args
      _ -> []
    end
  end

  def owner_type_args(%{rust_type: rust_ty}) when is_binary(rust_ty) do
    owner_type_args(%{"rust_type" => rust_ty})
  end

  def owner_type_args(_), do: []

  @doc """
  Match an owner struct/enum by canonical crate+module path (when available from observer)
  against declared resources, refusing cross-crate or sibling-module collisions.
  """
  def lookup_owner_resource(_owner_name, owner_canon, resources) when is_map(resources) do
    cond do
      is_list(owner_canon) and owner_canon != [] ->
        matches =
          for {_, entry} <- resources,
              {:ok, kind, rust_ty} <- [resource_entry(entry)],
              {:ok, {:path, _, path, _}} <- [parse(rust_ty)],
              Map.get(entry, :observed_path, path) == owner_canon,
              uniq: true,
              do: {kind, rust_ty, entry}

        case matches do
          [{_, _, entry}] -> entry
          _ -> nil
        end

      true ->
        nil
    end
  end

  def lookup_owner_resource(_, _, _), do: nil

  @doc """
  Resolve a RustType AST node against declared `resources` using canonical crate/module
  path AND recursive generic argument equality. Rejects short-name collisions and
  generic-argument mismatches.
  """
  @spec lookup_resource(ast(), map()) :: {:ok, String.t(), String.t()} | :error
  def lookup_resource({:path, cand_crate, cand_segs, cand_args}, resources)
      when is_map(resources) and cand_segs != [] do
    matches =
      for {_key, entry} <- resources,
          {:ok, kind, rust_ty} <- [resource_entry(entry)],
          {:ok, {:path, _, path, args}} <- [parse(rust_ty)],
          args_equiv?(cand_args, args),
          cand_crate == hd(cand_segs) and
            (cand_segs == path or cand_segs == Map.get(entry, :observed_path)),
          uniq: true,
          do: {kind, rust_ty}

    case matches do
      [{kind, rust_ty}] -> {:ok, kind, rust_ty}
      _ -> :error
    end
  end

  def lookup_resource(_, _), do: :error

  @doc "Walk a list of ASTs and return all unique `{kind, rust_type}` resources referenced."
  def referenced_resources(asts, resources) when is_list(asts) and is_map(resources) do
    asts
    |> Enum.flat_map(&walk_resources(&1, resources))
    |> Enum.uniq_by(&elem(&1, 0))
  end

  defp walk_resources({:ref, _, _, inner}, resources), do: walk_resources(inner, resources)
  defp walk_resources({:slice, inner}, resources), do: walk_resources(inner, resources)

  defp walk_resources({:tuple, elems}, resources),
    do: Enum.flat_map(elems, &walk_resources(&1, resources))

  defp walk_resources({:path, _, _, args} = node, resources) do
    here =
      case lookup_resource(node, resources) do
        {:ok, k, rt} -> [{k, rt}]
        :error -> []
      end

    here ++ Enum.flat_map(args, &walk_resources(&1, resources))
  end

  defp walk_resources(_, _), do: []

  defp resource_entry(%{"kind" => kind, "rust_type" => rt})
       when is_binary(kind) and is_binary(rt),
       do: {:ok, kind, rt}

  defp resource_entry(%{kind: kind, rust_type: rt})
       when is_binary(kind) and is_binary(rt),
       do: {:ok, kind, rt}

  defp resource_entry(_), do: :error

  defp args_equiv?(a, b) when length(a) == length(b) do
    Enum.zip(a, b) |> Enum.all?(fn {x, y} -> type_equiv?(x, y) end)
  end

  defp args_equiv?(_, _), do: false

  defp type_equiv?({:primitive, p}, {:primitive, p}), do: true
  defp type_equiv?({:const, c}, {:const, c}), do: true
  defp type_equiv?({:slice, a}, {:slice, b}), do: type_equiv?(a, b)

  defp type_equiv?({:ref, m, _, a}, {:ref, m, _, b}), do: type_equiv?(a, b)

  defp type_equiv?({:tuple, as}, {:tuple, bs}), do: args_equiv?(as, bs)

  defp type_equiv?({:path, c1, s1, a1} = p1, {:path, c2, s2, a2} = p2) do
    case {std_type_tag(p1), std_type_tag(p2)} do
      {tag, tag} when not is_nil(tag) ->
        args_equiv?(a1, a2)

      _ ->
        c1 == c2 and s1 == s2 and args_equiv?(a1, a2)
    end
  end

  defp type_equiv?(_, _), do: false

  defp std_type_tag({:path, crate, segs, args}) do
    short = List.last(segs)

    cond do
      short == "String" and args == [] and (is_nil(crate) or crate in ["alloc", "std"]) ->
        :string

      short == "Vec" and length(args) == 1 and (is_nil(crate) or crate in ["alloc", "std"]) ->
        :vec

      short == "Option" and length(args) == 1 and (is_nil(crate) or crate in ["core", "std"]) ->
        :option

      short == "Result" and length(args) in [1, 2] and (is_nil(crate) or crate in ["core", "std"]) ->
        :result

      short == "BTreeMap" and length(args) == 2 and (is_nil(crate) or crate in ["alloc", "std"]) ->
        :btree_map

      short == "HashMap" and (is_nil(crate) or crate == "std") and
          (length(args) == 2 or (length(args) == 3 and random_state?(Enum.at(args, 2)))) ->
        :hash_map

      short == "Cursor" and length(args) == 1 and (crate == "std" or hd(segs) == "std") ->
        :cursor

      crate == "serde_json" and args == [] and
          segs in [["serde_json", "Value"], ["serde_json", "value", "Value"]] ->
        :serde_json_value

      true ->
        nil
    end
  end

  defp std_type_tag(_), do: nil

  defp random_state?({:path, crate, segs, []}) do
    List.last(segs) == "RandomState" and (is_nil(crate) or crate in ["std", "core"])
  end

  defp random_state?(_), do: false

  # ---------------------------------------------------------------------------
  # 4. Single Recursive Compositional Lowering Table (UniFFI / WIT style)
  # ---------------------------------------------------------------------------

  @doc """
  Lower a Rust input type (AST or string) into `{:ok, wire_type, codec, mode}`
  where `mode` is `nil | :borrow | :borrow_mut | :consume`.
  """
  @spec lower_input(ast() | String.t(), map()) ::
          {:ok, term(), term(), atom() | nil} | :error
  def lower_input(type, resources \\ %{}) do
    with {:ok, ast} <- parse(type) do
      do_lower_input(ast, resources, :top)
    end
  end

  defp do_lower_input({:primitive, p}, _resources, _pos) when is_map_key(@int_wires, p) do
    {:ok, Map.fetch!(@int_wires, p), {:copy, p}, nil}
  end

  defp do_lower_input({:tuple, []}, _resources, _pos) do
    {:ok, "unit", {:copy, "()"}, nil}
  end

  defp do_lower_input({:ref, false, _lt, {:primitive, "str"}}, _resources, pos)
       when pos in [:top, :opt] do
    {:ok, "string", :str_ref, nil}
  end

  defp do_lower_input({:ref, false, _lt, {:slice, {:primitive, "u8"}}}, _resources, pos)
       when pos in [:top, :opt] do
    {:ok, "bytes", :byte_slice, nil}
  end

  defp do_lower_input({:ref, false, _lt, {:slice, inner}}, resources, :top) do
    with {:ok, wire, codec, nil} <- do_lower_input(inner, resources, :owned) do
      {:ok, %{"list" => wire}, {:slice_ref, codec}, nil}
    else
      _ -> :error
    end
  end

  defp do_lower_input({:ref, false, _lt, inner}, resources, :top) do
    cond do
      std_type_tag(inner) == :serde_json_value ->
        {:ok, "json", :json_ref, nil}

      true ->
        case lookup_resource(inner, resources) do
          {:ok, kind, _rust_ty} ->
            {:ok, %{"handle" => kind}, {:handle, kind, :borrow, false}, :borrow}

          :error ->
            case do_lower_input(inner, resources, :owned) do
              {:ok, wire, codec, nil} -> {:ok, wire, {:shared_ref, codec}, nil}
              _ -> :error
            end
        end
    end
  end

  defp do_lower_input({:ref, true, _lt, inner}, resources, :top) do
    case lookup_resource(inner, resources) do
      {:ok, kind, _rust_ty} ->
        {:ok, %{"handle" => kind}, {:handle, kind, :borrow_mut, false}, :borrow_mut}

      :error ->
        :error
    end
  end

  defp do_lower_input({:tuple, elems}, resources, _pos) when elems != [] do
    lowered = Enum.map(elems, &do_lower_input(&1, resources, :owned))

    if Enum.all?(lowered, &match?({:ok, _, _, nil}, &1)) do
      wires = Enum.map(lowered, fn {:ok, w, _, nil} -> w end)
      codecs = Enum.map(lowered, fn {:ok, _, c, nil} -> c end)
      {:ok, %{"tuple" => wires}, {:tuple, codecs}, nil}
    else
      :error
    end
  end

  defp do_lower_input({:path, _, _, args} = node, resources, pos) do
    case std_type_tag(node) do
      :string ->
        {:ok, "string", {:copy, "String"}, nil}

      :serde_json_value ->
        {:ok, "json", :json_owned, nil}

      :cursor ->
        case args do
          [{:path, _, _, [{:primitive, "u8"}]} = vec_node] ->
            if std_type_tag(vec_node) == :vec and pos == :top,
              do: {:ok, "bytes", :cursor_vec_u8, nil},
              else: :error

          _ ->
            :error
        end

      :vec ->
        [inner] = args

        if inner == {:primitive, "u8"} do
          {:ok, "bytes", {:copy, "Vec<u8>"}, nil}
        else
          with {:ok, wire, codec, nil} <- do_lower_input(inner, resources, :owned) do
            {:ok, %{"list" => wire}, {:vec, codec}, nil}
          else
            _ -> :error
          end
        end

      :option ->
        [inner] = args

        if std_type_tag(inner) == :option do
          :error
        else
          inner_pos = if pos == :top, do: :opt, else: :owned

          with {:ok, wire, codec, nil} <- do_lower_input(inner, resources, inner_pos) do
            {:ok, %{"option" => wire}, {:option, codec}, nil}
          else
            _ -> :error
          end
        end

      tag when tag in [:btree_map, :hash_map] ->
        [key_ast, val_ast | _] = args

        if std_type_tag(key_ast) == :string do
          with {:ok, wire, codec, nil} <- do_lower_input(val_ast, resources, :owned) do
            {:ok, %{"map" => wire}, {tag, codec}, nil}
          else
            _ -> :error
          end
        else
          :error
        end

      nil ->
        if pos == :top do
          case lookup_resource(node, resources) do
            {:ok, kind, _rust_ty} ->
              {:ok, %{"handle" => kind}, {:handle, kind, :consume, false}, :consume}

            :error ->
              :error
          end
        else
          :error
        end

      _ ->
        :error
    end
  end

  defp do_lower_input(_, _, _), do: :error

  @doc """
  Lower a Rust output type (AST or string) into `{:ok, wire_type, codec, out_info}`.
  Enforces the WIT return-position borrow ban (`&'static str` is the sole permitted borrow).
  """
  @spec lower_output(ast() | String.t(), map()) ::
          {:ok, term(), term(), map()} | :error
  def lower_output(type, resources \\ %{}) do
    with {:ok, ast} <- parse(type) do
      case std_type_tag(ast) do
        :result ->
          {:path, _, _, [ok_ast | _]} = ast

          with {:ok, wire, codec, info} <- do_lower_output(ok_ast, resources, :top) do
            {:ok, wire, codec, Map.put(info, :fallible, true)}
          end

        _ ->
          with {:ok, wire, codec, info} <- do_lower_output(ast, resources, :top) do
            {:ok, wire, codec, Map.put(info, :fallible, false)}
          end
      end
    end
  end

  defp base_out_info do
    %{static_str: false, resource: nil, option: false, tuple: nil}
  end

  # WIT return-position borrow ban: only &'static str is permitted (and copied to owned String).
  defp do_lower_output({:ref, false, "'static", {:primitive, "str"}}, _resources, :top) do
    {:ok, "string", :static_str, %{base_out_info() | static_str: true}}
  end

  defp do_lower_output({:ref, _, _, _}, _resources, _pos), do: :error

  defp do_lower_output({:primitive, p}, _resources, _pos) when is_map_key(@int_wires, p) do
    {:ok, Map.fetch!(@int_wires, p), :copy, base_out_info()}
  end

  defp do_lower_output({:tuple, []}, _resources, _pos) do
    {:ok, "unit", :copy, base_out_info()}
  end

  defp do_lower_output({:tuple, elems}, resources, _pos) when elems != [] do
    lowered = Enum.map(elems, &do_lower_output(&1, resources, :nested))

    if Enum.all?(lowered, &match?({:ok, _, _, %{resource: nil}}, &1)) do
      wires = Enum.map(lowered, fn {:ok, w, _, _} -> w end)
      codecs = Enum.map(lowered, fn {:ok, _, c, _} -> c end)
      {:ok, %{"tuple" => wires}, {:tuple, codecs}, %{base_out_info() | tuple: wires}}
    else
      :error
    end
  end

  defp do_lower_output({:path, _, _, args} = node, resources, pos) do
    case std_type_tag(node) do
      :string ->
        {:ok, "string", :copy, base_out_info()}

      :serde_json_value ->
        {:ok, "json", :copy, base_out_info()}

      :vec ->
        [inner] = args

        if inner == {:primitive, "u8"} do
          {:ok, "bytes", :copy, base_out_info()}
        else
          with {:ok, wire, codec, %{resource: nil}} <- do_lower_output(inner, resources, :nested) do
            {:ok, %{"list" => wire}, {:vec, codec}, base_out_info()}
          else
            _ -> :error
          end
        end

      :option ->
        [inner] = args

        if std_type_tag(inner) == :option do
          :error
        else
          case {pos, lookup_resource(inner, resources)} do
            {:top, {:ok, kind, rust_ty}} ->
              {:ok, %{"option" => %{"handle" => kind}}, {:retain_option, kind},
               %{base_out_info() | resource: {kind, rust_ty}, option: true}}

            _ ->
              with {:ok, wire, codec, %{resource: nil}} <-
                     do_lower_output(inner, resources, :nested) do
                {:ok, %{"option" => wire}, {:option, codec}, %{base_out_info() | option: true}}
              else
                _ -> :error
              end
          end
        end

      tag when tag in [:btree_map, :hash_map] ->
        [key_ast, val_ast | _] = args

        if std_type_tag(key_ast) == :string do
          with {:ok, wire, codec, %{resource: nil}} <-
                 do_lower_output(val_ast, resources, :nested) do
            {:ok, %{"map" => wire}, {:map, codec}, base_out_info()}
          else
            _ -> :error
          end
        else
          :error
        end

      nil ->
        if pos == :top do
          case lookup_resource(node, resources) do
            {:ok, kind, rust_ty} ->
              {:ok, %{"handle" => kind}, {:retain, kind},
               %{base_out_info() | resource: {kind, rust_ty}}}

            :error ->
              :error
          end
        else
          :error
        end

      _ ->
        :error
    end
  end

  defp do_lower_output(_, _, _), do: :error

  # ---------------------------------------------------------------------------
  # 5. Single Recursive Compositional Rust Code Emitter
  # ---------------------------------------------------------------------------

  @doc "Emit `{let_stmt, call_arg_expr}` for decoding one Rust argument from a codec plan."
  @spec emit_decode(term(), non_neg_integer()) :: {String.t(), String.t()}
  def emit_decode({:handle, kind, :borrow_mut, _}, idx) do
    var = variant_name(kind)

    {"let ResourceSlot::#{var}(ref mut a#{idx}) = *ctx.borrow_mut(args[#{idx}], \"#{kind}\")? else { return Err(\"handle kind\".into()); };",
     "a#{idx}"}
  end

  def emit_decode({:handle, kind, :consume, _}, idx) do
    var = variant_name(kind)

    {"let ResourceSlot::#{var}(a#{idx}) = ctx.take(args[#{idx}], \"#{kind}\")? else { return Err(\"handle kind\".into()); };",
     "a#{idx}"}
  end

  def emit_decode({:handle, kind, :borrow, as_slice?}, idx) do
    var = variant_name(kind)
    expr = if as_slice?, do: "a#{idx}.as_slice()", else: "a#{idx}"

    {"let ResourceSlot::#{var}(ref a#{idx}) = *ctx.borrow(args[#{idx}], \"#{kind}\")? else { return Err(\"handle kind\".into()); };",
     expr}
  end

  def emit_decode({:shared_ref, codec}, idx) do
    {binding, expr} = emit_decode(codec, idx)
    {binding, "&" <> expr}
  end

  def emit_decode(:json_ref, idx) do
    {"let a#{idx} = snakebridge_guest::linked::Json::read(args[#{idx}], b, input_budget)?;",
     "&a#{idx}"}
  end

  def emit_decode({:slice_ref, inner_codec}, idx) do
    expr = emit_decode_expr({:vec, inner_codec}, "args[#{idx}]", "b", 1)
    {"let a#{idx} = #{expr}?;", "a#{idx}.as_slice()"}
  end

  def emit_decode(:cursor_vec_u8, idx) do
    {"let a#{idx} = std::io::Cursor::new(Vec::<u8>::read(args[#{idx}], b, input_budget)?);",
     "a#{idx}"}
  end

  def emit_decode(codec, idx) do
    expr = emit_decode_expr(codec, "args[#{idx}]", "b", 1)
    {"let a#{idx} = #{expr}?;", "a#{idx}"}
  end

  defp emit_decode_expr({:copy, rust_ty}, val, buf, _depth) do
    "<#{rust_ty}>::read(#{val}, #{buf}, input_budget)"
  end

  defp emit_decode_expr(:str_ref, val, _buf, _depth) do
    "snakebridge_guest::linked::text(#{val}, input_budget)"
  end

  defp emit_decode_expr(:byte_slice, val, buf, _depth) do
    "snakebridge_guest::linked::byte_slice(#{val}, #{buf}, input_budget)"
  end

  defp emit_decode_expr(:json_owned, val, buf, _depth) do
    "snakebridge_guest::linked::Json::read(#{val}, #{buf}, input_budget)"
  end

  defp emit_decode_expr({:option, :byte_slice}, val, buf, _depth) do
    "snakebridge_guest::linked::read_option_with(#{val}, #{buf}, input_budget, snakebridge_guest::linked::byte_slice)"
  end

  defp emit_decode_expr({:option, :str_ref}, val, buf, _depth) do
    "snakebridge_guest::linked::read_option_with(#{val}, #{buf}, input_budget, snakebridge_guest::linked::text_with)"
  end

  defp emit_decode_expr({:option, inner}, val, buf, depth) do
    v = "v#{depth}"
    inner_expr = emit_decode_expr(inner, v, buf, depth + 1)

    "snakebridge_guest::linked::read_option_with(#{val}, #{buf}, input_budget, |#{v}, #{buf}, input_budget| #{inner_expr})"
  end

  defp emit_decode_expr({:vec, inner}, val, buf, depth) do
    v = "v#{depth}"
    inner_expr = emit_decode_expr(inner, v, buf, depth + 1)

    "snakebridge_guest::linked::read_list_with(#{val}, #{buf}, input_budget, |#{v}, #{buf}, input_budget| #{inner_expr})"
  end

  defp emit_decode_expr({:btree_map, inner}, val, buf, depth) do
    v = "v#{depth}"
    inner_expr = emit_decode_expr(inner, v, buf, depth + 1)

    "snakebridge_guest::linked::read_map_with(#{val}, #{buf}, input_budget, |#{v}, #{buf}, input_budget| #{inner_expr})"
  end

  defp emit_decode_expr({:hash_map, inner}, val, buf, depth) do
    v = "v#{depth}"
    inner_expr = emit_decode_expr(inner, v, buf, depth + 1)

    "snakebridge_guest::linked::read_hash_map_with(#{val}, #{buf}, input_budget, |#{v}, #{buf}, input_budget| #{inner_expr})"
  end

  defp emit_decode_expr({:tuple, codecs}, val, buf, depth) do
    t = "t#{depth}"
    n = length(codecs)

    elems =
      codecs
      |> Enum.with_index()
      |> Enum.map_join(", ", fn {c, i} ->
        emit_decode_expr(c, "&#{t}[#{i}]", buf, depth + 1) <> "?"
      end)

    tup = if n == 1, do: "(#{elems},)", else: "(#{elems})"

    "{ let #{t} = snakebridge_guest::linked::read_tuple_items(#{val}, #{n}, input_budget)?; snakebridge_guest::linked::read_tuple(input_budget, |input_budget| Ok(#{tup})) }"
  end

  @doc "Emit a Rust `Output` expression for encoding a result value from a codec plan."
  @spec emit_encode(term(), String.t()) :: String.t()
  def emit_encode(codec, expr \\ "out"), do: do_emit_encode(codec, expr, 1)

  defp do_emit_encode({:retain, kind}, expr, _depth) do
    "ctx.retain(ResourceSlot::#{variant_name(kind)}(#{expr}))"
  end

  defp do_emit_encode({:retain_option, kind}, expr, _depth) do
    "ctx.retain_option(#{expr}.map(ResourceSlot::#{variant_name(kind)}))"
  end

  defp do_emit_encode(:static_str, expr, _depth) do
    "snakebridge_guest::linked::write_static_str(#{expr}, output_budget)"
  end

  defp do_emit_encode(:copy, expr, _depth) do
    "#{expr}.write(output_budget)"
  end

  defp do_emit_encode({:option, inner}, expr, depth) do
    v = "v#{depth}"
    inner_expr = do_emit_encode(inner, v, depth + 1)

    "snakebridge_guest::linked::write_option_with(#{expr}, output_budget, |#{v}, output_budget| #{inner_expr})"
  end

  defp do_emit_encode({:vec, inner}, expr, depth) do
    v = "v#{depth}"
    inner_expr = do_emit_encode(inner, v, depth + 1)

    "snakebridge_guest::linked::write_list_with(#{expr}, output_budget, |#{v}, output_budget| #{inner_expr})"
  end

  defp do_emit_encode({:map, inner}, expr, depth) do
    v = "v#{depth}"
    inner_expr = do_emit_encode(inner, v, depth + 1)

    "snakebridge_guest::linked::write_map_with(#{expr}, output_budget, |#{v}, output_budget| #{inner_expr})"
  end

  defp do_emit_encode({:tuple, codecs}, expr, depth) do
    n = length(codecs)
    names = for i <- 0..(n - 1), do: "e#{depth}_#{i}"
    pat = if n == 1, do: "(#{hd(names)},)", else: "(#{Enum.join(names, ", ")})"

    parts =
      Enum.zip(codecs, names)
      |> Enum.map_join(", ", fn {c, nm} -> do_emit_encode(c, nm, depth + 1) end)

    "{ let #{pat} = #{expr}; snakebridge_guest::linked::write_tuple(#{n}, output_budget, |output_budget| snakebridge_guest::linked::tuple_output(vec![#{parts}])) }"
  end

  defp variant_name(kind) do
    kind
    |> String.split("_", trim: true)
    |> Enum.map_join("", &String.capitalize/1)
  end
end
