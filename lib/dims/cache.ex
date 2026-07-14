defmodule Dims.Cache do
  @moduledoc """
  Tiny ETS-backed TTL cache for probe results, started by the `:dims`
  application. Dimensions never change for a URL, so entries default
  to a 30-day TTL (set per call via `:cache_ttl`, or bypass with
  `cache: false`).

  Degrades gracefully: if the table isn't available (application not
  started, e.g. `:runtime` disabled), `fetch/3` just runs the fun.
  """

  use GenServer

  @table :dims_cache
  # Lazy sweep: every N inserts, drop expired entries so long-running
  # apps don't accumulate rows for URLs they'll never probe again.
  @sweep_every 500

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
    {:ok, %{}}
  end

  @doc "Get `key` from cache or run `fun`, caching a non-nil result for `ttl` ms."
  def fetch(key, ttl, fun) do
    now = System.monotonic_time(:millisecond)

    case :ets.lookup(@table, key) do
      [{^key, val, expires}] when expires > now -> val
      _ -> run_and_put(key, ttl, fun, now)
    end
  rescue
    ArgumentError -> fun.()
  end

  defp run_and_put(key, ttl, fun, now) do
    val = fun.()

    # nil (failed probe) is not cached — a later call can retry.
    if val != nil do
      :ets.insert(@table, {key, val, now + ttl})
      maybe_sweep(now)
    end

    val
  end

  defp maybe_sweep(now) do
    count = :ets.update_counter(@table, :__insert_count__, {2, 1}, {:__insert_count__, 0})

    if rem(count, @sweep_every) == 0 do
      :ets.select_delete(@table, [
        {{:"$1", :_, :"$2"}, [{:is_integer, :"$2"}, {:<, :"$2", now}], [true]}
      ])
    end
  rescue
    ArgumentError -> :ok
  end
end
