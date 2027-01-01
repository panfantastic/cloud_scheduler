defmodule CloudScheduler.SlackNotifierTest do
  use CloudScheduler.DataCase

  alias CloudScheduler.Accounts.SlackContact
  alias CloudScheduler.{FakeSlackHttp, Notifier, SlackNotifier}
  alias CloudScheduler.Notifier.Message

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

  describe "S93 alerts on time: when Slack says that there are too many messages" do
    @busy {429, "", [{"Retry-After", "7"}]}

    test "it says how long to wait, and someone who tests their messages is told why" do
      slack(%{"chat.postMessage" => @busy})

      assert SlackNotifier.notify({:channel, "ops"}, "x") ==
               {:busy, 7_000, "Slack: HTTP status 429"}

      slack(%{"chat.postMessage" => {200, %{ok: false, error: "ratelimited"}}})
      assert {:busy, 1_000, "Slack: ratelimited"} = SlackNotifier.notify({:channel, "ops"}, "x")

      put_setting(:notifier, SlackNotifier)
      assert {:error, "Slack: ratelimited"} = Notifier.send_message({:channel, "ops"}, "x")
    end

    test "also when it looks for a person, who then isn't forgotten" do
      user = user()
      slack(%{"users.lookupByEmail" => @busy})
      assert {:busy, 7_000, _} = SlackNotifier.notify({:user, user.email}, "x")
      assert {:error, "Slack: HTTP status 429"} = SlackNotifier.find(user.email)

      for answer <- [@busy, {503, "x"}] do
        slack(%{"users.lookupByEmail" => {200, @found}, "chat.postMessage" => answer})
        SlackNotifier.notify({:user, user.email}, "x")
        assert CloudScheduler.Accounts.get_user!(user.email).slack_user_id == "U123"
      end
    end
  end

  test "S94 after the stop time: nothing is sent if looking for the person took until then" do
    user = user()
    at("09:57")
    still? = fn -> DateTime.before?(FakeClock.now(), utc("09:58")) end
    message = %Message{title: "x", link: {"a", "b"}, small: "x", still?: still?}

    FakeSlackHttp.answer(fn
      %{path: "/api/users.lookupByEmail"} -> at("09:58") && {200, @found}
      _post -> {200, %{ok: true}}
    end)

    assert SlackNotifier.notify({:user, user.email}, message) == :too_late
    assert paths() == ["/api/users.lookupByEmail"]
    at("09:57")
    assert SlackNotifier.notify({:user, user.email}, message) == :ok
  end

  test "S78 the alert: bold, text, a link and small text, with nothing read as markup" do
    slack(%{"chat.postMessage" => {200, %{ok: true}}})

    message = %Message{
      title: "R&D <*1*> stops at 18:00 today (London time)",
      text: "Locked by Sam.",
      link: {"Open R&D", "https://example.com/instances/1"},
      small: "Main account, prod"
    }

    assert :ok = SlackNotifier.notify({:channel, "ops"}, message)
    assert [%{input: input}] = FakeSlackHttp.requests()
    assert input["text"] == "R&amp;D &lt;*1*&gt; stops at 18:00 today (London time)"

    assert [
             %{
               "type" => "rich_text",
               "elements" => [%{"type" => "rich_text_section", "elements" => elements}]
             },
             %{
               "type" => "context",
               "elements" => [
                 %{"type" => "plain_text", "text" => "Main account, prod", "emoji" => false}
               ]
             }
           ] = input["blocks"]

    assert elements == [
             %{"type" => "text", "text" => message.title, "style" => %{"bold" => true}},
             %{"type" => "text", "text" => "\nLocked by Sam."},
             %{"type" => "text", "text" => "\n"},
             %{
               "type" => "link",
               "text" => "Open R&D",
               "url" => "https://example.com/instances/1"
             }
           ]

    assert :ok = SlackNotifier.notify({:channel, "ops"}, %{message | text: nil})

    assert [_, %{input: %{"blocks" => [%{"elements" => [section]}, _]}}] =
             FakeSlackHttp.requests()

    assert [_title, %{"text" => "\n"}, %{"type" => "link"}] = section["elements"]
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

  test "S63 own Slack details: what someone typed is used in place of their email" do
    user = user()
    slack(%{"users.lookupByEmail" => {200, @found}, "chat.postMessage" => {200, %{ok: true}}})
    CloudScheduler.Accounts.set_slack!(user, %{slack_contact: "s@example.org"})
    assert :ok = SlackNotifier.notify({:user, user.email}, "Hello")
    assert [%{input: %{"email" => "s@example.org"}}, _post] = FakeSlackHttp.requests()
  end

  test "S63 own Slack details: a member ID that stops working is asked about again" do
    user = user()
    CloudScheduler.Accounts.set_slack!(user, %{slack_contact: "U9", slack_user_id: "U9"})

    slack(%{
      "chat.postMessage" => {200, %{ok: false, error: "channel_not_found"}},
      "users.info" => {200, %{ok: true, user: %{id: "U9", deleted: true}}}
    })

    assert {:error, "Slack: channel_not_found"} = SlackNotifier.notify({:user, user.email}, "Hi")

    assert {:error, "sam@example.com isn't on Slack"} =
             SlackNotifier.notify({:user, user.email}, "Hi")

    assert List.last(FakeSlackHttp.requests()).input == %{"user" => "U9"}
  end

  test "S63 own Slack details: once saved, warnings go to the new one at once" do
    put_setting(:notifier, SlackNotifier)
    user = user() |> CloudScheduler.Accounts.set_slack!(%{slack_user_id: "UOLD"})
    slack(%{"users.info" => {200, @found}, "chat.postMessage" => {200, %{ok: true}}})
    assert {:ok, %{slack_contact: "U123"}, "U123", nil} = SlackContact.connect(user, " U123 ")
    assert :ok = SlackNotifier.notify({:user, user.email}, "Hello")
    assert List.last(FakeSlackHttp.requests()).input["channel"] == "U123"

    # A page that was opened before that can still go back to the email.
    slack(%{
      "users.lookupByEmail" => {200, %{ok: true, user: %{id: "UOLD", real_name: "Sam"}}},
      "chat.postMessage" => {200, %{ok: true}}
    })

    assert {:ok, %{slack_contact: nil, slack_user_id: "UOLD"}, "Sam", nil} =
             SlackContact.connect(user, "")

    assert CloudScheduler.Accounts.get_user!(user.email).slack_contact == nil
  end

  test "S63 own Slack details: a lookup under way doesn't undo what is saved meanwhile" do
    user = user()

    FakeSlackHttp.answer(fn
      %{path: "/api/users.lookupByEmail"} ->
        CloudScheduler.Accounts.set_slack!(user, %{slack_contact: "U5", slack_user_id: "U5"})
        {200, @found}

      _post ->
        {200, %{ok: true}}
    end)

    assert :ok = SlackNotifier.notify({:user, user.email}, "Hello")
    assert CloudScheduler.Accounts.get_user!(user.email).slack_user_id == "U5"
  end

  test "S63 own Slack details: finding someone by email or member ID" do
    person = %{id: "U1", real_name: "Sam Smith", profile: %{display_name: "sam"}}
    slack(%{"users.lookupByEmail" => {200, %{ok: true, user: person}}})
    assert {:ok, %{id: "U1", name: "Sam Smith"}} = SlackNotifier.find("sam@example.com")

    for {answer, expected} <- [
          {%{ok: true, user: %{person | real_name: ""}}, {:ok, %{id: "U1", name: "sam"}}},
          {%{ok: true, user: Map.put(person, :deleted, true)}, {:error, :not_found}},
          {%{ok: true, user: Map.put(person, :is_bot, true)}, {:error, :not_found}},
          {%{ok: false, error: "user_not_found"}, {:error, :not_found}},
          {%{ok: false, error: "missing_scope"}, {:error, "Slack: missing_scope"}}
        ] do
      slack(%{"users.info" => {200, answer}})
      assert SlackNotifier.find("U1") == expected
    end
  end

  test "every way that Slack fails is an error that says why" do
    for {answer, text} <- [
          {{200, %{ok: false, error: "not_in_channel"}}, "not_in_channel"},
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
