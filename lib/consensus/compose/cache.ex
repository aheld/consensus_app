defmodule Consensus.Compose.Cache do
  @moduledoc """
  The describe-to-create instance of the parameterised `Consensus.LinkPreview.Cache`
  — a third supervised child of that module, owning this module's own ETS table,
  rather than duplicating ~120 lines (the same pattern as `Consensus.Discovery.Cache`).

  Keyed by the normalized compose prompt, so a double-pressed **Compose →** or a
  quick re-submit of the same sentence costs one model call, not several. The hit
  rate is low by nature — prompts are nearly unique — but routing the one external
  call through a cache from the first commit is a working agreement and the mechanism
  already exists.

  TTLs are passed per put, not read from the LinkPreview config keys: a `{:ok, _}`
  suggestion is held briefly, and an `{:error, :unavailable}` only a minute, so a
  transient model outage heals quickly. `Consensus.Compose.suggest/1` only ever
  stores those two — it never caches `:too_long` / `:not_a_choice` (those are facts
  about the input, cheap to recompute and wrong to pin).
  """

  alias Consensus.LinkPreview.Cache

  @table __MODULE__
  @ttl_ms :timer.minutes(30)
  @error_ttl_ms :timer.minutes(1)

  def start_link(opts), do: Cache.start_link(Keyword.put(opts, :table, @table))

  def child_spec(opts) do
    %{id: __MODULE__, start: {__MODULE__, :start_link, [opts]}}
  end

  @doc "See `Consensus.LinkPreview.Cache.get/2` — this instance's table."
  @spec get(term()) :: {:hit, term()} | :miss
  def get(key), do: Cache.get(@table, key)

  @doc """
  Stores `value` (`{:ok, _}` or `{:error, _}`) under `key` with this instance's short
  TTLs. See `Consensus.LinkPreview.Cache.put/4`.
  """
  @spec put(term(), {:ok, term()} | {:error, term()}) :: :ok
  def put(key, value) do
    Cache.put(@table, key, value, ttl_ms: @ttl_ms, error_ttl_ms: @error_ttl_ms)
  end

  @doc "Empties this instance's table (the sibling instances are untouched). For tests."
  @spec flush() :: :ok
  def flush, do: Cache.flush(@table)

  @doc "Entry count of this instance's table. For tests."
  @spec size() :: non_neg_integer()
  def size, do: Cache.size(@table)
end
