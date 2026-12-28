defmodule CloudSchedulerWeb.InstanceComponents do
  @moduledoc "What the instance list and the page of one instance both show."
  use CloudSchedulerWeb, :html

  alias CloudScheduler.Scheduling.Commands
  alias CloudScheduler.Settings
  alias CloudSchedulerWeb.Times

  @doc "What the list and the controls need to know about an instance."
  def details do
    [
      account: [:region_statuses],
      open_run: [:power_actions],
      schedules: [:description, :next_start_at, :under_way_until, :last_edited_by_email]
    ]
  end

  @doc "A reminder that nothing is really started or stopped, while that is so."
  def dry_run_note(assigns) do
    ~H"""
    <p :if={!Settings.power_actions_live?()} id="dry-run" class="alert alert-info">
      Dry run: starts and stops are only written to the log. Nothing is sent to AWS.
    </p>
    """
  end

  attr :instance, :map, required: true
  attr :mark?, :boolean, default: true, doc: "whether to say here that AWS can't be read"

  def state(assigns) do
    assigns = assign(assigns, :state, shown_state(assigns.instance))

    ~H"""
    <span data-role="state" class="flex items-center gap-2">
      <span class={[
        "size-3 shrink-0 rounded-full",
        case @state do
          :running -> "bg-success"
          state when state in [:pending, :stopping, :shutting_down] -> "bg-warning"
          _ -> "border-2 border-base-content/70"
        end
      ]} />
      {state_word(@state)}
      <span
        :if={@instance.power_error}
        data-role="power-error"
        role="img"
        aria-label={@instance.power_error}
        title={@instance.power_error}
        class="text-error"
      >
        <.icon name="hero-exclamation-circle" class="size-5" />
      </span>
      <.unreachable :if={@mark? and unreachable?(@instance)} />
    </span>
    """
  end

  def unreachable(assigns) do
    ~H"""
    <span
      data-role="unreachable"
      role="img"
      aria-label="Can't reach AWS, state is out of date, contact support"
      title="Can't reach AWS, state is out of date, contact support"
      class="text-amber-700 dark:text-amber-300"
    >
      <.icon name="hero-exclamation-triangle" class="size-5" />
    </span>
    """
  end

  @doc "Whether the last try to read the instance's region failed."
  def unreachable?(%{account: account, region: region}),
    do:
      account.status == :on and
        Enum.any?(account.region_statuses, &(&1.region == region and &1.last_error != nil))

  # AWS can accept a start or stop and still report the old state for a while.
  defp shown_state(%{open_run: run, observed_state: observed}) do
    cond do
      observed == :stopped and run != nil and run.status == :starting and accepted?(run, :start) ->
        :pending

      observed == :running and run != nil and run.status == :stopping and accepted?(run, :stop) ->
        :stopping

      true ->
        observed
    end
  end

  defp accepted?(run, action),
    do: Enum.any?(run.power_actions, &(&1.action == action and &1.status == :sent and !&1.error))

  defp state_word(:pending), do: "Starting"

  defp state_word(state),
    do: state |> to_string() |> String.replace("_", " ") |> String.capitalize()

  @doc "When the open run stops, or that the last start failed. Nothing otherwise."
  attr :instance, :map, required: true
  attr :now, DateTime, required: true
  attr :timezone, :string, required: true

  def stop(assigns) do
    ~H"""
    <%= case @instance.open_run do %>
      <% nil -> %>
        <span :if={@instance.power_error} class="text-error">Start failed</span>
      <% run -> %>
        <span data-role="stop">
          <%= cond do %>
            <% run.status == :stopping and not accepted?(run, :stop) -> %>
              Stop is due
            <% run.status == :stopping -> %>
              Stop sent
            <% run.status == :stop_failed -> %>
              <span class="text-error">Stop failed</span>
            <% run.stop_mode == :indefinite -> %>
              <.no_stop_time />
            <% not DateTime.after?(run.stop_at, @now) -> %>
              Stop is due
            <% true -> %>
              Stops {Times.phrase(run.stop_at, @now, @timezone)}
          <% end %>
        </span>
    <% end %>
    """
  end

  def no_stop_time(assigns) do
    ~H|<span class="text-xl leading-none">∞</span> No stop time|
  end

  @doc "Whether the instance gets any controls."
  def controls?(instance), do: Commands.can_control(instance) == :ok

  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :value, :string, required: true
  attr :rest, :global

  @doc "Not the browser's own time field, which shows AM and PM in some languages."
  def time_field(assigns) do
    ~H"""
    <input
      id={@id}
      type="text"
      name={@name}
      value={@value}
      phx-debounce="300"
      autocomplete="off"
      spellcheck="false"
      class="input w-34"
      {@rest}
    />
    """
  end

  attr :minutes, :integer, required: true
  attr :target, :any, required: true
  attr :unit, :string, default: "hours"

  @doc "A length with a button on each side, which send `fewer_hours` and `more_hours`."
  def length_stepper(assigns) do
    ~H"""
    <button
      id="fewer-hours"
      type="button"
      phx-click="fewer_hours"
      phx-target={@target}
      aria-label={"Fewer #{@unit}"}
      class="btn btn-plain btn-square text-xl"
    >
      −
    </button>
    <span aria-live="polite" class="w-24 text-center font-bold">
      {Times.length_words(@minutes)}
    </span>
    <button
      id="more-hours"
      type="button"
      phx-click="more_hours"
      phx-target={@target}
      aria-label={"More #{@unit}"}
      class="btn btn-plain btn-square text-xl"
    >
      +
    </button>
    """
  end

  @doc "When any of its schedules next starts the instance, or nil."
  def next_start(instance) do
    instance.schedules
    |> Enum.map(& &1.next_start_at)
    |> Enum.reject(&is_nil/1)
    |> Enum.min(DateTime, fn -> nil end)
  end

  @doc "The instance's schedules, on one line."
  attr :instance, :map, required: true
  attr :now, DateTime, required: true
  attr :timezone, :string, required: true

  def schedule_line(assigns) do
    ~H"""
    <%= case @instance.schedules do %>
      <% [] -> %>
        No schedule
      <% [%{cron: nil} = schedule] -> %>
        <span data-role="schedule">
          Scheduled once: {Times.phrase(schedule.start_at, @now, @timezone)}
        </span>
      <% [schedule] -> %>
        <span data-role="schedule">Scheduled: {within_sentence(schedule.description)}{zone_words(
          schedule,
          @timezone
        )}</span>
      <% several -> %>
        <span data-role="schedule">{length(several)} schedules{next_words(assigns)}</span>
    <% end %>
    """
  end

  defp next_words(assigns) do
    if next = next_start(assigns.instance),
      do: ", next #{Times.phrase(next, assigns.now, assigns.timezone)}"
  end

  # Schedules are in their own time zone, and everything else is in the viewer's.
  defp zone_words(%{timezone: zone}, zone), do: nil
  defp zone_words(%{timezone: zone}, _viewer), do: ", #{zone} time"

  @doc "A description inside a sentence. Names of days keep their capital."
  def within_sentence(<<first::binary-size(1), rest::binary>> = text) do
    if String.starts_with?(text, ["Every", "Week", "At "]),
      do: String.downcase(first) <> rest,
      else: text
  end

  # One that is on now, and starts no more, comes first.
  defp soonest_first(schedules) do
    {coming, on_now} = Enum.split_with(schedules, & &1.next_start_at)
    on_now ++ Enum.sort_by(coming, & &1.next_start_at, DateTime)
  end

  @doc "All there is to know about the instance's schedules, with links to change them."
  attr :instance, :map, required: true
  attr :now, DateTime, required: true
  attr :timezone, :string, required: true
  attr :level, :integer, required: true

  attr :address, :any,
    required: true,
    doc: "gives the address that shows the editor, for a schedule's ID or \"new\""

  def schedule_details(assigns) do
    ~H"""
    <section id="schedules" class="space-y-3">
      <.dynamic_tag tag_name={"h#{@level}"} class="text-lg font-bold">Schedules</.dynamic_tag>
      <p :if={@instance.schedules == []}>It starts only when someone starts it.</p>
      <p :if={@instance.schedules != [] and not controls?(@instance)}>
        This doesn't start anything now, because the scheduler can't start this instance.
      </p>
      <div :for={schedule <- soonest_first(@instance.schedules)} data-schedule={schedule.id}>
        <div class="flex items-center justify-between">
          <.dynamic_tag tag_name={"h#{@level + 1}"} class="font-bold">
            {if schedule.cron, do: "Repeating", else: "Once"}
          </.dynamic_tag>
          <.link
            id={"edit-schedule-#{schedule.id}"}
            patch={@address.(schedule.id)}
            class="btn btn-plain"
          >
            Edit <span class="sr-only">schedule: {schedule.description}</span>
          </.link>
        </div>
        <dl class="grid grid-cols-[7rem_1fr] gap-x-4 gap-y-1">
          <dt class="text-base-content/70">Runs</dt>
          <dd>{schedule.description}</dd>
          <%= if schedule.cron do %>
            <dt class="text-base-content/70">Next start</dt>
            <dd>
              {if schedule.next_start_at,
                do: Times.capitalize(Times.phrase(schedule.next_start_at, @now, @timezone)),
                else: "Never"}
            </dd>
          <% end %>
          <dt class="text-base-content/70">Time zone</dt>
          <dd>{schedule.timezone}</dd>
          <%= if schedule.cron do %>
            <dt class="text-base-content/70">Cron</dt>
            <dd class="font-mono">{schedule.cron}</dd>
          <% end %>
          <%= if schedule.last_edited_by_email do %>
            <dt class="text-base-content/70">Changed by</dt>
            <dd class="wrap-anywhere">{schedule.last_edited_by_email}</dd>
          <% end %>
        </dl>
      </div>
      <.link
        :if={controls?(@instance)}
        id="add-schedule"
        patch={@address.("new")}
        class="btn btn-plain"
      >
        Add a schedule
      </.link>
    </section>
    """
  end

  attr :instance, :map, required: true
  attr :tag_key, :string, required: true

  def unmanaged(assigns) do
    ~H"""
    <span :if={!@instance.managed} data-role="unmanaged">
      Not managed: {unmanaged_reason(@instance.tags[@tag_key], @tag_key)}
    </span>
    """
  end

  defp unmanaged_reason(nil, _key), do: "no tag"
  defp unmanaged_reason("", key), do: "#{key} is empty"
  defp unmanaged_reason(value, key), do: "#{key} is #{value}"
end
