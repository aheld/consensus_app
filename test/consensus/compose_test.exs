defmodule Consensus.ComposeTest do
  use ExUnit.Case, async: true

  alias Consensus.Compose

  describe "deterministic/1" do
    test "splits a clean choice sentence" do
      assert Compose.deterministic("a choice between Indian, pizza, Italian and Chinese") ==
               ["Indian", "Pizza", "Italian", "Chinese"]
    end

    test "handles 'or' and trailing punctuation" do
      assert Compose.deterministic("sushi or tacos!") == ["Sushi", "Tacos"]
    end

    test "dedupes case-insensitively" do
      assert Compose.deterministic("pizza, Pizza") == ["Pizza"]
    end

    test "returns [] for a sentence with no list" do
      assert Compose.deterministic("what should we do") == []
    end
  end
end
