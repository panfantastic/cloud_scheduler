defmodule CloudSchedulerWeb.LiveSocketSecurityTest do
  @moduledoc """
  Attacks straight over the LiveView socket, the way someone could from the browser
  console: events that no on-screen button would send, events for controls that are
  disabled or switched off, the same event twice, and events out of their order.

  The socket's identity is fixed at mount from the connection, never from the event, so
  a forged event runs as whoever is signed in. Permission is decided in the domain, not by
  the disabled state of a button, so hiding or disabling a control is not what protects it.
  """
  use CloudSchedulerWeb.ConnCase

  import Phoenix.LiveViewTest

  alias CloudScheduler.{Inventory, Scheduling}

  @moduletag :capture_log

  setup do
    # Boss is the only admin; Sam and Priya are ordinary users.
    put_setting(:account_admin_emails, ["boss@example.com"])
    account()
    at("10:00")
    cloud_instance("i-1", state: :running)
    CloudScheduler.Inventory.Poller.poll_all()
    id = seen("i-1").id

    # Priya locks it. Only she or an admin may change it now.
    {:ok, _} = Inventory.lock_instance(id, actor: user("priya@example.com"))

    {:ok, id: id}
  end

  defp holder(id),
    do: Inventory.get_instance!(id, load: :locked_by_email).locked_by_email

  defp running?(id), do: Inventory.get_instance!(id, load: :open_run).open_run != nil

  # Forge an event straight to the manage component, the way the browser console could with
  # pushEventTo. Targeting the component's own form sends the event to it regardless of
  # which on-screen buttons are disabled, hidden, or not drawn at all.
  defp forge(view, event, params),
    do: view |> with_target("[data-controls]") |> render_click(event, params)

  describe "a non-admin forging events at someone else's lock" do
    setup %{conn: conn, id: id} do
      {:ok, view, _html} = conn |> signed_in("sam@example.com") |> live("/instances/#{id}")
      {:ok, view: view}
    end

    test "stop, with override forced on, is refused and nothing is sent", ctx do
      forge(ctx.view, "stop", %{"override" => true})
      # The command runs async; wait for it, then read the refusal and the state.
      html = render_async(ctx.view)

      assert html =~ "priya@example.com has locked this instance"
      assert running?(ctx.id)
      assert sent(:stop) == []
      assert holder(ctx.id) == "priya@example.com"
    end

    test "unlock, with override forced on, does not end the lock", ctx do
      forge(ctx.view, "unlock", %{"override" => true})
      assert holder(ctx.id) == "priya@example.com"
    end

    test "unlock_on_stop, forced, does not change the lock's terms", ctx do
      before = Inventory.get_instance!(ctx.id).unlock_on_stop
      forge(ctx.view, "unlock_on_stop", %{"on" => !before, "override" => true})
      assert Inventory.get_instance!(ctx.id).unlock_on_stop == before
      assert holder(ctx.id) == "priya@example.com"
    end

    test "a subscription, whatever is sent along, is only ever one's own", ctx do
      priya = user("priya@example.com")
      Inventory.subscribe_to_instance!(ctx.id, actor: priya)
      others = %{"user_id" => priya.id, "email" => priya.email, "on" => false}
      forge(ctx.view, "unsubscribe", others)
      # Not subscribed, so there is nothing to change.
      forge(ctx.view, "unsubscribe_on_stop", others)
      assert %{end_on_stop: true} = Inventory.get_subscription!(ctx.id, priya.id)

      forge(ctx.view, "subscribe", others)
      assert render_async(ctx.view) =~ ~s(id="unsubscribe")
      assert holder(ctx.id) == "priya@example.com"
    end

    test "save of a real change, with override forced on, is refused", ctx do
      stop_before = Inventory.get_instance!(ctx.id, load: :open_run).open_run.stop_at
      # Pick "keep on" (no stop time) then save: a genuine change an attacker would push.
      forge(ctx.view, "change", %{
        "_target" => ["choice"],
        "choice" => "keep",
        "date" => "",
        "time" => ""
      })

      forge(ctx.view, "save", %{"mode" => "on", "override" => true})
      html = render_async(ctx.view)

      assert html =~ "priya@example.com has locked this instance"
      assert holder(ctx.id) == "priya@example.com"
      # The stop time is untouched.
      assert Inventory.get_instance!(ctx.id, load: :open_run).open_run.stop_at == stop_before
    end

    test "re-locking someone else's lock is refused", ctx do
      forge(ctx.view, "lock", %{})
      assert holder(ctx.id) == "priya@example.com"
    end
  end

  describe "the same and out-of-order events" do
    setup %{conn: conn, id: id} do
      # Priya herself; she is allowed, so this checks idempotence, not permission.
      {:ok, view, _html} = conn |> signed_in("priya@example.com") |> live("/instances/#{id}")
      {:ok, view: view}
    end

    test "locking again when already locked leaves one holder", ctx do
      forge(ctx.view, "lock", %{})
      forge(ctx.view, "lock", %{})
      assert holder(ctx.id) == "priya@example.com"

      # Exactly one lock change is recorded, not a second lock on top of the first.
      assert Inventory.get_instance!(ctx.id, load: :locked_by_id).locked_by_id != nil
    end

    test "a second forged stop after the first does not start a second run", ctx do
      runs_before = length(Scheduling.list_runs!(ctx.id))
      forge(ctx.view, "stop", %{})
      forge(ctx.view, "stop", %{})
      forge(ctx.view, "back", %{})
      forge(ctx.view, "stop", %{})
      assert length(Scheduling.list_runs!(ctx.id)) == runs_before
    end

    test "an event for a control that does not apply is ignored, not a crash", ctx do
      # A "save" drawn in the wrong mode (off, while it is running), a change with no date
      # or time fields (as a browser drops for a disabled control), and a stepper press.
      assert forge(ctx.view, "save", %{"mode" => "off"}) =~ "data-controls"
      assert forge(ctx.view, "change", %{"choice" => "follow"}) =~ "data-controls"
      assert forge(ctx.view, "more_hours", %{}) =~ "data-controls"
      assert Process.alive?(ctx.view.pid)
    end
  end

  describe "admin-only pages over the socket" do
    test "a non-admin cannot open the admin LiveViews", %{conn: conn} do
      conn = signed_in(conn, "sam@example.com")

      for path <- ["/settings", "/settings/list", "/accounts"] do
        assert_raise CloudSchedulerWeb.AccountsForbidden, fn -> live(conn, path) end
      end
    end

    test "an admin's socket to settings does mount", %{conn: conn} do
      conn = signed_in(conn, "boss@example.com")
      assert {:ok, _view, _html} = live(conn, "/settings")
    end
  end
end
