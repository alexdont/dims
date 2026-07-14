defmodule Dims do
  @moduledoc """
  Probe remote image dimensions (width × height) from just a URL.

  Image formats carry their dimensions in the file header, so `Dims`
  fetches only the **first ~128 KB via an HTTP Range request**, parses
  the JPEG/PNG/WebP/GIF header, and discards the bytes — milliseconds
  and a few KB per image instead of full downloads.

      Dims.probe("https://cdn.example.com/page1.jpg")
      #=> %{width: 800, height: 8000}

      Dims.probe_all(urls)
      #=> [%{url: ..., width: 800, height: 1200}, ...]

  Built for the real world of images you don't host:

    * **Batch probing** — `probe_all/2` runs a bounded-concurrency
      parallel sweep, preserving input order.
    * **Median backfill** — a probe that fails or times out gets the
      median dimensions of its successful siblings instead of a
      constant fallback; image sets (chapter pages, galleries) are
      near-uniform, so the estimate is close and never wrecks layouts
      built from relative sizes.
    * **Sampling** — `probe_sampled/2` probes ~20 evenly-distributed
      URLs of a huge list and median-fills the rest (accuracy within
      a percent or two for uniform sets, ~25× less traffic).
      `probe_auto/2` picks full vs sampled by list length.
    * **Caching** — results cache in ETS keyed by URL (30-day TTL by
      default); a URL's bytes don't change, so its dimensions don't
      either.

  ## Options

  All functions accept:

    * `:headers` — extra request headers, e.g. a `referer` for CDNs
      that check it: `headers: [{"referer", "https://source.example/"}]`
    * `:headers_fun` — `(url -> headers)` when headers depend on the
      URL (per-host referers); merged over `:headers`
    * `:probe_bytes` — Range size to request (default `131_071`)
    * `:receive_timeout` — per-request timeout ms (default `8_000`)
    * `:cache` — `false` to bypass the cache (default `true`)
    * `:cache_ttl` — cache entry TTL ms (default 30 days)

  Batch functions additionally accept:

    * `:max_concurrency` — parallel probes (default `8`)
    * `:sample_size` — for `probe_sampled/2` (default `20`)
    * `:full_threshold` — for `probe_auto/2`, list length at or below
      which a full probe runs (default `80`)

  URL fragments are stripped before fetching and caching (they never
  reach the server anyway).
  """

  require Logger

  alias Dims.{Cache, Parser}

  @probe_bytes 131_071
  @receive_timeout 8_000
  @max_concurrency 8
  @task_timeout 10_000
  @cache_ttl :timer.hours(24 * 30)
  @default_ua "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

  @type dims :: %{width: pos_integer, height: pos_integer}

  @doc """
  Probe a single URL. Returns `%{width:, height:}` or `nil` when the
  fetch fails or the format is unrecognized.
  """
  @spec probe(String.t(), keyword) :: dims | nil
  def probe(url, opts \\ []) when is_binary(url) do
    clean = strip_fragment(url)

    if Keyword.get(opts, :cache, true) do
      Cache.fetch({:dims, clean}, Keyword.get(opts, :cache_ttl, @cache_ttl), fn ->
        do_probe(clean, opts)
      end)
    else
      do_probe(clean, opts)
    end
  end

  @doc """
  Probe every URL in parallel. Returns `[%{url:, width:, height:}]`
  preserving input order; failed probes carry the median dimensions of
  the successful ones (or `nil` dims when nothing probed).
  """
  @spec probe_all([String.t()], keyword) :: [map]
  def probe_all(urls, opts \\ []) when is_list(urls) do
    urls
    |> probe_in_parallel(opts)
    |> fill_missing_with_median()
  end

  @doc """
  Probe up to `:sample_size` evenly-distributed URLs and median-fill
  the rest. Falls through to `probe_all/2` for small lists.
  """
  @spec probe_sampled([String.t()], keyword) :: [map]
  def probe_sampled(urls, opts \\ []) when is_list(urls) do
    sample_size = Keyword.get(opts, :sample_size, 20)
    total = length(urls)

    if total <= sample_size do
      probe_all(urls, opts)
    else
      step = total / sample_size

      sample_idx_set =
        0..(sample_size - 1)
        |> Enum.map(fn i -> trunc(i * step) end)
        |> MapSet.new()

      indexed = Enum.with_index(urls)

      sample_urls =
        indexed
        |> Enum.filter(fn {_url, i} -> MapSet.member?(sample_idx_set, i) end)
        |> Enum.map(&elem(&1, 0))

      sample_probed = probe_in_parallel(sample_urls, opts)
      sample_by_url = Map.new(sample_probed, fn r -> {r.url, r} end)

      indexed
      |> Enum.map(fn {url, _i} ->
        case Map.get(sample_by_url, url) do
          %{width: _, height: _} = r -> r
          _ -> %{url: url, width: nil, height: nil}
        end
      end)
      |> fill_missing_with_median()
    end
  end

  @doc """
  Full probe for lists up to `:full_threshold` (default 80), sampled
  beyond — the right default when exactness matters for normal-sized
  sets (per-image aspect decisions) but huge sets are near-uniform.
  """
  @spec probe_auto([String.t()], keyword) :: [map]
  def probe_auto(urls, opts \\ []) when is_list(urls) do
    if length(urls) <= Keyword.get(opts, :full_threshold, 80) do
      probe_all(urls, opts)
    else
      probe_sampled(urls, opts)
    end
  end

  @doc """
  Backfill `nil` dimensions with the median width/height of the
  entries that did probe. Exposed for callers assembling their own
  probe results; leaves the list untouched when nothing probed.
  """
  @spec fill_missing_with_median([map]) :: [map]
  def fill_missing_with_median(images) do
    {w_med, h_med} = median_dims(images)

    if is_nil(w_med) do
      images
    else
      Enum.map(images, fn
        %{width: nil} = img -> %{img | width: w_med, height: h_med}
        %{height: nil} = img -> %{img | width: w_med, height: h_med}
        img -> img
      end)
    end
  end

  # ── Internals ─────────────────────────────────────────────────────

  defp probe_in_parallel(urls, opts) do
    urls
    |> Task.async_stream(
      fn url ->
        case probe(url, opts) do
          %{width: w, height: h} -> %{url: url, width: w, height: h}
          _ -> %{url: url, width: nil, height: nil}
        end
      end,
      max_concurrency: Keyword.get(opts, :max_concurrency, @max_concurrency),
      timeout: Keyword.get(opts, :receive_timeout, @receive_timeout) + 2_000,
      on_timeout: :kill_task,
      ordered: true
    )
    |> Enum.zip(urls)
    |> Enum.map(fn
      {{:ok, data}, _url} -> data
      {_, url} -> %{url: url, width: nil, height: nil}
    end)
  rescue
    # Task timeout budget exceeded for the whole stream, etc.
    _ -> Enum.map(urls, fn url -> %{url: url, width: nil, height: nil} end)
  end

  defp median_dims(images) do
    ws =
      images
      |> Enum.map(& &1.width)
      |> Enum.reject(&is_nil/1)
      |> Enum.sort()

    hs =
      images
      |> Enum.map(& &1.height)
      |> Enum.reject(&is_nil/1)
      |> Enum.sort()

    case {ws, hs} do
      {[], _} -> {nil, nil}
      {_, []} -> {nil, nil}
      {ws, hs} -> {Enum.at(ws, div(length(ws), 2)), Enum.at(hs, div(length(hs), 2))}
    end
  end

  defp do_probe(url, opts) do
    probe_bytes = Keyword.get(opts, :probe_bytes, @probe_bytes)

    headers =
      [{"range", "bytes=0-#{probe_bytes}"}, {"user-agent", @default_ua}]
      |> merge_headers(Keyword.get(opts, :headers, []))
      |> merge_headers(headers_from_fun(url, opts))

    case Req.get(url,
           headers: headers,
           receive_timeout: Keyword.get(opts, :receive_timeout, @receive_timeout),
           retry: false
         ) do
      {:ok, %{status: status, body: body}} when status in [200, 206] and is_binary(body) ->
        Parser.parse(body)

      {:ok, %{status: status}} ->
        Logger.debug("Dims probe non-2xx #{status} for #{url}")
        nil

      {:error, reason} ->
        Logger.debug("Dims probe error #{inspect(reason)} for #{url}")
        nil
    end
  rescue
    e ->
      Logger.debug("Dims probe exception #{inspect(e)} for #{url}")
      nil
  end

  defp headers_from_fun(url, opts) do
    case Keyword.get(opts, :headers_fun) do
      fun when is_function(fun, 1) -> fun.(url) || []
      _ -> []
    end
  end

  # Later headers win over earlier ones (case-insensitive names).
  defp merge_headers(base, []), do: base

  defp merge_headers(base, extra) do
    extra_names = Enum.map(extra, fn {k, _} -> String.downcase(to_string(k)) end)

    Enum.reject(base, fn {k, _} -> String.downcase(to_string(k)) in extra_names end) ++ extra
  end

  defp strip_fragment(url) do
    case String.split(url, "#", parts: 2) do
      [clean, _fragment] -> clean
      [clean] -> clean
    end
  end
end
