defmodule CloudSchedulerWeb.EventsLive do
  @moduledoc """
  What arrived in one account's event queue, what the app found by itself, and what it did
  about each. Only for the people in `ACCOUNT_ADMIN_EMAILS`. SPEC.md, section 8.

  New events wait behind a button, so that no line moves while someone reads.
  """
  use CloudSchedulerWeb, :live_view

  on_mount {CloudSchedulerWeb.SignIn, {:account_admin, "/accounts"}}

  alias CloudScheduler.{Clock, Inventory, Settings}
  alias CloudScheduler.Inventory.EventLog
  alias CloudSchedulerWeb.{Times, Viewer}

  @page 50

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    if connected?(socket) do
      Inventory.subscribe()
      Viewer.every_minute()
    end

    account = Inventory.get_account!(id, load: [:region_statuses])

    # Someone may have removed it a moment ago.
    if account.status == :removed do
      {:ok, push_navigate(socket, to: ~p"/accounts")}
    else
      {:ok,
       socket |> assign(account: account, page_title: "Events of #{account.name}") |> newest()}
    end
  end

  @impl true
  def handle_event("newest", _params, socket), do: {:noreply, newest(socket)}

  def handle_event("older", _params, socket) do
    {:noreply, socket |> update(:limit, &(&1 + @page)) |> show_events()}
  end

  @impl true
  def handle_info(news, socket) when news in [:inventory_changed, :minute] do
    account = Inventory.get_account!(socket.assigns.account.id, load: [:region_statuses])
    {:noreply, socket |> assign(account: account, now: Clock.now()) |> count()}
  end

  defp newest(socket) do
    socket |> assign(limit: @page, upto: nil, now: Clock.now()) |> show_events()
  end

  defp show_events(%{assigns: assigns} = socket) do
    # One more than fits, to know whether there are older ones.
    events =
      Inventory.list_events!(assigns.account.id, assigns.upto, query: [limit: assigns.limit + 1])

    {shown, rest} = Enum.split(events, assigns.limit)
    upto = assigns.upto || Enum.find_value(shown, 0, & &1.id)
    ids = shown |> Enum.map(& &1.instance_id) |> Enum.uniq() |> Enum.reject(&is_nil/1)
    these = [account_id: assigns.account.id, external_id: [in: ids]]
    instances = Inventory.find_instances!(query: [filter: these])

    socket
    |> assign(
      events: shown,
      older?: rest != [],
      upto: upto,
      instances: Map.new(instances, &{&1.external_id, &1})
    )
    |> count()
  end

  defp count(%{assigns: %{account: account, upto: upto, events: events}} = socket) do
    assign(socket,
      new: EventLog.count_after(account.id, upto),
      changed?: EventLog.came_again?(events)
    )
  end

  defp queue_errors(%{event_queue_name: nil}), do: []

  defp queue_errors(account) do
    for %{queue_error: error, region: region} when error != nil <- account.region_statuses,
        region in account.regions,
        do: {region, String.trim_trailing(error, ".")}
  end

  defp said(%{kind: :state_change, detail: nil}), do: "Its state changed"
  defp said(%{kind: :state_change, detail: state}), do: "It is #{String.replace(state, "-", " ")}"
  defp said(%{kind: :tag_change, detail: nil}), do: "Its tags changed"
  defp said(%{kind: :tag_change, detail: keys}), do: "Changed tags: #{keys}"
  defp said(%{kind: :found, detail: state}), do: "New instance, #{state_words(state)}"
  defp said(%{kind: :terminated}), do: "It was terminated"
  defp said(%{kind: :started}), do: "It was started outside the app"
  defp said(%{kind: :stopped}), do: "It was stopped outside the app"
  defp said(%{detail: detail}), do: detail || "Something else"

  defp state_words("pending"), do: "starting"
  defp state_words(state), do: String.replace(state, "_", " ")

  defp source_words(:event), do: "From an event"
  defp source_words(:poll), do: "Found by polling"
  defp source_words(:app), do: "Found when the app checked it"

  defp new_words(0, false), do: "No new events"
  defp new_words(0, true), do: "Update the list"
  defp new_words(1, _changed?), do: "Show 1 new event"
  defp new_words(n, _changed?), do: "Show #{n} new events"

  defp day_words(1), do: "1 day"
  defp day_words(n), do: "#{n} days"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app page={:accounts} flash={@flash} current_user={@current_user}>
      <.link navigate={~p"/accounts"} class="link">All accounts</.link>

      <div class="flex flex-wrap items-start justify-between gap-3">
        <h1 class="text-2xl font-bold wrap-anywhere">Events of {@account.name}</h1>
        <button
          id="show-new"
          type="button"
          phx-click="newest"
          disabled={@new == 0 and not @changed?}
          class="btn btn-plain w-60"
        >
          {new_words(@new, @changed?)}
        </button>
      </div>

      <p class="max-w-3xl">
        What arrived in the account's event queue, what the app found by polling, and what it did
        about each. A poll that finds nothing new isn't listed. Events are kept for {day_words(
          Settings.event_log_days()
        )}.
      </p>

      <div id="queue" aria-live="polite" class="h-20 overflow-y-auto">
        <p :if={@account.status == :off}>
          <b>The account is switched off</b>, so the app doesn't read its queue.
        </p>
        <p :if={@account.status == :on and @account.event_queue_name == nil}>
          <%= if Settings.event_queue_arns() == [] do %>
            The account has no event queue, so it is kept up to date by polling. To get events,
            type the queue's name on the account's Edit page.
          <% else %>
            The account has no event queue of its own. Its events from the central queue are
            listed here.
          <% end %>
        </p>
        <p :for={{region, error} <- queue_errors(@account)} class="text-error wrap-anywhere">
          Can't read the event queue in {region}: {error}.
        </p>
      </div>

      <p :if={@events == []} id="no-events" class="font-bold">
        No events in the last {day_words(Settings.event_log_days())}.
      </p>

      <div :if={@events != []} class="overflow-x-auto">
        <table id="events" class="table table-fixed min-w-5xl [&_td]:align-top [&_tr]:text-base">
          <thead>
            <tr>
              <th class="w-[17%]">Noticed</th>
              <th class="w-[17%]">Happened</th>
              <th class="w-[17%]">Instance</th>
              <th class="w-[17%]">What happened</th>
              <th>What the app did</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={event <- @events} data-event={event.id}>
              <td>
                <p>{Times.capitalize(Times.exact(event.received_at, @now, @timezone))}</p>
                <p data-role="source" class="text-base-content/70">{source_words(event.source)}</p>
                <p :if={event.deliveries > 1} data-role="again">
                  Came {event.deliveries} times, last {Times.exact(
                    event.last_received_at,
                    @now,
                    @timezone
                  )}
                </p>
              </td>
              <td>
                {cond do
                  event.happened_at ->
                    Times.capitalize(Times.exact(event.happened_at, @now, @timezone))

                  event.not_before ->
                    "After #{Times.exact(event.not_before, @now, @timezone)}"

                  true ->
                    "Not said"
                end}
              </td>
              <td class="wrap-anywhere">
                <%= if instance = @instances[event.instance_id] do %>
                  <.link navigate={~p"/instances/#{instance.id}"} class="link">
                    {instance.name || instance.external_id}
                  </.link>
                  <p :if={instance.name}>{instance.external_id}</p>
                <% else %>
                  <p>{event.instance_id || "None"}</p>
                <% end %>
                <p>{event.region}</p>
              </td>
              <td class="wrap-anywhere">{said(event)}</td>
              <td data-role="note" class={["wrap-anywhere", event.outcome == :failed && "text-error"]}>
                {event.note}
              </td>
            </tr>
          </tbody>
        </table>
      </div>

      <button :if={@older?} id="show-older" type="button" phx-click="older" class="btn btn-plain">
        Show older events
      </button>
    </Layouts.app>
    """
  end
end
