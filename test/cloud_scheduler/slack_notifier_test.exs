defmodule CloudScheduler.SlackNotifierTest do
  use CloudScheduler.DataCase

  alias CloudScheduler.{FakeSlackHttp, SlackNotifier}

  @moduletag :capture_log

  @found %{ok: true, user: %{id: "U123"}}

  defp slack(answers) do
    FakeSlackHttp.answer(fn %{path: "/api/" <> method} -> Map.fetch!(answers, method) end)
  end

  defp paths, do: Enum.map(FakeSlackHttp.requests(), & &1.path)

  test "a channel gets the text, with Slack's special characters made harmless" do
    slack(%{"chat.postMessage" => {200, %{ok: true}}})
    assert :ok = SlackNotifier.notify({:channel, "ops"}, "<!channel> R&D stops")

    assert [request] = FakeSlackHttp.requests()
    assert %{method: :post, host: "slack.com", path: "/api/chat.postMessage"} = request
    assert request.token == "Bearer xoxb-test"
    assert request.content_type =~ "application/json"

    assert %{"channel" => "ops", "text" => "&lt;!channel&gt; R&amp;D stops"} = request.input
    assert request.input["unfurl_links"] == false
  end

  test "a person is found by email once, and then remembered" do
    user()
    slack(%{"users.lookupByEmail" => {200, @found}, "chat.postMessage" => {200, %{ok: true}}})
    assert :ok = SlackNotifier.notify({:user, "sam@example.com"}, "Hello")
    assert :ok = SlackNotifier.notify({:user, "sam@example.com"}, "Again")

    assert [lookup, first, second] = FakeSlackHttp.requests()
    assert %{method: :get, input: %{"email" => "sam@example.com"}} = lookup
    assert %{"channel" => "U123", "text" => "Hello"} = first.input
    assert %{"channel" => "U123", "text" => "Again"} = second.input
  end

  test "someone who isn't on Slack is looked for again after a day" do
    user()
    at("09:00")
    slack(%{"users.lookupByEmail" => {200, %{ok: false, error: "users_not_found"}}})
    notify = fn -> SlackNotifier.notify({:user, "sam@example.com"}, "Hello") end
    assert {:error, error} = notify.()
    assert error =~ "sam@example.com isn't on Slack"
    FakeClock.advance(hour: 23)
    assert {:error, ^error} = notify.()
    assert length(paths()) == 1

    FakeClock.advance(hour: 1)
    slack(%{"users.lookupByEmail" => {200, @found}, "chat.postMessage" => {200, %{ok: true}}})
    assert :ok = notify.()
  end

  test "other failures of the lookup aren't remembered, and a refused person is looked up again" do
    user()
    slack(%{"users.lookupByEmail" => {200, %{ok: false, error: "missing_scope"}}})
    assert {:error, error} = SlackNotifier.notify({:user, "sam@example.com"}, "Hello")
    assert error =~ "missing_scope"

    refused = {200, %{ok: false, error: "channel_not_found"}}
    slack(%{"users.lookupByEmail" => {200, @found}, "chat.postMessage" => refused})
    for _ <- 1..2, do: {:error, _} = SlackNotifier.notify({:user, "sam@example.com"}, "Hello")
    assert Enum.count(paths(), &(&1 == "/api/users.lookupByEmail")) == 3
  end

  test "every way that Slack fails is an error that says why" do
    for {answer, text} <- [
          {{200, %{ok: false, error: "not_in_channel"}}, "not_in_channel"},
          {{429, "slow down"}, "429"},
          {{503, "<html>"}, "503"},
          {{200, "<html>"}, "200"},
          {{:error, %RuntimeError{message: "closed"}}, "closed"},
          {{:error, %RuntimeError{message: "bad header: Bearer xoxb-test"}}, "bad header"}
        ] do
      slack(%{"chat.postMessage" => answer})
      assert {:error, error} = SlackNotifier.notify({:channel, "ops"}, "Hello")
      assert error =~ text
      refute error =~ "xoxb"
    end
  end
end
