defmodule Consensus.ComposeRuntimeConfigTest do
  @moduledoc """
  `config/runtime.exs` wiring for describe-to-create's model key.

  `GEMINI_API_KEY` configures `Consensus.Compose`'s `:api_key` in dev and prod alike —
  so `mix phx.server` with the var exported calls the real model — but never in test,
  which `config/test.exs` drives through `Consensus.ComposeClientStub`. Evaluated with
  `Config.Reader` the same way `health_controller_test.exs` reads `config/prod.exs`, so a
  regression here fails `mix test` rather than only surfacing on a developer's machine.
  """
  use ExUnit.Case, async: false

  @runtime "config/runtime.exs"

  # Evaluate runtime.exs for `env` with `GEMINI_API_KEY` set to `api_key` (or absent when
  # nil), and return whatever it configured as the Compose `:api_key`. The :prod branch is
  # never evaluated here (it needs SECRET_KEY_BASE and a volume), so :dev and :test are safe.
  defp compose_api_key(env, api_key) do
    original = System.get_env("GEMINI_API_KEY")

    if api_key,
      do: System.put_env("GEMINI_API_KEY", api_key),
      else: System.delete_env("GEMINI_API_KEY")

    try do
      @runtime
      |> Config.Reader.read!(env: env, target: :host)
      |> Keyword.get(:consensus, [])
      |> Keyword.get(Consensus.Compose, [])
      |> Keyword.get(:api_key)
    after
      if original,
        do: System.put_env("GEMINI_API_KEY", original),
        else: System.delete_env("GEMINI_API_KEY")
    end
  end

  test "dev reads GEMINI_API_KEY into the Compose api_key" do
    assert compose_api_key(:dev, "dev-key-123") == "dev-key-123"
  end

  test "dev without GEMINI_API_KEY leaves the Compose api_key unset" do
    refute compose_api_key(:dev, nil)
  end

  test "test never reads GEMINI_API_KEY from the environment (the stub owns it)" do
    refute compose_api_key(:test, "should-be-ignored")
  end
end
