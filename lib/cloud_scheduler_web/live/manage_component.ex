defmodule CloudSchedulerWeb.ManageComponent do
  @moduledoc """
  Everything a user can do to one instance: the same in the side panel and on the
  instance's page. SPEC.md, section 8.

  Nothing changes until the main button is pressed, or a stop is confirmed. Every message
  has space kept for it, so no control ever moves.

  While `edit` is nil the choices follow the instance. Once the user touches one,
  `edit` holds what they chose, and live updates leave it alone. When it can no longer
  be done, nothing is picked, so that the next click can't do something else.
  """
  use CloudSchedulerWeb, :live_component

  import CloudSchedulerWeb.InstanceComponents

  alias CloudScheduler.{Scheduling, Settings}
  alias CloudScheduler.Scheduling.{Commands, Transitions}
  alias CloudSchedulerWeb.Times

  @choices ~w(follow hours until keep)

  @impl true
  def mount(socket) do
    {:ok, assign(socket, edit: nil, sent: nil, busy?: false, message: nil)}
  end

  @impl true
  def handle_event("change", %{"_target" => [field | _]} = params, socket) do
    form = choices(socket.assigns)
    choice = if field in ["date", "time"], do: "until", else: params["choice"]

    {:noreply,
     edit(socket, %{
       form
       | choice: if(choice in @choices, do: choice, else: form.choice),
         date: text(params["date"]),
         time: text(params["time"])
     })}
  end

  def handle_event("fewer_hours", _params, socket), do: {:noreply, step(socket, -60)}
  def handle_event("more_hours", _params, socket), do: {:noreply, step(socket, 60)}

  # The button sends the mode it was drawn in. A click meant for "Save stop time"
  # must not turn the instance on, and the other way round.
  def handle_event("save", %{"mode" => drawn}, socket) do
    assigns = socket.assigns
    form = choices(assigns)

    cond do
      assigns.busy? or drawn != to_string(form.mode) ->
        {:noreply, socket}

      form.mode != mode(assigns.instance) ->
        {:noreply, socket |> pick_nothing() |> assign(:message, {:error, changed_words(assigns)})}

      true ->
        {:noreply, save(socket, form, target(form, assigns))}
    end
  end

  def handle_event("stop", _params, %{assigns: %{busy?: true}} = socket), do: {:noreply, socket}

  def handle_event("stop", _params, socket),
    do: {:noreply, send_command(socket, :stop, &Scheduling.stop_run/2)}

  defp save(socket, _form, {:wrong, message}), do: assign(socket, :message, {:error, message})

  defp save(%{assigns: assigns} = socket, form, target) do
    cond do
      changes?(target, form, assigns) ->
        send_command(socket, :save, command(form, target, assigns.instance))

      match?({:saved, _}, assigns.message) ->
        socket

      true ->
        assign(socket, :message, :unchanged)
    end
  end

  defp edit(socket, form), do: assign(socket, edit: form, message: nil)

  defp pick_nothing(socket),
    do: assign(socket, :edit, %{opening(socket.assigns) | choice: "none"})

  defp step(socket, minutes) do
    form = choices(socket.assigns)
    changed = max(form.minutes + minutes, min(form.minutes, 60))
    edit(socket, %{form | choice: "hours", minutes: changed})
  end

  defp text(value) when is_binary(value), do: value
  defp text(_value), do: ""

  # AWS can take seconds to answer, so the page doesn't wait for it. An async
  # process ends with its page, so the command runs in one that doesn't.
  defp send_command(socket, name, command) do
    %{instance: %{id: id}, current_user: user} = socket.assigns

    socket
    |> assign(busy?: true, sent: socket.assigns.edit, message: nil)
    |> start_async(name, fn ->
      CloudScheduler.TaskSupervisor
      |> Task.Supervisor.async_nolink(fn -> command.(id, actor: user) end)
      |> Task.await(:infinity)
    end)
  end

  defp command(%{mode: :on, choice: "follow"}, _target, _instance),
    do: &Scheduling.follow_schedule/2

  defp command(%{mode: :on, choice: "hours"} = form, target, instance) do
    # Someone else can have moved the stop a moment ago. Their hours still count.
    if match?({:at, _}, current_stop(instance)),
      do: &Scheduling.extend_run(&1, form.minutes, &2),
      else: &Scheduling.set_stop_time(&1, stop_params(target), &2)
  end

  defp command(%{mode: :on}, target, _instance),
    do: &Scheduling.set_stop_time(&1, stop_params(target), &2)

  defp command(%{mode: :off, choice: "hours"} = form, _target, _instance),
    do: &Scheduling.start_run(&1, %{minutes: form.minutes}, &2)

  defp command(%{mode: :off}, target, _instance),
    do: &Scheduling.start_run(&1, stop_params(target), &2)

  defp stop_params(:indefinite), do: %{stop_mode: :indefinite}
  defp stop_params({:at, at}), do: %{stop_at: at}

  @impl true
  def handle_async(name, result, socket) do
    %{edit: edit, sent: sent, instance: instance} = socket.assigns
    socket = assign(socket, busy?: false, sent: nil)

    case result do
      # The choices follow the new stop. If "Add hours" stayed picked, a double click
      # would add them twice.
      {:ok, {:ok, run}} when edit == sent ->
        message = if name == :save, do: {:saved, Transitions.stop_of(run)}
        {:noreply, assign(socket, edit: nil, message: message)}

      # The user has chosen something else meanwhile.
      {:ok, {:ok, _run}} ->
        {:noreply, edit(socket, %{edit | mode: mode(instance)})}

      {:ok, {:error, error}} ->
        {:noreply, socket |> drop_impossible_edit() |> assign(:message, {:error, explain(error)})}

      {:exit, _reason} ->
        message = "Something went wrong. Check the instance before trying again."
        {:noreply, socket |> pick_nothing() |> assign(:message, {:error, message})}
    end
  end

  defp drop_impossible_edit(%{assigns: %{edit: edit, instance: instance}} = socket) do
    if edit && (edit.mode != mode(instance) or edit.choice == "follow"),
      do: pick_nothing(socket),
      else: socket
  end

  defp explain(%{errors: [%{message: message} | _]}) when is_binary(message), do: message
  defp explain(error), do: Exception.message(error)

  # What the choices show

  defp choices(%{edit: nil} = assigns), do: opening(assigns)
  defp choices(%{edit: edit}), do: edit

  # The choice that matches how the instance is now.
  defp opening(%{instance: instance, now: now, timezone: zone}) do
    mode = mode(instance)
    stop = current_stop(instance)
    scheduled = Commands.scheduled_end(instance.schedules)
    length = Settings.default_run_minutes()

    choice =
      case stop do
        nil when mode == :off -> "hours"
        nil -> "none"
        :indefinite -> "keep"
        {:at, at} when at == scheduled -> "follow"
        {:at, _at} -> "until"
      end

    until =
      case stop do
        {:at, at} -> at
        _none -> DateTime.shift(now, minute: length)
      end

    {date, time} = Times.to_fields(until, zone)
    minutes = if mode == :on, do: 60, else: length
    %{mode: mode, choice: choice, minutes: minutes, date: date, time: time}
  end

  # It can be on without a run for a moment, such as after a dry run.
  defp mode(%{open_run: nil, observed_state: state}) when state in [:pending, :running], do: :on
  defp mode(%{open_run: nil}), do: :off
  defp mode(%{open_run: %{status: :stopping}}), do: :off
  defp mode(_instance), do: :on

  # nil when there is no stop to come.
  defp current_stop(%{open_run: %{status: status} = run}) when status in [:starting, :running],
    do: Transitions.stop_of(run)

  defp current_stop(_instance), do: nil

  defp stopping?(%{open_run: %{status: :stopping}}), do: true
  defp stopping?(%{open_run: nil, observed_state: :stopping}), do: true
  defp stopping?(_instance), do: false

  # What the form asks for: `{:at, time}`, `:indefinite` or `{:wrong, message}`.
  defp target(%{choice: "none", mode: :off}, _assigns),
    do: {:wrong, "Choose how long it stays on."}

  defp target(%{choice: "none"}, %{instance: %{open_run: %{status: :stop_failed}}}),
    do: {:wrong, "The last stop failed. Choose a new stop time, or stop it now."}

  defp target(%{choice: "none"}, _assigns), do: {:wrong, "Choose a stop time."}
  defp target(%{choice: "keep"}, _assigns), do: :indefinite

  defp target(%{choice: "follow"}, %{instance: instance}) do
    case Commands.scheduled_end(instance.schedules) do
      nil -> {:wrong, "The scheduled time is over. Choose something else."}
      at -> {:at, at}
    end
  end

  defp target(%{choice: "hours"} = form, %{instance: instance, now: now}) do
    from =
      case current_stop(instance) do
        {:at, at} when form.mode == :on -> Enum.max([at, now], DateTime)
        _none -> now
      end

    {:at, DateTime.shift(from, minute: form.minutes)}
  end

  defp target(%{choice: "until"} = form, %{now: now, timezone: zone, instance: instance}) do
    stop = current_stop(instance)

    # The fields have no seconds, and don't say which 01:30 when the clocks go back.
    if match?({:at, _}, stop) and Times.to_fields(elem(stop, 1), zone) == {form.date, form.time} do
      stop
    else
      with {:ok, at} <- Times.from_fields(form.date, form.time, zone) do
        if DateTime.after?(at, now),
          do: {:at, at},
          else: {:wrong, "That time has passed. Choose a later time."}
      else
        :error -> {:wrong, "Choose a day and a time."}
      end
    end
  end

  defp changes?(target, form, %{instance: instance}),
    do: form.mode == :off or target != current_stop(instance)

  defp sentence(%{busy?: true}, _form), do: "One moment."
  defp sentence(%{message: {:error, message}}, _form), do: message

  defp sentence(%{instance: instance} = assigns, form) do
    cond do
      form.mode != mode(instance) -> changed_words(assigns)
      form.mode == :off and stopping?(instance) -> "You can turn it on again when it has stopped."
      true -> target_words(target(form, assigns), form, assigns)
    end
  end

  defp target_words(target, form, assigns) do
    words =
      case target do
        {:wrong, message} -> message
        :indefinite -> "It will stay on until someone stops it."
        {:at, at} -> "It will stop #{Times.phrase(at, assigns.now, assigns.timezone)}."
      end

    cond do
      match?({:wrong, _}, target) or changes?(target, form, assigns) -> words
      assigns.message == {:saved, target} -> "Saved. #{words}"
      assigns.message == :unchanged -> "Nothing was changed. #{words}"
      true -> "#{words} No change."
    end
  end

  # It went on or off while the user was choosing something for the other state.
  defp changed_words(%{instance: instance, now: now, timezone: zone}) do
    cond do
      match?(%{status: :stopping}, instance.open_run) -> "The stop has already been sent."
      mode(instance) == :off -> "It isn't running any more."
      true -> "It has been turned on#{stop_words(current_stop(instance), now, zone)}."
    end
  end

  defp stop_words({:at, at}, now, zone), do: ", and stops #{Times.phrase(at, now, zone)}"
  defp stop_words(_none, _now, _zone), do: ""

  # The main button says what it does.
  defp button_words(%{mode: :on}, _assigns), do: "Save stop time"

  defp button_words(%{choice: "hours"} = form, _assigns),
    do: "Turn on for #{Times.length_words(form.minutes)}"

  defp button_words(form, %{now: now, timezone: zone} = assigns) do
    case target(form, assigns) do
      {:at, at} -> "Turn on until #{Times.until(at, now, zone)}"
      :indefinite -> "Turn on with no stop time"
      {:wrong, _message} -> "Turn on"
    end
  end

  defp schedule_words(assigns) do
    %{instance: instance, now: now, timezone: zone} = assigns

    case {Commands.scheduled_end(instance.schedules), next_start(instance)} do
      {nil, nil} -> "No schedule"
      {nil, next} -> "Starts #{Times.phrase(next, now, zone)}"
      {at, _next} -> "Stops #{Times.phrase(at, now, zone)}"
    end
  end

  @impl true
  def render(assigns) do
    form = choices(assigns)

    assigns =
      assign(assigns,
        form: form,
        on?: mode(assigns.instance) == :on,
        stopping?: stopping?(assigns.instance),
        under_way?: Commands.scheduled_end(assigns.instance.schedules) != nil,
        name: assigns.instance.name || assigns.instance.external_id
      )

    ~H"""
    <div data-controls={@instance.external_id}>
      <.dynamic_tag tag_name={"h#{@level}"} class="text-2xl font-bold wrap-anywhere">
        {@name}
      </.dynamic_tag>

      <div class="flex flex-wrap items-center content-start gap-x-5 min-h-7 max-sm:min-h-14 mt-1">
        <.state instance={@instance} />
        <.stop instance={@instance} now={@now} timezone={@timezone} />
        <span :if={!@instance.open_run && !@instance.power_error && next_start(@instance)}>
          Next start: {Times.phrase(next_start(@instance), @now, @timezone)}
        </span>
      </div>

      <div id="notice" aria-live="polite" class="h-14 mt-1 mb-2 overflow-y-auto">
        <%= cond do %>
          <% @instance.power_error -> %>
            <p class="text-error wrap-anywhere">
              {Times.capitalize(Times.phrase(@instance.power_error_at, @now, @timezone))}: {@instance.power_error}
            </p>
          <% @instance.open_run && @instance.open_run.warn_error -> %>
            <p class="text-error wrap-anywhere">
              Nobody could be warned on Slack about this stop. {@instance.open_run.warn_error}.
            </p>
          <% @instance.schedules != [] -> %>
            <p class="text-base-content/70">
              {if @on?, do: "Changing the stop time", else: "Turning it on now"} does not change the schedule.
            </p>
          <% true -> %>
        <% end %>
      </div>

      <button
        id="stop-now"
        type="button"
        phx-click={ask("stop-modal-#{@instance.id}")}
        disabled={!@on?}
        class="btn btn-plain w-44 mb-6"
      >
        Stop now
      </button>
      <.confirm_modal
        id={"stop-modal-#{@instance.id}"}
        title={"Stop #{@name} now?"}
        confirm={"Stop #{@name}"}
        on_confirm={JS.push("stop", target: @myself)}
      >
        Anyone using it will lose their connection.
      </.confirm_modal>

      <form
        id="choices"
        phx-change="change"
        phx-target={@myself}
        phx-auto-recover="ignore"
      >
        <%!-- Enter presses the first submit button, so this makes it do nothing. --%>
        <button type="submit" disabled hidden></button>
        <fieldset class="min-w-0 space-y-2">
          <legend class="text-lg font-bold mb-3">
            {if @form.mode == :on, do: "Change the stop time", else: "Choose how long it stays on"}
          </legend>

          <.choice value="follow" picked={@form.choice} disabled={!@under_way?}>
            <:title>Follow the schedule</:title>
            <span class={!@under_way? && "text-base-content/70"}>{schedule_words(assigns)}</span>
          </.choice>

          <.choice value="hours" picked={@form.choice}>
            <:title>{if @form.mode == :on, do: "Add hours", else: "For some hours"}</:title>
            <.length_stepper minutes={@form.minutes} target={@myself} />
          </.choice>

          <.choice value="until" picked={@form.choice}>
            <:title>Until a time</:title>
            <input
              id="until-date"
              type="date"
              name="date"
              aria-label="Day"
              value={@form.date}
              class="input w-42"
            />
            <input
              id="until-time"
              type="time"
              name="time"
              aria-label="Time"
              value={@form.time}
              class="input w-34"
            />
          </.choice>

          <.choice value="keep" picked={@form.choice}>
            <:title>Keep on</:title>
            <span><.no_stop_time /></span>
          </.choice>
        </fieldset>

        <p
          id="sentence"
          role={if match?({:error, _}, @message), do: "alert"}
          aria-live="polite"
          class={[
            "h-20 pt-3 font-bold overflow-y-auto",
            match?({:error, _}, @message) && "text-error"
          ]}
        >
          {sentence(assigns, @form)}
        </p>
        <button
          id="save"
          type="button"
          phx-click="save"
          phx-value-mode={@form.mode}
          phx-target={@myself}
          class="btn btn-primary settle w-full max-w-88"
          disabled={@stopping? and @form.mode == :off}
        >
          {button_words(@form, assigns)}
        </button>
      </form>

      <hr class="my-6 border-base-content/30" />
      <.schedule_details
        instance={@instance}
        now={@now}
        timezone={@timezone}
        level={@level + 1}
        address={@schedule_address}
      />
      <p :if={@level == 2} class="mt-4">
        <.link id="more-about" navigate={~p"/instances/#{@instance.id}"} class="link">
          History and tags
        </.link>
      </p>
    </div>
    """
  end

  attr :value, :string, required: true
  attr :picked, :string, required: true
  attr :disabled, :boolean, default: false
  slot :title, required: true
  slot :inner_block, required: true

  # A click anywhere in the row picks it: the label's `after` covers the row, and
  # the controls lie on top of that.
  defp choice(assigns) do
    ~H"""
    <div class={
      [
        "relative flex items-center gap-x-3 gap-y-1 px-3 py-2 rounded-lg border-2",
        # Room for two lines of words, which can change while the page is open.
        if(@value == "until", do: "flex-wrap", else: "min-h-18 max-sm:flex-wrap"),
        @value == "follow" && "max-sm:min-h-28",
        if(@value == @picked,
          do: "border-primary bg-primary/12",
          else: "border-base-content/50"
        )
      ]
    }>
      <label class={[
        "flex items-center gap-3 w-46 shrink-0 after:absolute after:inset-0",
        !@disabled && "cursor-pointer after:cursor-pointer"
      ]}>
        <input
          id={"choice-#{@value}"}
          type="radio"
          name="choice"
          value={@value}
          checked={@value == @picked}
          disabled={@disabled}
          class="radio radio-primary relative z-10"
        /> {render_slot(@title)}
      </label>
      <div class={[
        "flex items-center gap-2 min-w-0",
        @value in ~w(hours until) && "relative z-10",
        @value == "until" && "flex-wrap pl-9 sm:max-xl:pl-0"
      ]}>
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end
end
