defmodule CloudSchedulerWeb.InstanceLive do
  @moduledoc "One instance: its run, its tags and what has been done to it."
  use CloudSchedulerWeb, :live_view

  import CloudSchedulerWeb.InstanceComponents
  import CloudSchedulerWeb.SchedulesModal

  alias CloudScheduler.{Clock, Inventory, Scheduling, Settings}
  alias CloudSchedulerWeb.{Times, Viewer}

  @history 50

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    if connected?(socket) do
      Inventory.subscribe()
      Viewer.every_minute()
    end

    {:ok, socket |> assign(id: id, tag_key: Settings.managed_tag_key()) |> load()}
  end

  @impl true
  def handle_params(params, _uri, socket),
    do: {:noreply, assign(socket, schedule: Viewer.id(params["schedule"]), said: nil)}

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

    runs =
      Scheduling.list_runs!(instance.id,
        query: [limit: @history],
        load: [:last_touched_by, power_actions: :requested_by]
      )

    assign(socket,
      instance: instance,
      runs: runs,
      now: Clock.now(),
      page_title: instance.name || instance.external_id
    )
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
          <h1 class="text-2xl font-bold">{@instance.name || @instance.external_id}</h1>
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
        <p :if={@runs == []} class="text-base-content/70">Nothing yet.</p>
        <ol id="history" class="space-y-3">
          <li :for={run <- @runs} data-run={run.id} class="border-l-2 border-base-300 pl-4">
            <p class="font-bold">
              {origin(run.origin)}: {phrase(run.started_at, assigns)}
            </p>
            <ul class="text-base-content/80">
              <li :for={action <- run.power_actions}>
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
        <p :if={length(@runs) == history()} class="text-base-content/70">
          Only the latest {history()} runs are shown.
        </p>
      </section>
    </Layouts.app>
    """
  end

  defp history, do: @history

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
