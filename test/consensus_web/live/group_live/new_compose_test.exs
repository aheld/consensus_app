defmodule ConsensusWeb.GroupLive.NewComposeTest do
  @moduledoc """
  The describe-to-create compose box on `01 setup` (docs/plans/describe-to-create.md,
  Task 5).

  Same `$callers` stub idiom as `options_assist_test.exs`: `Consensus.ComposeClientStub`
  is installed in the test process and found from inside the compose `start_async` Task by
  walking `$callers`, so the model never runs for real. A signed-in organizer stands in for
  both identities — the compose box and the create path it reuses are identical for an
  accountless organizer (D-058).
  """
  use ConsensusWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Consensus.Activities
  alias Consensus.ComposeClientStub

  setup :register_and_log_in_user

  setup do
    # The suggest cache is a supervised global ETS table; flush so one case's result never
    # becomes another's unexpected hit.
    Consensus.Compose.Cache.flush()
    :ok
  end

  defp compose(lv, prompt) do
    lv |> form("#compose-form", %{compose_prompt: prompt}) |> render_submit()
    render_async(lv)
  end

  test "compose fills a blank title and stages the options", %{conn: conn} do
    ComposeClientStub.stub_return({:ok, %{title: "Dinner", options: ["Indian", "Pizza"]}})

    {:ok, lv, _html} = live(conn, ~p"/groups/new")
    compose(lv, "a choice between indian and pizza")

    assert has_element?(lv, "#group-form input[name='group[title]'][value='Dinner']")
    assert has_element?(lv, "#staged-options", "Indian")
    assert has_element?(lv, "#staged-options", "Pizza")
  end

  test "compose does not overwrite a title the organizer already typed", %{conn: conn} do
    ComposeClientStub.stub_return({:ok, %{title: "Dinner", options: ["Indian", "Pizza"]}})

    {:ok, lv, _html} = live(conn, ~p"/groups/new")
    lv |> form("#group-form", group: %{title: "My night"}) |> render_change()
    compose(lv, "indian or pizza")

    assert has_element?(lv, "#group-form input[name='group[title]'][value='My night']")
    assert has_element?(lv, "#staged-options", "Indian")
  end

  test "Add the options → creates the staged :draft activities in order and lands on 02",
       %{conn: conn, scope: scope} do
    ComposeClientStub.stub_return({:ok, %{title: "Dinner", options: ["Indian", "Pizza", "Thai"]}})

    {:ok, lv, _html} = live(conn, ~p"/groups/new")
    compose(lv, "indian, pizza or thai")

    lv |> element("#group-form button[phx-value-key='tomorrow']") |> render_click()

    assert {:error, {:live_redirect, %{to: to}}} =
             lv |> form("#group-form") |> render_submit()

    assert to =~ ~r{\A/groups/\d+/options\z}
    id = to |> String.split("/") |> Enum.at(2) |> String.to_integer()

    group = Activities.get_group!(scope, id)
    assert Enum.map(group.activities, & &1.name) == ["Indian", "Pizza", "Thai"]
    assert group.status == :draft
  end

  test "an over-long prompt shows the notice and stages nothing", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/groups/new")
    compose(lv, String.duplicate("a", 201))

    assert has_element?(lv, "#compose-notice", "Keep it short")
    refute has_element?(lv, "#staged-options")
  end

  test "a non-choice prompt shows the notice and stages nothing", %{conn: conn} do
    ComposeClientStub.stub_return({:ok, %{title: nil, options: [], is_choice: false}})

    {:ok, lv, _html} = live(conn, ~p"/groups/new")
    compose(lv, "what should we even do tonight")

    assert has_element?(lv, "#compose-notice", "Describe a short choice")
    refute has_element?(lv, "#staged-options")
  end

  test "an unavailable model leaves a usable manual form and shows no error text",
       %{conn: conn} do
    ComposeClientStub.stub_return({:error, :unavailable})

    {:ok, lv, _html} = live(conn, ~p"/groups/new")
    compose(lv, "mmmmmmmm")

    refute has_element?(lv, "#compose-notice")
    refute has_element?(lv, "#staged-options")
    assert has_element?(lv, "#group-form input[name='group[title]']")
  end

  test "a typed compose prompt arms the unsaved-draft guard", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/groups/new")
    refute has_element?(lv, "#chrome-back[data-confirm]")

    lv |> form("#compose-form", %{compose_prompt: "indian or pizza"}) |> render_change()
    assert has_element?(lv, "#chrome-back[data-confirm]")
  end

  test "staged options arm the unsaved-draft guard", %{conn: conn} do
    ComposeClientStub.stub_return({:ok, %{title: "Dinner", options: ["Indian", "Pizza"]}})

    {:ok, lv, _html} = live(conn, ~p"/groups/new")
    compose(lv, "indian or pizza")

    assert has_element?(lv, "#chrome-back[data-confirm]")
  end

  test "Clear removes the staged options", %{conn: conn} do
    ComposeClientStub.stub_return({:ok, %{title: "Dinner", options: ["Indian", "Pizza"]}})

    {:ok, lv, _html} = live(conn, ~p"/groups/new")
    compose(lv, "indian or pizza")
    assert has_element?(lv, "#staged-options", "Indian")

    lv |> element("#staged-options button", "Clear") |> render_click()
    refute has_element?(lv, "#staged-options")
  end

  test "submitting while a compose is still in flight defers, then saves with the options",
       %{conn: conn, scope: scope} do
    # The real model call takes seconds. A stub that blocks until released lets us submit
    # the group form while `:composing?` is still true — the production race that created
    # a group with no options and navigated away before the suggestion arrived.
    test = self()

    ComposeClientStub.stub(fn _prompt, _opts ->
      # Report the Task's own pid so the test can release *this* process; `receive` here
      # blocks the async Task, not the test.
      send(test, {:compose_started, self()})
      receive do: (:release -> :ok)
      {:ok, %{title: "Dinner", options: ["Indian", "Pizza", "Thai"], is_choice: true}}
    end)

    {:ok, lv, _html} = live(conn, ~p"/groups/new")

    lv |> form("#compose-form", %{compose_prompt: "indian, pizza or thai"}) |> render_submit()
    assert_receive {:compose_started, task_pid}, 1000

    # Fill the deadline and press "Add the options →" before the model returns.
    lv |> element("#group-form button[phx-value-key='tomorrow']") |> render_click()
    html = lv |> form("#group-form", group: %{title: "My night"}) |> render_submit()

    # The save must NOT redirect yet — it is deferred until the suggestion resolves.
    assert html =~ "group-form", "a mid-compose save must defer, not create an empty group"

    # Release the model call; the deferred save now runs with the options staged.
    send(task_pid, :release)
    {to, _flash} = assert_redirect(lv, 2000)

    id = to |> String.split("/") |> Enum.at(2) |> String.to_integer()
    group = Activities.get_group!(scope, id)
    assert Enum.map(group.activities, & &1.name) == ["Indian", "Pizza", "Thai"]
  end
end
