defmodule Consensus.Compose do
  @moduledoc """
  Describe-to-create: turns one typed sentence on `01 setup` into a staged title
  and a list of bare option names for the existing wizard (see
  `docs/plans/describe-to-create.md`).

  `deterministic/1` (this module's only public function for now) is the pure,
  network-free parser — it strips a conversational lead-in, splits the remaining
  text on commas / " and " / " or ", and titlecases the pieces. It is both the
  standalone fallback and, later, what `suggest/1` drops to when the model is
  unavailable. Options are **bare names** (`%{name: "Indian"}`): nothing here
  classifies an activity type (invariant 12).
  """

  @max_options 8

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
