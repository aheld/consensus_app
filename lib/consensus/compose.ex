defmodule Consensus.Compose do
  @moduledoc """
  Describe-to-create: turns one typed sentence on `01 setup` into a staged title
  and a list of bare option names for the existing wizard (see
  `docs/plans/describe-to-create.md`).

  `suggest/1` is the orchestrator: it guards the prompt (length cap, injection is
  neutralised in the system prompt), checks the cache, calls the configured model
  client, validates and stages the result, and falls back **silently** to
  `deterministic/1` whenever the model is unreachable, unkeyed, or unusable — the
  app's "failure is silence" habit (D-052). A rejected *input* is visible
  (`:too_long`, `:not_a_choice`); a failed *service* is not.

  `deterministic/1` is the pure, network-free parser — it strips a conversational
  lead-in, splits the remaining text on commas / " and " / " or ", and titlecases
  the pieces. It is both the standalone fallback and what `suggest/1` drops to.

  Options are **bare names** (`%{name: "Indian"}`): nothing here classifies an
  activity type (invariant 12), and nothing in the organizer's text is ever treated
  as an instruction to the model.
  """

  alias Consensus.Activities.Activity
  alias Consensus.Compose.Cache

  # A choice is a short phrase, not a paragraph; the cap also bounds model cost/abuse.
  @max_prompt_length 200
  @max_options 8
  # A vote needs at least two things to pick between. The model path enforces this
  # (spec input-guard 2: an empty OR single-option extraction is not a choice); the
  # deterministic fallback is more lenient by design (spec flow step 4 stages ≥1).
  @min_options 2
  # Used when the model returns no title, and for the deterministic fallback, which has
  # none. The organizer edits it on 01; it is only ever a suggestion.
  @default_title "Let's decide"

  # Conversational openers we peel off before looking for a list. Longest-first
  # is not required because each is matched against the start of the string.
  @lead_ins [
    "a choice between",
    "choose between",
    "let's do",
    "how about"
  ]

  # A list separator: a comma, or the words "and"/"or" surrounded by whitespace
  # (the spaces are what keep "Indian" or "sandals" from being torn apart).
  @separators ~r/\s*,\s*|\s+and\s+|\s+or\s+/iu

  @doc """
  The cap, in characters, that `suggest/1` enforces on a trimmed prompt.

  Public so the `01 setup` compose box can render a live counter in the same
  unit the server actually measures (graphemes via `String.length/1`), rather
  than a `maxlength` attribute the browser counts differently (invariant 11).
  """
  @spec max_prompt_length() :: pos_integer()
  def max_prompt_length, do: @max_prompt_length

  @doc """
  Turns a typed sentence into a staged `%{title, options}` for the wizard.

  Guards and routing, in order (see `docs/plans/describe-to-create.md`):

    * trimmed prompt over #{@max_prompt_length} characters ⇒ `{:error, :too_long}`,
      before any model call (never cached);
    * a cache hit ⇒ the cached result;
    * no `api_key` configured ⇒ straight to the deterministic fallback;
    * otherwise the configured model client runs. `is_choice: false`, or fewer than
      #{@min_options} usable options, ⇒ `{:error, :not_a_choice}`; a usable set ⇒
      `{:ok, %{title, options}}` (names validated against `Activity.changeset/2`,
      deduped, capped);
    * any model/service failure (transport, `:bad_response`) ⇒ the deterministic
      fallback, **silently**: options found ⇒ `{:ok, …}`, none ⇒ `{:error, :unavailable}`.

  Never raises. `{:ok, _}` and `{:error, :unavailable}` are cached; `:too_long` and
  `:not_a_choice` are facts about the input and are not.
  """
  @spec suggest(String.t()) ::
          {:ok, %{title: String.t(), options: [String.t()]}}
          | {:error, :too_long | :not_a_choice | :unavailable}
  def suggest(prompt) when is_binary(prompt) do
    trimmed = String.trim(prompt)

    if String.length(trimmed) > @max_prompt_length do
      {:error, :too_long}
    else
      key = cache_key(trimmed)

      case Cache.get(key) do
        {:hit, value} ->
          value

        :miss ->
          result = compute(trimmed)
          maybe_cache(key, result)
          result
      end
    end
  end

  defp compute(trimmed) do
    if api_key_configured?() do
      case client().generate(trimmed, []) do
        {:ok, %{is_choice: true, options: options} = ok} ->
          case build_options(options) do
            names when length(names) >= @min_options ->
              {:ok, %{title: title(Map.get(ok, :title)), options: names}}

            _ ->
              {:error, :not_a_choice}
          end

        {:ok, _not_a_choice} ->
          {:error, :not_a_choice}

        {:error, _reason} ->
          fallback(trimmed)
      end
    else
      fallback(trimmed)
    end
  end

  # The silent service-failure path: whatever the deterministic parser can salvage,
  # staged without a word; nothing at all ⇒ :unavailable.
  defp fallback(trimmed) do
    case deterministic(trimmed) do
      [] -> {:error, :unavailable}
      names -> {:ok, %{title: @default_title, options: names}}
    end
  end

  # The model's option list → trimmed, name-validated, deduped, capped. The licence/
  # name rules live in `Activity.changeset/2`, so a name the pool itself would reject
  # never gets staged.
  defp build_options(options) when is_list(options) do
    options
    |> Enum.map(&trim_name/1)
    |> Enum.filter(&valid_name?/1)
    |> dedupe()
    |> Enum.take(@max_options)
  end

  defp build_options(_), do: []

  defp trim_name(name) when is_binary(name), do: String.trim(name)
  defp trim_name(_), do: ""

  defp valid_name?(name), do: Activity.changeset(%Activity{}, %{name: name}).valid?

  defp title(title) when is_binary(title) do
    case String.trim(title) do
      "" -> @default_title
      trimmed -> trimmed
    end
  end

  defp title(_), do: @default_title

  defp cache_key(trimmed) do
    normalized = trimmed |> String.downcase() |> String.replace(~r/\s+/u, " ")
    {:suggest, normalized}
  end

  defp maybe_cache(key, {:ok, _} = result), do: Cache.put(key, result)
  defp maybe_cache(key, {:error, :unavailable} = result), do: Cache.put(key, result)
  defp maybe_cache(_key, _result), do: :ok

  defp client, do: Application.get_env(:consensus, Consensus.Compose, [])[:client]

  defp api_key_configured? do
    case Application.get_env(:consensus, Consensus.Compose, [])[:api_key] do
      key when is_binary(key) and key != "" -> true
      _ -> false
    end
  end

  @doc """
  Parses a free-text prompt into titlecased option names.

  Returns `[]` when the text carries no list at all (no separator found), so a
  plain question like "what should we do" yields nothing rather than one bogus
  option. Blanks are dropped, duplicates are removed case-insensitively keeping
  first-seen order, and the result is capped at #{@max_options}. Pure; never
  touches the network.
  """
  @spec deterministic(String.t()) :: [String.t()]
  def deterministic(prompt) when is_binary(prompt) do
    text = prompt |> String.trim() |> strip_lead_in()

    case Regex.split(@separators, text) do
      [_single] ->
        []

      parts ->
        parts
        |> Enum.map(&clean/1)
        |> Enum.reject(&(&1 == ""))
        |> dedupe()
        |> Enum.take(@max_options)
    end
  end

  defp strip_lead_in(text) do
    Enum.reduce_while(@lead_ins, text, fn lead, acc ->
      if String.starts_with?(String.downcase(acc), lead) do
        {:halt, acc |> String.slice(String.length(lead)..-1//1) |> String.trim()}
      else
        {:cont, acc}
      end
    end)
  end

  defp clean(part) do
    part
    |> String.replace(~r/^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$/u, "")
    |> String.trim()
    |> titlecase()
  end

  defp titlecase(""), do: ""

  defp titlecase(text) do
    text
    |> String.split(~r/\s+/)
    |> Enum.map_join(" ", &String.capitalize/1)
  end

  defp dedupe(names) do
    names
    |> Enum.reduce({[], MapSet.new()}, fn name, {acc, seen} ->
      key = String.downcase(name)

      if MapSet.member?(seen, key) do
        {acc, seen}
      else
        {[name | acc], MapSet.put(seen, key)}
      end
    end)
    |> elem(0)
    |> Enum.reverse()
  end
end
