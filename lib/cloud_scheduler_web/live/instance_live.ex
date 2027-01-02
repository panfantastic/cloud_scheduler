defmodule CloudSchedulerWeb.InstanceLive do
  @moduledoc "One instance: its run, its tags and what has been done to it."
  use CloudSchedulerWeb, :live_view

  import CloudSchedulerWeb.InstanceComponents
  import CloudSchedulerWeb.SchedulesModal

  alias CloudScheduler.{Clock, Inventory, Scheduling, Settings}
  alias CloudSchedulerWeb.{Older, Times, Viewer}

  # Of one run, unless someone asks for all of them.
  @changes 10

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    if connected?(socket) do
      Inventory.subscribe()
      Viewer.every_minute()
    end

    {:ok,
     socket
     |> assign(id: id, tag_key: Settings.managed_tag_key(), runs: nil, whole: MapSet.new())
     |> load()}
  end

  @impl true
  def handle_params(params, _uri, socket),
    do: {:noreply, assign(socket, schedule: Viewer.id(params["schedule"]), said: nil)}

  @impl true
  def handle_event("older", _params, socket),
    do: {:noreply, update(socket, :runs, &Older.more(reader(socket.assigns.id), &1))}

  # All that was done to one run, or only the latest again.
  def handle_event("whole", %{"run" => id}, socket) do
    case Enum.find(socket.assigns.runs.items, &(to_string(&1.id) == id)) do
      nil -> {:noreply, socket}
      run -> {:noreply, update(socket, :whole, &toggle(&1, run.id))}
    end
  end

  defp toggle(set, id),
    do: if(id in set, do: MapSet.delete(set, id), else: MapSet.put(set, id))

  @impl true
  def handle_info(news, socket) when news in [:inventory_changed, :minute],
    do: {:noreply, load(socket)}

  # From the editor, which goes back to the list by itself.
  def handle_info({:schedule, said}, socket), do: {:noreply, assign(socket, :said, said)}

  defp address(instance, nil), do: ~p"/instances/#{instance.id}"
  defp address(instance, schedule), do: ~p"/instances/#{instance.id}?schedule=#{schedule}"

  defp load(socket) do
    instance =
      Inventory.get_instance!(socket.assigns.id, load: details())

    assign(socket,
      instance: instance,
      runs: Older.again(reader(instance.id), socket.assigns.runs),
      days: Settings.run_history_days(),
      silence_key: silence_key(),
      now: Clock.now(),
      page_title: instance.name || instance.external_id
    )
  end

  defp reader(id) do
    &Scheduling.list_runs!(id, query: &1, load: [power_actions: :requested_by])
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app page={:instances} flash={@flash} current_user={@current_user}>
      <.link navigate={~p"/"} class="link">All instances</.link>
      <.dry_run_note />

      <.schedules_modal
        :if={@schedule}
        instance={@instance}
        schedule={@schedule}
        said={@said}
        address={&address(@instance, &1)}
        current_user={@current_user}
        now={@now}
        timezone={@timezone}
      />

      <section :if={controls?(@instance)} id="manage" class="max-w-4xl">
        <.live_component
          module={CloudSchedulerWeb.ManageComponent}
          id={@instance.id}
          instance={@instance}
          silence_key={@silence_key}
          current_user={@current_user}
          now={@now}
          timezone={@timezone}
          level={1}
          schedule_address={&address(@instance, &1)}
        />
      </section>

      <section :if={!controls?(@instance)} class="space-y-4">
        <div
          data-instance={@instance.external_id}
          aria-disabled={!@instance.controllable && "true"}
          class={["space-y-4", !@instance.controllable && "opacity-40"]}
        >
          <div class="flex items-center gap-3">
            <h1 class="text-2xl font-bold wrap-anywhere">
              {@instance.name || @instance.external_id}
            </h1>
            <.silenced instance={@instance} silence_key={@silence_key} />
          </div>
          <.state instance={@instance} />
          <p><.unmanaged instance={@instance} tag_key={@tag_key} /></p>
          <p :if={@instance.account.status != :on}>
            Its account {if @instance.account.status == :removed,
              do: "has been removed",
              else: "is switched off"}, so the scheduler does nothing here.
          </p>
        </div>
        <h2 class="text-lg font-bold">Schedules</h2>
        <p>{schedules_words(@instance, @now, @timezone)}</p>
        <.schedules_button
          :if={@instance.schedules != []}
          instance={@instance}
          address={&address(@instance, &1)}
        />
      </section>

      <section class="space-y-2 pt-4">
        <h2 class="text-lg font-bold">Tags</h2>
        <p>{@instance.external_id} in {@instance.region}</p>
        <dl class="grid grid-cols-[max-content_1fr] gap-x-6 gap-y-1">
          <%= for {key, value} <- Enum.sort(@instance.tags) do %>
            <dt class="text-base-content/70">{key}</dt>
            <dd class="break-all">{value}</dd>
          <% end %>
        </dl>
      </section>

      <section class="space-y-2 pt-4">
        <h2 class="text-lg font-bold">History</h2>
        <p id="history-kept" class="text-base-content/70">
          A run is deleted {days_words(@days)} after it ends.
        </p>
        <p :if={@runs.items == []}>Nothing yet.</p>
        <ol id="history" class="space-y-3">
          <li :for={run <- @runs.items} data-run={run.id} class="border-l-2 border-base-300 pl-4">
            <p class="font-bold">
              {origin(run.origin)}: {phrase(run.started_at, assigns)}
            </p>
            <button
              :if={earlier(run) > 0}
              id={"whole-#{run.id}"}
              type="button"
              phx-click="whole"
              phx-value-run={run.id}
              aria-expanded={to_string(run.id in @whole)}
              aria-controls={"actions-#{run.id}"}
              class="btn btn-plain my-2"
            >
              {whole_words(run, run.id in @whole)}
            </button>
            <ul id={"actions-#{run.id}"} class="text-base-content/80">
              <li :for={action <- shown(run, run.id in @whole)}>
                {what(action)} {action.new_stop_at && phrase(action.new_stop_at, assigns)} by {who(
                  action
                )}, {phrase(
                  action.requested_at,
                  assigns
                )}{outcome(action)}
              </li>
            </ul>
            <p :if={run.ended_at}>
              {ending(run.end_reason)}: {phrase(run.ended_at, assigns)}
            </p>
          </li>
        </ol>
        <button
          :if={@runs.more?}
          id="show-older"
          type="button"
          phx-click="older"
          class="btn btn-plain"
        >
          Show older runs
        </button>
      </section>
    </Layouts.app>
    """
  end

  defp days_words(1), do: "1 day"
  defp days_words(n), do: "#{n} days"

  defp earlier(run), do: length(run.power_actions) - @changes

  defp shown(run, true), do: run.power_actions
  defp shown(run, false), do: Enum.take(run.power_actions, -@changes)

  defp whole_words(_run, true), do: "Show only the latest #{@changes} changes"

  defp whole_words(run, false) do
    case earlier(run) do
      1 -> "Show 1 earlier change"
      n -> "Show #{n} earlier changes"
    end
  end

  defp phrase(at, assigns), do: Times.phrase(at, assigns.now, assigns.timezone)

  defp origin(:one_off), do: "Started by a user"
  defp origin(:external), do: "Started outside the app"
  defp origin(:cron), do: "Started by a schedule"

  defp ending(:scheduled_stop), do: "Stopped on time"
  defp ending(:user_stop), do: "Stopped by a user"
  defp ending(:external_stop), do: "Stopped outside the app"
  defp ending(:unmanaged), do: "Taken off the scheduler"
  defp ending(:account_off), do: "The account was switched off or removed"
  defp ending(:gone), do: "The instance no longer exists"
  defp ending(:start_failed), do: "Didn't start"
  defp ending(:dry_run), do: "Dry run, so nothing was sent"

  defp what(%{action: :start}), do: "Start"
  defp what(%{action: :stop}), do: "Stop"
  defp what(%{new_stop_mode: :indefinite}), do: "Kept on"
  defp what(%{action: :adjust}), do: "Stop moved to"

  defp who(%{requested_by: %{email: email}}), do: email
  defp who(_action), do: "the scheduler"

  defp outcome(%{status: :failed, error: error}), do: ". Failed: #{error}"
  defp outcome(%{status: status}) when status in [:pending, :sent], do: ". Not confirmed yet"
  defp outcome(_action), do: ""
end
