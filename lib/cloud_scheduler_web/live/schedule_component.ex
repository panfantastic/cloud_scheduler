defmodule CloudSchedulerWeb.ScheduleComponent do
  @moduledoc """
  Adds or edits one schedule, in the modal that shows them all. SPEC.md,
  section 8.

  Both kinds of schedule are always in view. The weekdays with their time and the
  cron line are two views of one thing, and `cron` is the one that counts.
  """
  use CloudSchedulerWeb, :live_component

  import CloudSchedulerWeb.Help
  import CloudSchedulerWeb.InstanceComponents
  import CloudSchedulerWeb.ZoneField

  alias CloudScheduler.{Clock, Scheduling, Settings}
  alias CloudScheduler.Scheduling.{Cron, Occurrence, RegionZone}
  alias CloudSchedulerWeb.{Times, Zones}

  @removed "Someone has removed this schedule. Press Cancel to go back."
  @changed "Someone else has changed this schedule. Press Cancel to see it as it is now."

  # A year is the most that a schedule can have.
  @longest 366 * 24 * 60

  @impl true
  def mount(socket), do: {:ok, assign(socket, message: nil, done?: false, form: nil, asking: nil)}

  # What someone is typing stays, whatever happens meanwhile.
  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)
    {:ok, if(socket.assigns.form, do: socket, else: open(socket))}
  end

  defp open(%{assigns: %{schedule_id: "new"}} = socket),
    do: assign(socket, schedule: nil, saved: nil, form: blank(socket.assigns))

  defp open(%{assigns: %{schedule_id: id, instance: instance} = assigns} = socket) do
    case Scheduling.get_schedule(id, load: :description) do
      {:ok, schedule} when schedule.instance_id == instance.id ->
        form = filled(schedule, blank(assigns))
        assign(socket, schedule: schedule, saved: wanted(form), form: form)

      _gone ->
        assign(socket,
          schedule: nil,
          saved: nil,
          form: blank(assigns),
          message: @removed,
          done?: true
        )
    end
  end

  # The local time where the instance is.
  defp suggested(%{region: region}) do
    case RegionZone.fetch(region) do
      {:ok, zone} ->
        {zone, "#{zone} is suggested because this instance is in #{region}."}

      :error ->
        zone = Settings.default_timezone()
        {zone, "The app doesn't know the local time in #{region}. Check that #{zone} is right."}
    end
  end

  defp blank(%{now: now, instance: instance}) do
    {zone, why} = suggested(instance)
    tomorrow = now |> DateTime.shift_zone!(zone) |> DateTime.to_date() |> Date.add(1)

    %{
      kind: "once",
      date: Date.to_iso8601(tomorrow),
      time: "09:00",
      days: ~w(Mon Tue Wed Thu Fri),
      day_time: "09:00",
      cron: "0 9 * * 1-5",
      minutes: Settings.default_run_minutes(),
      timezone: zone,
      why: why,
      exact: nil
    }
  end

  defp filled(schedule, blank) do
    form = %{blank | minutes: schedule.run_minutes, timezone: schedule.timezone}

    if schedule.cron do
      from_cron(%{form | kind: "repeating"}, schedule.cron)
    else
      {date, time} = Times.to_fields(schedule.start_at, schedule.timezone)
      # The fields can't show seconds, or which of two equal times it is.
      %{
        form
        | date: date,
          time: time,
          exact: {date, Times.read_time(time), form.timezone, schedule.start_at}
      }
    end
  end

  @impl true
  def handle_event("change", %{"_target" => [field | _]} = params, socket) do
    form = socket.assigns.form

    form =
      case field do
        "kind" -> %{form | kind: if(params["kind"] == "once", do: "once", else: "repeating")}
        "date" -> %{form | kind: "once", date: text(params["date"])}
        "time" -> %{form | kind: "once", time: text(params["time"])}
        "days" -> from_days(%{form | days: List.wrap(params["days"])})
        "day_time" -> from_days(%{form | day_time: text(params["day_time"])})
        "cron" -> from_cron(%{form | kind: "repeating"}, text(params["cron"]))
        "timezone" -> %{form | timezone: zone(params["timezone"], form)}
        _other -> form
      end

    {:noreply, edit(socket, form)}
  end

  # After a lost connection the browser sends everything that it still shows.
  def handle_event("recover", params, socket) do
    form = socket.assigns.form

    minutes =
      case Integer.parse(text(params["minutes"])) do
        {minutes, ""} when minutes in 1..@longest -> minutes
        _other -> form.minutes
      end

    form = %{
      form
      | kind: if(params["kind"] == "repeating", do: "repeating", else: "once"),
        date: text(params["date"]),
        time: text(params["time"]),
        days: Enum.filter(Cron.days(), &(&1 in List.wrap(params["days"]))),
        day_time: text(params["day_time"]),
        cron: text(params["cron"]),
        minutes: minutes,
        timezone: zone(params["timezone"], form)
    }

    {:noreply, edit(socket, form)}
  end

  def handle_event("fewer_hours", _params, socket) do
    %{minutes: minutes} = form = socket.assigns.form
    # To the half hour below, which leaves a shorter length as it is.
    fewer = if minutes > 30, do: div(minutes - 1, 30) * 30, else: minutes
    {:noreply, edit(socket, %{form | minutes: fewer})}
  end

  def handle_event("more_hours", _params, socket) do
    %{minutes: minutes} = form = socket.assigns.form
    {:noreply, edit(socket, %{form | minutes: min((div(minutes, 30) + 1) * 30, @longest)})}
  end

  # A second click on the button must not add a second schedule.
  def handle_event(_command, _params, %{assigns: %{done?: true}} = socket), do: {:noreply, socket}

  # A question takes the place of the editor, which keeps what was typed.
  def handle_event("ask_remove", _params, socket),
    do: {:noreply, assign(socket, :asking, :remove)}

  def handle_event("back", _params, socket), do: {:noreply, assign(socket, :asking, nil)}

  def handle_event("save", params, socket) do
    socket = assign(socket, :asking, nil)

    with {:ok, attrs} <- attrs(socket.assigns.form, Clock.now()) do
      if must_ask?(socket.assigns, params),
        do: {:noreply, assign(socket, :asking, :save)},
        else: {:noreply, save(socket, Map.merge(attrs, override(params)))}
    else
      {:error, message} -> {:noreply, assign(socket, :message, message)}
    end
  end

  # Someone else can have removed it a moment ago, and then there is nothing to do.
  def handle_event("remove", params, %{assigns: %{schedule: schedule} = assigns} = socket) do
    with {:ok, schedule} <- Scheduling.get_schedule(schedule.id),
         {:error, error} <-
           Scheduling.delete_schedule(schedule, override(params), actor: assigns.current_user) do
      {:noreply, assign(socket, asking: nil, message: explain(error, assigns))}
    else
      _gone -> {:noreply, go_back(socket, "Removed.")}
    end
  end

  defp must_ask?(%{instance: instance, current_user: user}, params),
    do: match?({:admin, _}, lock(instance, user)) and params["override"] != true

  # Only after a question that says who has locked it.
  defp override(params), do: %{override_lock: params["override"] == true}

  defp save(%{assigns: assigns} = socket, attrs) do
    case store(assigns, attrs) do
      {:ok, _} -> go_back(socket, if(assigns.schedule, do: "Saved.", else: "Added."))
      {:error, error} -> assign(socket, :message, explain(error, assigns))
    end
  end

  # The page hears it after it has changed its address.
  defp go_back(socket, said) do
    send(self(), {:schedule, said})
    socket |> assign(:done?, true) |> push_patch(to: socket.assigns.list)
  end

  # Once it has been removed, that stays the message.
  defp edit(%{assigns: %{done?: true}} = socket, form), do: assign(socket, :form, form)
  defp edit(socket, form), do: assign(socket, form: form, message: nil)

  defp text(value) when is_binary(value), do: value
  defp text(_value), do: ""

  defp zone(zone, form) do
    if is_binary(zone) and match?({:ok, _}, DateTime.now(zone)), do: zone, else: form.timezone
  end

  # The hidden empty value that says "no days" comes along too.
  defp from_days(form) do
    days = Enum.filter(Cron.days(), &(&1 in form.days))

    cron =
      case Times.read_time(form.day_time) do
        {:ok, time} when days != [] -> Cron.line(days, time)
        # Half typed: the line stays, so that it doesn't flicker. It isn't saved.
        :error when days != [] and form.day_time != "" -> form.cron
        _missing -> ""
      end

    %{form | kind: "repeating", days: days, cron: cron}
  end

  # A half-typed line leaves the weekdays as they are, so that they don't flicker.
  defp from_cron(form, line) do
    form = %{form | cron: line}

    with {:ok, cron} <- Cron.parse(line) do
      case Cron.weekly(cron) do
        {days, time} -> %{form | days: days, day_time: Calendar.strftime(time, "%H:%M")}
        nil -> %{form | days: [], day_time: ""}
      end
    else
      _half_typed -> form
    end
  end

  # What would be saved, or why nothing can be.
  defp attrs(%{kind: "once"} = form, now) do
    with {:ok, start_at} <- start_at(form) do
      cond do
        not DateTime.after?(start_at, now) ->
          {:error, "That time has passed. Choose a later time."}

        DateTime.after?(start_at, DateTime.shift(now, year: 100)) ->
          {:error, "That day is too far away. Choose one within a year."}

        true ->
          {:ok, Map.put(shared(form), :start_at, start_at)}
      end
    else
      :error when form.date == "" or form.time == "" ->
        {:error, "Choose a day and a start time."}

      :error ->
        wrong_time? = Times.read_time(form.time) == :error

        {:error,
         if(wrong_time?,
           do: Times.not_a_time(),
           else: "That day is too far away. Choose one within a year."
         )}
    end
  end

  defp attrs(%{kind: "repeating"} = form, _now) do
    cond do
      form.day_time != "" and Times.read_time(form.day_time) == :error ->
        {:error, Times.not_a_time()}

      form.cron != "" ->
        with {:error, message} <- Cron.parse(form.cron) do
          {:error, "The cron line #{message}."}
        else
          {:ok, cron} -> {:ok, Map.put(shared(form), :cron, cron.text)}
        end

      form.days == [] ->
        {:error, "Choose at least one day, or type a cron line."}

      form.day_time == "" ->
        {:error, "Choose a start time."}

      true ->
        {:error, "Type a cron line, or press a day."}
    end
  end

  # What counts for its kind, to tell whether anything has changed.
  defp wanted(%{kind: "once"} = form),
    do: {"once", form.date, Times.read_time(form.time), form.minutes, form.timezone}

  defp wanted(form), do: {form.kind, String.trim(form.cron), form.minutes, form.timezone}

  defp start_at(%{date: date, time: time, timezone: zone} = form) do
    typed = Times.read_time(time)

    case form.exact do
      {^date, ^typed, ^zone, start_at} -> {:ok, start_at}
      _changed -> Times.from_fields(date, time, zone)
    end
  end

  defp shared(form), do: %{run_minutes: form.minutes, timezone: form.timezone}

  defp store(%{schedule: nil} = assigns, attrs) do
    attrs
    |> Map.put(:instance_id, assigns.instance.id)
    |> Scheduling.create_schedule(actor: assigns.current_user)
  end

  defp store(%{schedule: schedule, current_user: user}, attrs),
    do: Scheduling.update_schedule(schedule, attrs, actor: user)

  defp explain(error, %{schedule: schedule}) do
    cond do
      schedule != nil and match?({:error, _}, Scheduling.get_schedule(schedule.id)) ->
        @removed

      Enum.any?(List.wrap(error.errors), &is_struct(&1, Ash.Error.Changes.StaleRecord)) ->
        @changed

      match?(%{errors: [%{message: message} | _]} when is_binary(message), error) ->
        hd(error.errors).message

      true ->
        Exception.message(error)
    end
  end

  # Two lines: what it does, and what comes next.
  defp sentences(%{lock: {:shut, holder}}),
    do: {:wrong, "#{holder.email} has locked this instance, so you can't change its schedules."}

  defp sentences(%{message: message}) when message != nil, do: {:error, message}

  defp sentences(%{form: form, now: now, timezone: viewer}) do
    case attrs(form, now) do
      {:error, message} ->
        {:wrong, message}

      {:ok, %{start_at: start_at} = attrs} ->
        schedule = Map.put(attrs, :cron, nil)
        day = Times.day(start_at, now, form.timezone)
        {:ok, "It will run once: #{day}, #{Occurrence.span(schedule)}.", "It will not repeat."}

      {:ok, %{cron: line} = attrs} ->
        cron = Cron.parse!(line)
        next = Times.phrase(Occurrence.next(attrs, now), now, viewer)

        {:ok, "It will #{repeats(cron, attrs)}.",
         "Next start: #{next}#{zone_note(form, viewer)}."}
    end
  end

  defp repeats(cron, %{run_minutes: minutes}) do
    if Cron.weekly(cron),
      do: "run #{cron |> Cron.describe(minutes) |> within_sentence()}",
      else: "start at the cron times, for #{Times.length_words(minutes)}"
  end

  # The other times are in the schedule's zone, and this one is in the viewer's.
  defp zone_note(%{timezone: zone}, zone), do: ""
  defp zone_note(_form, viewer), do: " (#{viewer} time)"

  # With the one it was saved with, whatever is chosen now.
  defp zones(%{timezone: zone}, schedule) do
    saved = if schedule, do: [schedule.timezone], else: []
    Enum.uniq([zone | saved] ++ ["Etc/UTC" | Zones.all()])
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :lock, lock(assigns.instance, assigns.current_user))

    assigns =
      assign(assigns,
        shut?: match?({:shut, _}, assigns.lock),
        name: assigns.instance.name || assigns.instance.external_id,
        sentences: sentences(assigns),
        unchanged?: wanted(assigns.form) == assigns.saved,
        wrong?: match?({:error, _}, attrs(assigns.form, assigns.now)),
        new?: assigns.schedule_id == "new"
      )

    ~H"""
    <div data-schedule-editor>
      <.question
        :if={@asking}
        asking={@asking}
        name={@name}
        lock={@lock}
        description={@schedule && @schedule.description}
        target={@myself}
      />
      <%!-- Behind a question it stays in the page, so that what was typed can't get lost. --%>
      <div class={@asking && "hidden"}>
        <div class="flex items-center gap-3">
          <h2
            :if={!@asking}
            id="editor-heading"
            tabindex="-1"
            autofocus
            phx-mounted={JS.focus()}
            class="text-2xl font-bold outline-none"
          >
            {if @new?, do: "Add a schedule", else: "Edit schedule"}
          </h2>
          <.help id="help-schedule" about="schedules" title="A repeating schedule" guide={:schedule}>
            <:step>Choose the days.</:step>
            <:step>Choose the start time.</:step>
            <:step>Choose how long it stays on.</:step>
            <p class="mt-3">The cron line is filled in for you, so you can ignore it.</p>
          </.help>
        </div>
        <p class="mt-1 mb-4 wrap-anywhere">For {@name}</p>

        <form
          id="schedule-form"
          phx-change="change"
          phx-target={@myself}
          phx-auto-recover="recover"
          class="grid gap-x-6 gap-y-4 lg:grid-cols-[minmax(0,1fr)_20rem]"
        >
          <input type="hidden" name="minutes" value={@form.minutes} />
          <%!-- Enter presses the first submit button, so this makes it do nothing. --%>
          <button type="submit" disabled hidden></button>
          <fieldset class="min-w-0 space-y-2">
            <legend class="text-lg font-bold mb-3">When does it start?</legend>

            <.kind value="once" picked={@form.kind} title="Once">
              <div class="flex flex-wrap gap-x-4 gap-y-2">
                <.labelled for="once-date" label="Day">
                  <input
                    id="once-date"
                    type="date"
                    name="date"
                    value={@form.date}
                    class="input w-42"
                  />
                </.labelled>
                <.labelled for="once-time" label="Start time">
                  <.time_field id="once-time" name="time" value={@form.time} />
                </.labelled>
              </div>
            </.kind>

            <.kind value="repeating" picked={@form.kind} title="Repeating">
              <div role="group" aria-label="Days" class="flex flex-wrap gap-1 mb-2">
                <input type="hidden" name="days[]" value="" />
                <label :for={day <- Cron.days()} class="day btn btn-plain px-0 w-12">
                  <input type="checkbox" name="days[]" value={day} checked={day in @form.days} />
                  {day}
                </label>
              </div>
              <div class="flex flex-wrap gap-x-4 gap-y-2">
                <.labelled for="day-time" label="Start time">
                  <.time_field id="day-time" name="day_time" value={@form.day_time} />
                </.labelled>
                <.labelled for="cron" label="Or type a cron line">
                  <:help><.cron_help /></:help>
                  <input
                    id="cron"
                    type="text"
                    name="cron"
                    value={@form.cron}
                    phx-debounce="300"
                    autocomplete="off"
                    spellcheck="false"
                    class="input w-48 font-mono"
                  />
                </.labelled>
              </div>
            </.kind>
          </fieldset>

          <div class="space-y-4">
            <div role="group" aria-labelledby="length-label">
              <p id="length-label" class="mb-1">How long it stays on</p>
              <div class="flex items-center gap-2">
                <.length_stepper id="length" minutes={@form.minutes} target={@myself} />
              </div>
            </div>
            <div>
              <.labelled for="timezone" label="Time zone">
                <.zone_field
                  id="timezone"
                  name="timezone"
                  value={@form.timezone}
                  zones={zones(@form, @schedule)}
                  aria-describedby={@new? && "timezone-why"}
                  class="max-w-68"
                />
              </.labelled>
              <p :if={@new?} id="timezone-why" class="mt-2 wrap-anywhere">{@form.why}</p>
            </div>
            <div
              id="schedule-sentence"
              role={if match?({:error, _}, @sentences), do: "alert"}
              aria-live="polite"
              class="h-30 overflow-y-auto wrap-anywhere"
            >
              <%= case @sentences do %>
                <% {:ok, what, next} -> %>
                  <p class="font-bold">{what}</p>
                  <p>{next}</p>
                <% {kind, message} -> %>
                  <p class={["font-bold", kind == :error && "text-error"]}>{message}</p>
              <% end %>
            </div>
          </div>
        </form>

        <p
          :if={@schedule}
          id="schedule-unsaved"
          aria-live="polite"
          class="min-h-7 mt-4 -mb-2 font-bold"
        >
          {if @unchanged? and !@wrong? and !@shut?, do: "No changes to save."}
        </p>
        <div class="flex flex-wrap gap-3 mt-4">
          <button
            id="save-schedule"
            type="button"
            phx-click="save"
            phx-target={@myself}
            disabled={@shut? or @done? or @unchanged? or @wrong?}
            class="btn btn-primary settle w-52"
          >
            {if @new?, do: "Add schedule", else: "Save schedule"}
          </button>
          <.link id="cancel-schedule" data-cancel patch={@back} class="btn btn-plain">Cancel</.link>
          <div :if={@schedule} class="ml-auto">
            <.trash_button
              id="remove-schedule"
              label="Remove schedule"
              phx-click="ask_remove"
              phx-target={@myself}
              disabled={@shut?}
            />
          </div>
        </div>
      </div>
    </div>
    """
  end

  attr :asking, :atom, required: true
  attr :name, :string, required: true
  attr :lock, :any, required: true
  attr :description, :string, required: true
  attr :target, :any, required: true

  defp question(assigns) do
    ~H"""
    <h2
      id={"ask-#{@asking}-heading"}
      tabindex="-1"
      phx-mounted={JS.focus()}
      class="text-2xl font-bold outline-none wrap-anywhere"
    >
      {if @asking == :remove, do: "Remove this schedule?", else: "Change #{@name} anyway?"}
    </h2>
    <p class="mt-3 wrap-anywhere">
      {lock_warning(@lock)}
      <%= if @asking == :remove do %>
        {@description}. The instance keeps running if it is on now.
      <% else %>
        Its schedules can start it and move its stop time.
      <% end %>
    </p>
    <div class="flex flex-wrap gap-3 mt-5">
      <button
        id="answer-yes"
        type="button"
        phx-click={
          JS.push(to_string(@asking),
            value: %{override: match?({:admin, _}, @lock)},
            target: @target
          )
        }
        class={["btn settle", if(@asking == :remove, do: "btn-error", else: "btn-primary")]}
      >
        {if @asking == :remove, do: "Remove schedule", else: "Save schedule"}
      </button>
      <button
        type="button"
        data-cancel
        phx-click="back"
        phx-target={@target}
        class="btn btn-plain settle"
      >
        Cancel
      </button>
    </div>
    """
  end

  attr :value, :string, required: true
  attr :picked, :string, required: true
  attr :title, :string, required: true
  slot :inner_block, required: true

  defp kind(assigns) do
    ~H"""
    <div
      data-picked={@value == @picked}
      class={[
        "relative px-3 py-3 rounded-lg border-2",
        if(@value == @picked, do: "border-primary bg-primary/12", else: "border-base-content/50")
      ]}
    >
      <label class="flex items-center gap-3 cursor-pointer after:absolute after:inset-0">
        <input
          id={"kind-#{@value}"}
          type="radio"
          name="kind"
          value={@value}
          checked={@value == @picked}
          class="radio radio-primary relative z-10"
        /> {@title}
      </label>
      <div class="relative z-10 w-fit mt-2 sm:pl-9">{render_slot(@inner_block)}</div>
    </div>
    """
  end

  attr :for, :string, required: true
  attr :label, :string, required: true
  slot :help
  slot :inner_block, required: true

  defp labelled(assigns) do
    ~H"""
    <div>
      <div class="flex items-center gap-2 min-h-7 mb-1">
        <label for={@for}>{@label}</label>
        {render_slot(@help)}
      </div>
      {render_slot(@inner_block)}
    </div>
    """
  end
end
