defmodule Consensus.ComposeClientStub do
  @moduledoc """
  The test implementation of `Consensus.Compose.Client`.

  There is no Mox in this project, so the stub is a plain module wired in by
  `config/test.exs`. A test installs a `generate/2` function with `stub/1`; every
  call runs it.

  It walks `$callers` for the same reason `Consensus.LinkPreviewStub` does:
  `Consensus.Compose.suggest/1` is driven from a `start_async` in the LiveView
  tests, which runs in a `Task`, and `Task` copies the spawning process's
  `:"$callers"` chain into the new process. Walking it finds the test process
  that installed the stub, so a stub is visible to the test that set it and to
  anything that test spawned through `Task`/`start_async`, and to nobody else.
  """

  @behaviour Consensus.Compose.Client

  @impl true
  def generate(prompt, opts) do
    case lookup() do
      nil -> {:error, :not_configured}
      fun -> fun.(prompt, opts)
    end
  end

  @doc """
  Installs the response function for this process and anything it spawns. The
  function receives `(prompt, opts)` and returns what `Consensus.Compose.Client`
  is specified to return — `{:ok, %{title:, options:, is_choice:}}` or
  `{:error, atom}`.
  """
  def stub(fun) when is_function(fun, 2), do: Process.put(__MODULE__, fun)

  @doc "Convenience: always answer with this `{:ok, result}` / `{:error, _}` value."
  def stub_return(value), do: stub(fn _prompt, _opts -> value end)

  defp lookup do
    Enum.find_value([self() | callers()], fn pid ->
      case Process.info(pid, :dictionary) do
        {:dictionary, dict} -> Keyword.get(dict, __MODULE__)
        nil -> nil
      end
    end)
  end

  defp callers, do: Process.get(:"$callers", [])
end
