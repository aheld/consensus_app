defmodule Consensus.Compose.Client.GeminiTest do
  use ExUnit.Case, async: true

  alias Consensus.Compose.Client.Gemini

  describe "decode/1" do
    test "decodes a well-formed response" do
      body = %{
        "candidates" => [
          %{
            "content" => %{
              "parts" => [
                %{"text" => ~s({"title":"Dinner","options":["Indian","Pizza"],"is_choice":true})}
              ]
            }
          }
        ]
      }

      assert Gemini.decode(body) ==
               {:ok, %{title: "Dinner", options: ["Indian", "Pizza"], is_choice: true}}
    end

    test "returns :bad_response for malformed JSON" do
      body = %{
        "candidates" => [
          %{"content" => %{"parts" => [%{"text" => "not json"}]}}
        ]
      }

      assert Gemini.decode(body) == {:error, :bad_response}
    end

    test "returns :bad_response when candidates missing" do
      assert Gemini.decode(%{}) == {:error, :bad_response}
    end
  end
end
