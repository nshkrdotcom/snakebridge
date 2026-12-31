defmodule Render do
  @moduledoc false
  @compile {:no_warn_undefined, ExampleCustody}
  alias SnakeBridge.{Direct, Runtime}
  alias Snakepit.Core.Value.Bytes

  def main(args, channel) do
    settings = Application.get_env(:snakebridge_examples, :custody)

    case settings do
      nil -> IO.puts("Direct · Linked · local")
      %{"route" => "local"} -> IO.puts("Direct · Independent · local")
      %{"route" => "agent", "host" => host} -> IO.puts("Direct · Independent on #{host}")
    end

    Enum.each(Enum.chunk_every(args, 2), fn [lang, sample] ->
      run(lang, sample, settings, channel)
    end)
  end

  # The qualification consumer executes these same six preserved workflows.
  # It consumes original cleanup receipts from with_clients, not printed PASS
  # text, and never substitutes a simpler application for the media cases.
  def qualify(channel) do
    nil = Application.get_env(:snakebridge_examples, :custody)
    for language <- ["python", "rust"], sample <- ["basic", "concurrent", "media"] do
      run(language, sample, nil, channel)
    end
  end

  defp run(lang, sample, settings, channel) do
    {name, api} =
      case lang do
        "python" -> {"Python Markdown", PythonExamples}
        "rust" -> {"Rust pulldown-cmark", RustExamples}
      end

    profile = %{
      language: lang,
      exports: Path.expand("generated/#{lang}.json"),
      digest: api.digest()
    }

    {deployment, custody} = deployment(settings, profile, lang, api)
    profile = {deployment, custody, channel}

    {_value, cleanups} = case sample do
      "both" ->
        {^deployment, %{client: %{route: :local}}, ^channel} = profile
        both(profile, api, name)

      "media" ->
        IO.puts(
          "\n#{lang} / JSON, compression, image handles, and unfamiliar onboarding · 1 guest"
        )

        with_clients(profile, 1, fn [ctx] -> media(lang, api, ctx) end)

      "basic" ->
        IO.puts("\n#{name} / Basic · 1 guest · 1 call")

        with_clients(profile, 1, fn [ctx] ->
          {_, _, result} =
            render(api, ctx, "# Hello, **Elixir**!", "<h1>Hello, <strong>Elixir</strong>!</h1>")

          IO.puts("  #{result}")
        end)

      "concurrent" ->
        IO.puts("\n#{name} / Concurrent · 3 tasks · 1 guest per task · 2 calls per guest")

        with_clients(profile, 3, fn clients ->
          concurrent(clients, api)
        end)
    end

    IO.puts("PASS · results checked and guest cleanup confirmed")
    %{language: lang, sample: sample, release_id: api.digest(),
      status: "executed_passed", cleanup: cleanups}
  end

  defp media("python", api, ctx) do
    signed_json(fn text -> api.loads_outcome(ctx, %Bytes{data: text}) end, &Function.identity/1)
    copied_limits(&api.dumps_outcome(ctx, &1), &api.loads(ctx, &1))

    for n <- [9_998, 9_999] do
      items = List.duplicate(nil, n)
      {:ok, encoded} = api.dumps(ctx, items)
      {:ok, ^items} = api.loads(ctx, encoded)
    end

    {:error, _} = api.dumps(ctx, List.duplicate(nil, 10_000))

    for n <- [-9_223_372_036_854_775_808, 9_223_372_036_854_775_807] do
      {:ok, encoded} = api.dumps(ctx, n)
      {:ok, ^n} = api.loads(ctx, encoded)
      outside = if n < 0, do: n - 1, else: n + 1
      {:error, _} = api.dumps(ctx, outside)
    end

    %{status: :completed, error: %{code: "foreign_error"}} =
      api.render_outcome(ctx, String.duplicate("& ", 180_000))

    large = String.duplicate("x", 1_048_574)
    {:ok, ^large} = api.loads(ctx, %Bytes{data: JSON.encode!(large)})

    noise = for n <- 1..32_768, into: "", do: :crypto.hash(:sha256, <<n::32>>)

    %{status: :completed, error: %{code: "foreign_error"}} =
      api.compress_outcome(ctx, %Bytes{data: noise})

    data = %{"a" => "東京", "z" => [true, nil, 42]}
    {:ok, %Bytes{data: encoded}} = api.dumps(ctx, data)
    ^data = JSON.decode!(encoded)
    {:ok, %Bytes{data: formatted}} = api.dumps(ctx, data, [{"option", 1}])
    ^data = JSON.decode!(formatted)
    true = String.contains?(formatted, "\n  ")
    %{status: :rejected} = api.dumps_outcome(ctx, data, %{"option" => 2})
    {:ok, ^data} = api.loads(ctx, %Bytes{data: encoded})

    %{status: :completed, error: %{code: "foreign_error"}} =
      api.loads_outcome(ctx, %Bytes{data: "["})

    bytes = <<0, 255, 128, 42>>
    {:ok, %Bytes{data: compressed}} = api.compress(ctx, %Bytes{data: bytes})
    ^bytes = :zlib.gunzip(compressed)
    {:ok, %Bytes{data: ^bytes}} = api.decompress(ctx, %Bytes{data: compressed})

    {:ok, %Bytes{data: packed}} =
      api.compress(ctx, %Bytes{data: bytes}, %{"compresslevel" => 1, "mtime" => nil})

    ^bytes = :zlib.gunzip(packed)

    {:ok, %Bytes{data: <<31, 139, 8, _, 42::little-32, _::binary>>}} =
      api.compress(ctx, %Bytes{data: bytes}, %{"mtime" => 42})

    for options <- [
          %{"mtime" => -1},
          %{"compresslevel" => 10},
          %{"unknown" => 2},
          [{"mtime", 1}, {"mtime", 2}],
          [{"data", nil}],
          [{"mtime", 1} | :bad]
        ] do
      %{status: :rejected} = api.compress_outcome(ctx, %Bytes{data: bytes}, options)
    end

    gzip_members(&api.decompress/2, ctx, :all)
    # Pillow via general handles, methods, attributes, tuples, and consume
    {:ok, scope} = Runtime.open_scope(ctx, "media-python")
    scoped = %{ctx | scope: scope}

    try do
      {:ok, broken} = api.bytes_io(scoped, %{"initial_bytes" => %Bytes{data: "invalid"}})

      %{status: :completed, error: %{code: "foreign_error"}} =
        api.open_image_outcome(scoped, broken)

      {:ok, nil} = api.bytes_io_close(scoped, broken)

      for {source, h, mode, pixel} <- sample_rasters() do
        {:ok, stream} = api.bytes_io(scoped, %{"initial_bytes" => %Bytes{data: source}})
        {:ok, img} = api.open_image(scoped, stream)
        {:ok, [2, ^h]} = api.image_size(scoped, img)
        {:ok, ^mode} = api.image_mode(scoped, img)
        {:ok, [x, y, w, height]} = crop_box(2, h, 1, h - 1, 1, 1)
        {:ok, cropped} = api.image_crop(scoped, img, %{"box" => [x, y, x + w, y + height]})
        {:ok, [1, 1]} = api.image_size(scoped, cropped)
        {:ok, %Bytes{data: ^pixel}} = api.image_tobytes(scoped, cropped)
        {:ok, output} = api.bytes_io(scoped)
        {:ok, nil} = api.image_save(scoped, cropped, output, %{"format" => "PNG"})
        {:ok, %Bytes{data: png}} = api.bytes_io_getvalue(scoped, output)
        verify_png(png, pixel)
        {:ok, nil} = api.bytes_io_close(scoped, output)
        {:ok, nil} = api.image_close(scoped, cropped)
        {:ok, nil} = api.image_close(scoped, img)
        {:ok, nil} = api.bytes_io_close(scoped, stream)
        # Consumed handles are immediately invalidated
        %{status: :rejected, error: %{code: :stale_handle}} = api.image_size_outcome(scoped, img)
      end

      # Unfamiliar Python package: httpx via __all__, stateful handles, sentinel default
      # USE_CLIENT_DEFAULT omitted vs explicit None, attributes, and consume!
      {:ok, client} =
        api.client(scoped, %{"base_url" => "https://example.test", "timeout" => 4.5})

      {:ok, false} = api.client_is_closed(scoped, client)

      for {options, expected} <- [{%{}, 4.5}, {%{"timeout" => nil}, nil}] do
        {:ok, req} =
          api.client_build_request(
            scoped,
            client,
            "GET",
            "/items",
            Map.put(options, "content", %Bytes{data: "hello"})
          )

        {:ok, %Bytes{data: "hello"}} = api.request_read(scoped, req)
        {:ok, %Bytes{data: "hello"}} = api.request_content(scoped, req)

        {:ok,
         %{
           "timeout" => %{
             "connect" => ^expected,
             "read" => ^expected,
             "write" => ^expected,
             "pool" => ^expected
           }
         }} = api.request_extensions(scoped, req)
      end

      {:ok, nil} = api.client_close(scoped, client)

      %{status: :rejected, error: %{code: :stale_handle}} =
        api.client_is_closed_outcome(scoped, client)

      {:ok, resp} = api.response(scoped, 200, %{"text" => ~s({"ok":true,"n":7})})
      {:ok, true} = api.response_is_success(scoped, resp)
      {:ok, ~s({"ok":true,"n":7})} = api.response_text(scoped, resp)
      {:ok, %{"ok" => true, "n" => 7}} = api.response_json(scoped, resp)
    after
      %{status: :completed, error: nil} = Runtime.close_scope(scoped)
    end

    {:ok, 4} = api.getmodebands(ctx, "RGBA")
    {:ok, "RGB"} = api.getmodebase(ctx, "RGBA")
    {:ok, "L"} = api.getmodetype(ctx, "RGBA")
    {:ok, %Bytes{data: <<1, 2, 3, 4>>}} = api.o32be(ctx, 0x01020304)
    {:ok, %Bytes{data: <<4, 3, 2, 1>>} = little} = api.o32le(ctx, 0x01020304)
    {:ok, 0x01020304} = api.i32le(ctx, little)
    IO.puts("  orjson · gzip · Pillow handles · httpx handles/sentinels")
  end

  defp media("rust", api, ctx) do
    signed_json(&api.from_str_outcome(ctx, &1), &Function.identity/1)

    signed_json(
      fn text -> api.from_slice_outcome(ctx, %Bytes{data: text}) end,
      &Function.identity/1
    )

    copied_limits(&api.to_vec_outcome(ctx, &1), &api.from_slice(ctx, &1))

    # General monomorphized serde_json::<serde_json::Value>
    data = %{"海" => [nil, true, -9_223_372_036_854_775_808, 9_223_372_036_854_775_807, 1.25]}
    {:ok, text} = api.to_string(ctx, data)
    {:ok, %Bytes{data: packed}} = api.to_vec(ctx, data)
    ^data = JSON.decode!(text)
    ^data = JSON.decode!(packed)
    {:ok, ^data} = api.from_slice(ctx, %Bytes{data: packed})
    {:ok, ^data} = api.from_str(ctx, text)

    %{status: :completed, error: %{code: "foreign_error"}} =
      api.from_slice_outcome(ctx, %Bytes{data: "["})

    %{status: :completed, error: %{code: "foreign_error"}} =
      api.from_str_outcome(ctx, "9223372036854775808")

    gzip_members(&api.gz_decoder_new/2, ctx, :first)
    gzip_members(&api.multi_gz_decoder_new/2, ctx, :all)
    # General stateful Rust handles: flate2 (&mut self write_all + self finish consume),
    # image (DynamicImage + ImageFormat handles), and unfamiliar regex (Regex::new + is_match)!
    {:ok, scope} = Runtime.open_scope(ctx, "media-rust")
    scoped = %{ctx | scope: scope}

    try do
      bytes = <<0, 255, 128, 42>>

      for {enc_new, enc_write, enc_finish, dec_new, stale_outcome, pack, unpack} <- [
            {&api.gz_encoder_new/3, &api.gz_encoder_write_all/3, &api.gz_encoder_finish/2,
             &api.gz_decoder_new/2, &api.gz_encoder_write_all_outcome/3, &:zlib.gzip/1,
             &:zlib.gunzip/1},
            {&api.zlib_encoder_new/3, &api.zlib_encoder_write_all/3, &api.zlib_encoder_finish/2,
             &api.zlib_decoder_new/2, &api.zlib_encoder_write_all_outcome/3, &:zlib.compress/1,
             &:zlib.uncompress/1},
            {&api.deflate_encoder_new/3, &api.deflate_encoder_write_all/3,
             &api.deflate_encoder_finish/2, &api.deflate_decoder_new/2,
             &api.deflate_encoder_write_all_outcome/3, &:zlib.zip/1, &:zlib.unzip/1}
          ] do
        {:ok, level} = api.compression_new(scoped, 6)
        {:ok, enc} = enc_new.(scoped, %Bytes{data: <<>>}, level)
        {:ok, nil} = enc_write.(scoped, enc, %Bytes{data: bytes})
        {:ok, %Bytes{data: compressed}} = enc_finish.(scoped, enc)
        # Consumed encoder handle is invalidated
        %{status: :rejected, error: %{code: :stale_handle}} =
          stale_outcome.(scoped, enc, %Bytes{data: <<>>})

        ^bytes = unpack.(compressed)
        {:ok, %Bytes{data: ^bytes}} = dec_new.(scoped, %Bytes{data: pack.(bytes)})
      end

      # image via general handles: ImageFormat + DynamicImage (width, height, crop_imm, into_bytes)
      {:ok, fmt} = api.guess_format(scoped, %Bytes{data: "BM"})
      {:ok, "image/bmp"} = api.image_format_to_mime_type(scoped, fmt)

      {:error, %SnakeBridge.Error{kind: :foreign_error}} =
        api.guess_format(scoped, %Bytes{data: "?"})

      for {source, h, _mode, pixel} <- sample_rasters() do
        reader = fn ->
          {:ok, raw} = api.image_reader_new(scoped, %Bytes{data: source})
          {:ok, guessed} = api.image_reader_with_guessed_format(scoped, raw)
          guessed
        end

        {:ok, [2, ^h]} = api.image_reader_into_dimensions(scoped, reader.())

        limits = %{
          "max_image_width" => 4096,
          "max_image_height" => 4096,
          "max_alloc" => 16_777_216
        }

        %{status: :completed, error: %{code: "foreign_error"}} =
          api.image_reader_decode_outcome(scoped, reader.(), %{limits | "max_image_width" => 1})

        stream = reader.()

        %{status: :rejected} =
          api.image_reader_decode_outcome(scoped, stream, %{limits | "max_alloc" => 16_777_217})

        {:ok, img} = api.image_reader_decode(scoped, stream, limits)
        {:ok, 2} = api.dynamic_image_width(scoped, img)
        {:ok, ^h} = api.dynamic_image_height(scoped, img)
        {:ok, [x, y, w, height]} = crop_box(2, h, 1, h - 1, 1, 1)
        {:ok, cropped} = api.dynamic_image_crop_imm(scoped, img, x, y, w, height)
        {:ok, 1} = api.dynamic_image_width(scoped, cropped)
        {:ok, 1} = api.dynamic_image_height(scoped, cropped)
        %{status: :rejected} = api.dynamic_image_write_to_outcome(scoped, cropped, "Jpeg")
        {:ok, %Bytes{data: png}} = api.dynamic_image_write_to(scoped, cropped, "Png")
        verify_png(png, pixel)
        {:ok, %Bytes{data: ^pixel}} = api.dynamic_image_into_bytes(scoped, cropped)
        # Consumed cropped handle is invalidated while original img handle stays alive
        %{status: :rejected, error: %{code: :stale_handle}} =
          api.dynamic_image_width_outcome(scoped, cropped)

        {:ok, 2} = api.dynamic_image_width(scoped, img)
      end

      # Unfamiliar Rust crate: regex::Regex::new + is_match
      {:ok, re} = api.regex_new(scoped, "^[a-z]+-[0-9]+$")
      {:ok, true} = api.regex_is_match(scoped, re, "snake-3")
      {:ok, false} = api.regex_is_match(scoped, re, "SNAKE")
      {:error, %SnakeBridge.Error{kind: :foreign_error}} = api.regex_new(scoped, "[unclosed")
    after
      %{status: :completed, error: nil} = Runtime.close_scope(scoped)
    end

    IO.puts("  serde_json mono · flate2 handles · image handles · regex handles")
  end

  # The application accepts a narrow raster envelope. Reject before opening a
  # guest stream. Pixel decoding and encoding belong to the selected libraries.
  defp surface?(w, h), do: w in 1..4096 and h in 1..4096 and w * h <= 4_194_304

  defp crop_box(width, height, x, y, w, h) do
    if surface?(width, height) and surface?(w, h) and x >= 0 and y >= 0 and
         x + w <= width and y + h <= height, do: {:ok, [x, y, w, h]}, else: :error
  end

  defp admit_raster(
         <<"BM", size::little-32, 0::32, 54::little-32, 40::little-32, w::little-32, h::little-32,
           1::little-16, 24::little-16, 0::32, n::little-32, _::64, 0::64, payload::binary>>
       ) do
    bytes = div(w * 3 + 3, 4) * 4 * h

    surface?(w, h) and size == 54 + bytes and size <= 1_048_576 and
      n in [0, bytes] and byte_size(payload) == bytes
  end

  defp admit_raster(
         <<137, "PNG", 13, 10, 26, 10, 13::32, "IHDR", w::32, h::32, 8, c, 0, 0, 0, crc::32,
           rest::binary>> = source
       )
       when c in [2, 6] and byte_size(source) <= 1_048_576 do
    surface?(w, h) and crc == :erlang.crc32(<<"IHDR", w::32, h::32, 8, c, 0, 0, 0>>) and
      data_chunks?(rest, 0)
  end

  defp admit_raster(_), do: false

  defp data_chunks?(<<n::32, "IDAT", data::binary-size(n), crc::32, rest::binary>>, count) do
    crc == :erlang.crc32(["IDAT", data]) and data_chunks?(rest, count + n)
  end

  defp data_chunks?(tail, count), do: count > 0 and tail == chunk("IEND", "")

  defp sample_rasters do
    bmp =
      <<"BM", 62::little-32, 0::32, 54::little-32, 40::little-32, 2::little-32, 1::little-32,
        1::little-16, 24::little-16, 0::32, 8::little-32, 0::128, 255, 0, 0, 0, 255, 0, 0, 0>>

    rows = <<0, 1, 2, 3, 4, 5, 6, 7, 8, 0, 9, 10, 11, 12, 13, 14, 15, 16>>

    png =
      <<137, "PNG", 13, 10, 26, 10>> <>
        chunk("IHDR", <<2::32, 2::32, 8, 6, 0, 0, 0>>) <>
        chunk("IDAT", :zlib.compress(rows)) <> chunk("IEND", "")

    <<header::binary-size(8), _::binary-size(25), body::binary>> = png

    for {w, h, extra} <- [
          {4097, 2, ""},
          {4096, 1025, ""},
          {2, 2, chunk("acTL", <<2::32, 0::32>>)}
        ] do
      false =
        admit_raster(header <> chunk("IHDR", <<w::32, h::32, 8, 6, 0, 0, 0>>) <> extra <> body)
    end

    false = admit_raster(binary_part(bmp, 0, 61))
    false = admit_raster(binary_part(png, 0, 48))
    false = admit_raster("GIF89a")
    :error = crop_box(2, 1, -1, 0, 1, 1)
    :error = crop_box(2, 1, 1, 0, 2, 1)

    [
      {bmp, 1, "RGB", <<0, 255, 0>>},
      {png, 2, "RGBA", <<13, 14, 15, 16>>}
    ]
    |> Enum.map(fn {source, _, _, _} = sample ->
      true = admit_raster(source)
      sample
    end)
  end

  defp gzip_members(decode, ctx, members) do
    a = :zlib.gzip("a")
    expected = if members == :first, do: "a", else: "ab"
    {:ok, %Bytes{data: ^expected}} = decode.(ctx, %Bytes{data: a <> :zlib.gzip("b")})
    trailing = decode.(ctx, %Bytes{data: a <> "invalid"})

    case members do
      :first -> {:ok, %Bytes{data: "a"}} = trailing
      :all -> {:error, %SnakeBridge.Error{status: :completed, kind: :foreign_error}} = trailing
    end

    limit = :binary.copy("x", 262_144)

    for bad <- ["invalid", binary_part(a, 0, byte_size(a) - 1), :zlib.gzip(limit <> "x")] do
      {:error, %SnakeBridge.Error{status: :completed, kind: :foreign_error}} =
        decode.(ctx, %Bytes{data: bad})
    end

    {:ok, %Bytes{data: ^limit}} = decode.(ctx, %Bytes{data: :zlib.gzip(limit)})
  end

  defp verify_png(
         <<137, "PNG", 13, 10, 26, 10, 13::32, "IHDR", 1::32, 1::32, 8, color, 0, 0, 0, _::32,
           rest::binary>>,
         pixel
       ) do
    true = {color, byte_size(pixel)} in [{2, 3}, {6, 4}]

    compressed =
      for <<len::32, kind::binary-size(4), data::binary-size(len), _::32 <- rest>>,
          kind == "IDAT", into: "", do: data

    <<filter, ^pixel::binary>> = :zlib.uncompress(compressed)
    true = filter in 0..4
  end

  defp signed_json(parse, decode) do
    for number <- ["-9223372036854775809", "9223372036854775808", "18446744073709551616"],
        input <- [number, ~s([{"n":#{number}}]), ~s({"n":#{number},"n":1})] do
      %{status: :completed, error: %{code: "foreign_error"}} = parse.(input)
    end

    for input <- ["1e999", "[1,]", JSON.encode!(List.duplicate(nil, 10_000))] do
      %{status: :completed, error: %{code: "foreign_error"}} = parse.(input)
    end

    text = "quoted \"-9223372036854775809\""

    input =
      ~s([#{JSON.encode!(text)},-0,-9223372036854775808,9223372036854775807,-9223372036854775809e0,{"x":1,"x":null}])

    %{status: :completed, value: result} = parse.(input)

    [^text, 0, -9_223_372_036_854_775_808, 9_223_372_036_854_775_807, float, %{"x" => nil}] =
      decode.(result)

    true = float === -9_223_372_036_854_775_809 * 1.0
  end

  defp copied_limits(encode, decode) do
    exact = [:binary.copy("x", 1_048_568), 0]
    {:ok, ^exact} = decode.(%Bytes{data: JSON.encode!(exact)})
    over = [:binary.copy("x", 1_048_569), 0]
    %{status: :rejected} = encode.(over)

    {:error, %SnakeBridge.Error{status: :completed, kind: :foreign_error}} =
      decode.(%Bytes{data: JSON.encode!(over)})

    nested = Enum.reduce(1..32, nil, fn _, child -> %{"x" => child} end)
    %{status: :completed, value: %Bytes{} = encoded} = encode.(nested)
    {:ok, ^nested} = decode.(encoded)
    %{status: :rejected} = encode.(%{"x" => nested})

    %{status: :completed, error: %{code: "foreign_error"}} =
      encode.(:binary.copy(<<0>>, 1_048_576))
  end

  defp chunk(type, data) do
    <<byte_size(data)::32, type::binary, data::binary, :erlang.crc32([type, data])::32>>
  end

  defp both({deployment, _, channel} = profile, api, name) do
    {{value, independent_receipts}, linked_receipts} = with_clients({deployment, :linked, channel}, 1, fn [linked] ->
      with_clients(profile, 1, fn [independent] ->
        {:ok, html} = api.render(linked, "# One")
        {:ok, ^html} = api.render(independent, "# One")
        true = String.contains?(html, "<h1>One</h1>")
        IO.puts("#{name} · same VM, both providers checked")
      end)
    end)
    {value, linked_receipts ++ independent_receipts}
  end

  defp concurrent(clients, api) do
    tasks =
      for {ctx, title} <- Enum.zip(clients, ["Café", "東京", "Zürich"]) do
        Task.async(fn ->
          {:worker, id} = ctx.target.selector
          first = render(api, ctx, "## #{title}", "<h2>#{title}</h2>")
          second = render(api, ctx, "Visit *#{title}*.", "<p>Visit <em>#{title}</em>.</p>")
          {id, [first, second]}
        end)
      end

    tasks |> Task.await_many(15_000) |> show_calls()
  end

  defp deployment(settings, profile, lang, api) do
    case settings do
      %{"route" => "agent"} ->
        ExampleCustody.resolve(settings, profile)

      _ ->
        {:ok, local} = SnakeBridge.Launch.profile("generated/releases", lang, api.digest())

        if settings, do: ExampleCustody.resolve(settings, local), else: {local, :linked}
    end
  end

  defp render(api, ctx, markdown, expected) do
    start = System.monotonic_time(:microsecond)
    {:ok, html} = api.render(ctx, markdown)
    finish = System.monotonic_time(:microsecond)
    ^html = if api == RustExamples, do: expected <> "\n", else: expected
    {start, finish, "#{markdown} → #{String.trim_trailing(html)}"}
  end

  defp show_calls(guests) do
    calls = for {_, pair} <- guests, call <- pair, do: call
    zero = Enum.min(for {start, _, _} <- calls, do: start)
    time = fn t -> String.pad_leading(Integer.to_string(t - zero), 6) end

    IO.puts("  Guest    Call Start → End µs  Markdown → HTML")

    for {id, pair} <- guests, {{start, finish, result}, call} <- Enum.with_index(pair, 1) do
      IO.puts(
        "  #{String.pad_trailing(id, 8)}  #{call}  #{time.(start)} → #{time.(finish)}  #{result}"
      )
    end

    peak =
      Enum.max(
        for {t, _, _} <- calls, do: Enum.count(calls, fn {a, b, _} -> a <= t and t < b end)
      )

    overlap =
      if peak > 1,
        do: "Peak overlap: #{peak} Elixir calls in flight",
        else: "No call overlap observed"

    IO.puts("  #{overlap} · each guest reused for call 2")
  end

  defp with_clients(profile, count, run, contexts \\ [])
  defp with_clients(_, 0, run, contexts), do: {run.(contexts), []}

  defp with_clients(profile, count, run, contexts) do
    {deployment, custody, channel} = profile
    id = "#{deployment.language}-#{count}-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
    linked = custody == :linked

    opts =
      if linked,
        do: [custody: %{provider: Snakepit.Sub.Binding}],
        else: [custody: %{custody | record: Path.join(custody.record, id <> ".json")}]

    {:ok, pid} = Direct.start_link(FixtureInstallation.options([id: id, profile: deployment, channel: channel] ++ opts))

    try do
      :ok = Direct.await_ready(pid, 10_000)
      {:ok, ctx} = Direct.context(pid)
      with_clients(profile, count - 1, run, [ctx | contexts])
    catch
      kind, reason ->
        cleanup = Direct.stop(pid)

        unless match?({:ok, %{cleanup: {:confirmed, _}}}, cleanup),
          do: IO.warn("cleanup after failure for #{id}: #{inspect(cleanup)}")

        :erlang.raise(kind, reason, __STACKTRACE__)
    else
      {value, receipts} ->
        scope = if linked, do: SubCore.Channel.containment(), else: custody.containment
        %{state: %{facts: facts}, custody: %{original_handle: original}} = :sys.get_state(pid)

        {:ok, %{cleanup: {:confirmed, ^scope}, termination_reason: :natural, root_exit: exit}} =
          Direct.stop(pid)

        true = exit in [{:code, 0}, {:windows_code, 0}]
        receipt = %{id: id, original_session: Base.encode16(original.id, case: :lower),
          original_incarnation: Base.encode16(original.incarnation, case: :lower),
          original_pid: facts.os_pid, containment: Atom.to_string(scope),
          cleanup: "confirmed", root_exit: case exit do {:code, n} -> n; {:windows_code, n} -> n end}
        {value, [receipt | receipts]}
    end
  end
end
