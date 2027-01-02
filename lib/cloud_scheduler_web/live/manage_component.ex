defmodule CloudSchedulerWeb.ManageComponent do
  @moduledoc """
  Everything a user can do to one instance: the same in the side panel and on the
  instance's page. SPEC.md, section 8.

  Nothing changes until the main button is pressed, or a stop is confirmed. Every message
  has space kept for it, so no control ever moves.

  While `edit` is nil the choices follow the instance. Once the user touches one,
  `edit` holds what they chose, and live updates leave it alone. When it can no longer
  be done, nothing is picked, so that the next click can't do something else.

  Once an action is accepted, `done` holds it, and what happened takes the place of the
  choices until the user goes back to them.
  """
  use CloudSchedulerWeb, :live_component

  import CloudSchedulerWeb.Help
  import CloudSchedulerWeb.InstanceComponents

  alias CloudScheduler.{Accounts, Inventory, Scheduling, Settings}
  alias CloudScheduler.Accounts.{DirectAdmin, User}
  alias CloudScheduler.Inventory.Rules
  alias CloudScheduler.Scheduling.{Commands, Subscriptions, Transitions}
  alias CloudSchedulerWeb.{AlertWords, Times}

  @choices ~w(follow hours until keep)

  @impl true
  def mount(socket) do
    {:ok,
     assign(socket,
       edit: nil,
       sent: nil,
       busy?: false,
       subscribing?: false,
       message: nil,
       done: nil,
       visits: 0,
       close: nil
     )}
  end

  @impl true
  def update(assigns, socket), do: {:ok, socket |> assign(assigns) |> own_messages()}

  # Read afresh, because their Account page can be open beside this one.
  defp own_messages(%{assigns: %{instance: instance, current_user: user}} = socket) do
    assign(socket,
      subscription: Enum.find(instance.subscriptions, &(&1.user_id == user.id)),
      reachable: Subscriptions.reachable(Accounts.get_user!(user.email))
    )
  end

  @impl true
  # Someone else has just locked it. A browser leaves out what is disabled, so this would
  # empty the day and the time.
  def handle_event("change", params, socket)
      when not is_map_key(params, "date") or not is_map_key(params, "time"),
      do: {:noreply, socket}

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

  def handle_event("fewer_hours", _params, socket), do: {:noreply, step(socket, -step_minutes())}
  def handle_event("more_hours", _params, socket), do: {:noreply, step(socket, step_minutes())}

  def handle_event("back", _params, socket),
    do: {:noreply, assign(socket, done: nil, visits: socket.assigns.visits + 1)}

  def handle_event("lock", _params, socket),
    do: {:noreply, set_lock(socket, &Inventory.lock_instance/2)}

  def handle_event("unlock", params, socket),
    do: {:noreply, set_lock(socket, &Inventory.unlock_instance(&1, override(params), &2))}

  # It sends what to set, so that a double click doesn't undo itself.
  def handle_event("unlock_on_stop", %{"on" => on?} = params, socket) do
    set = &Inventory.set_unlock_on_stop(&1, on?, override(params), &2)
    {:noreply, set_lock(socket, set)}
  end

  def handle_event("subscribe", _params, %{assigns: %{subscribing?: true}} = socket),
    do: {:noreply, socket}

  # The first time, it is looked up where their messages go, which can take seconds.
  def handle_event("subscribe", _params, socket) do
    %{instance: %{id: id}, current_user: user} = socket.assigns

    {:noreply,
     socket
     |> assign(subscribing?: true, message: nil)
     |> start_async(:subscribe, fn -> Inventory.subscribe_to_instance(id, actor: user) end)}
  end

  def handle_event("unsubscribe", _params, socket),
    do: {:noreply, set_lock(socket, &Inventory.unsubscribe_from_instance/2)}

  def handle_event("unsubscribe_on_stop", %{"on" => on?}, socket),
    do: {:noreply, set_lock(socket, &Inventory.set_unsubscribe_on_stop(&1, on?, &2))}

  # A second click, when the first one has been dealt with. A stop that someone
  # confirms after another change is no second click.
  def handle_event(command, _params, %{assigns: %{done: %{action: action}}} = socket)
      when command != "stop" or action == :stop,
      do: {:noreply, socket}

  # The button sends the mode it was drawn in. A click meant for "Save"
  # must not turn the instance on, and the other way round.
  def handle_event("save", %{"mode" => drawn} = params, socket) do
    assigns = socket.assigns
    form = choices(assigns)

    cond do
      assigns.busy? or drawn != to_string(form.mode) ->
        {:noreply, socket}

      form.mode != mode(assigns.instance) ->
        {:noreply, socket |> pick_nothing() |> assign(:message, {:error, changed_words(assigns)})}

      # It was set to keep on a moment ago, so the question wasn't asked.
      ends_keep_on?(form, assigns.instance) and params["asked"] != true ->
        message = "Someone has just set it to keep on. Press Save again."
        {:noreply, assign(socket, :message, {:error, message})}

      true ->
        {:noreply, save(socket, form, target(form, assigns), params["override"] == true)}
    end
  end

  def handle_event("stop", _params, %{assigns: %{busy?: true}} = socket), do: {:noreply, socket}

  def handle_event("stop", params, socket) do
    {:noreply, send_command(socket, :stop, &Scheduling.stop_run(&1, override(params), &2))}
  end

  defp override(params), do: %{override_lock: params["override"] == true}

  # The box says whose lock it is now, also when someone else was first.
  defp set_lock(socket, command) do
    %{instance: %{id: id}, current_user: user} = socket.assigns

    show_lock(socket, command.(id, actor: user))
  end

  defp show_lock(socket, result) do
    message =
      case result do
        {:ok, _instance} -> nil
        {:error, error} -> {:error, explain(error)}
      end

    socket
    |> assign(
      instance: Inventory.get_instance!(socket.assigns.instance.id, load: details()),
      message: message
    )
    |> own_messages()
  end

  defp save(socket, _form, {:wrong, message}, _override?),
    do: assign(socket, :message, {:error, message})

  defp save(%{assigns: assigns} = socket, form, target, override?) do
    cond do
      changes?(target, form, assigns) ->
        send_command(
          socket,
          :save,
          command(form, target, assigns.instance, %{override_lock: override?})
        )

      # Someone else has just set the same. The sentence says that nothing is left to save.
      true ->
        socket
    end
  end

  defp edit(socket, form), do: assign(socket, edit: form, message: nil)

  defp pick_nothing(socket),
    do: assign(socket, :edit, %{opening(socket.assigns) | choice: "none"})

  defp step(socket, minutes) do
    form = choices(socket.assigns)
    changed = form.minutes + minutes

    # Below nothing it takes time off, which needs a stop to take it from.
    changed =
      if stop_to_move?(form, socket.assigns.instance),
        do: changed,
        else: max(changed, min(form.minutes, step_minutes()))

    edit(socket, %{form | choice: "hours", minutes: changed})
  end

  defp stop_to_move?(form, instance),
    do: form.mode == :on and match?({:at, _}, current_stop(instance))

  defp step_minutes, do: if(Settings.minutes_for_testing?(), do: 1, else: 60)

  defp text(value) when is_binary(value), do: value
  defp text(_value), do: ""

  # AWS can take seconds to answer, so the page doesn't wait for it. An async
  # process ends with its page, so the command runs in one that doesn't.
  defp send_command(socket, name, command) do
    %{instance: %{id: id}, current_user: user} = socket.assigns
    # What was chosen is kept, so that it can't change before the answer comes.
    form = choices(socket.assigns)

    socket
    |> assign(busy?: true, edit: form, sent: form, message: nil)
    |> start_async(name, fn ->
      CloudScheduler.TaskSupervisor
      |> Task.Supervisor.async_nolink(fn -> command.(id, actor: user) end)
      |> Task.await(:infinity)
    end)
  end

  defp command(%{mode: :on, choice: "follow"}, _target, _instance, more),
    do: &Scheduling.follow_schedule(&1, more, &2)

  defp command(%{mode: :on, choice: "hours"} = form, target, instance, more) do
    # Someone else can have moved the stop a moment ago. Their hours still count.
    if match?({:at, _}, current_stop(instance)),
      do: &Scheduling.extend_run(&1, form.minutes, more, &2),
      else: &Scheduling.set_stop_time(&1, stop_params(target, more), &2)
  end

  defp command(%{mode: :on}, target, _instance, more),
    do: &Scheduling.set_stop_time(&1, stop_params(target, more), &2)

  defp command(%{mode: :off, choice: "hours"} = form, _target, _instance, more),
    do: &Scheduling.start_run(&1, Map.put(more, :minutes, form.minutes), &2)

  defp command(%{mode: :off}, target, _instance, more),
    do: &Scheduling.start_run(&1, stop_params(target, more), &2)

  defp stop_params(:indefinite, more), do: Map.put(more, :stop_mode, :indefinite)
  defp stop_params({:at, at}, more), do: Map.put(more, :stop_at, at)

  @impl true
  def handle_async(:subscribe, result, socket) do
    result =
      case result do
        {:ok, answer} -> answer
        {:exit, _logged} -> {:error, %{errors: [%{message: "The app had a problem. Try again."}]}}
      end

    socket = socket |> assign(:subscribing?, false) |> show_lock(result)
    # Then the row says what to do about it.
    {:noreply,
     if(socket.assigns.reachable == :ok, do: socket, else: assign(socket, :message, nil))}
  end

  def handle_async(name, result, socket) do
    %{edit: edit, sent: sent} = socket.assigns
    socket = assign(socket, busy?: false, sent: nil)

    case result do
      {:ok, {:ok, run}} ->
        # The page hears of the change a moment later, and this must be right at once.
        instance = Inventory.get_instance!(run.instance_id, load: details())

        action =
          cond do
            name == :stop -> :stop
            sent.mode == :off -> :start
            true -> :save
          end

        edit =
          cond do
            # Nothing has changed, so the choice is as good as it was.
            run.end_reason == :dry_run -> edit
            # The choices follow the new stop.
            edit == sent -> nil
            # The user has chosen something else meanwhile.
            true -> %{edit | mode: mode(instance), minutes: minutes_for(edit, instance)}
          end

        done = %{action: action, dry_run?: run.end_reason == :dry_run}
        {:noreply, assign(socket, instance: instance, edit: edit, done: done)}

      {:ok, {:error, error}} ->
        {:noreply, socket |> drop_impossible_edit() |> assign(:message, {:error, explain(error)})}

      {:exit, _reason} ->
        message =
          "The app had a problem. Check the state above, then try again or contact support."

        {:noreply, socket |> pick_nothing() |> assign(:message, {:error, message})}
    end
  end

  # A start can't last less than nothing.
  defp minutes_for(%{minutes: minutes}, instance) do
    if minutes > 0 or mode(instance) == :on, do: minutes, else: first_minutes(:off)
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
        _none -> DateTime.shift(now, minute: Settings.default_run_minutes())
      end

    {date, time} = Times.to_fields(until, zone)

    %{mode: mode, choice: choice, minutes: first_minutes(mode), date: date, time: time}
  end

  defp first_minutes(mode) do
    cond do
      Settings.minutes_for_testing?() -> 5
      mode == :on -> 60
      true -> Settings.default_run_minutes()
    end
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
    if stop_to_move?(form, instance) do
      {:at, stop} = current_stop(instance)
      # A stop that failed is in the past.
      at = [stop, now] |> Enum.max(DateTime) |> DateTime.shift(minute: form.minutes)

      cond do
        form.minutes == 0 -> {:at, stop}
        DateTime.after?(at, now) -> {:at, at}
        true -> passed(form)
      end
    else
      # Someone else can have taken the stop away meanwhile.
      if form.minutes > 0,
        do: {:at, DateTime.shift(now, minute: form.minutes)},
        else: {:wrong, "It has no stop time to subtract from. Choose something else."}
    end
  end

  defp target(%{choice: "until"} = form, %{now: now, timezone: zone, instance: instance}) do
    stop = current_stop(instance)

    # The fields have no seconds, and don't say which 01:30 when the clocks go back.
    if match?({:at, _}, stop) and same_fields?(elem(stop, 1), form, zone) do
      stop
    else
      with {:ok, at} <- Times.from_fields(form.date, form.time, zone) do
        if DateTime.after?(at, now),
          do: {:at, at},
          else: passed(form)
      else
        :error when form.date == "" or form.time == "" -> {:wrong, "Choose a day and a time."}
        :error -> {:wrong, wrong_field(form)}
      end
    end
  end

  defp passed(%{mode: :on}),
    do: {:wrong, "That time has passed. Choose a later time, or use Stop now."}

  defp passed(_off), do: {:wrong, "That time has passed. Choose a later time."}

  defp same_fields?(at, form, zone) do
    {date, time} = Times.to_fields(at, zone)
    form.date == date and Times.read_time(form.time) == Times.read_time(time)
  end

  defp wrong_field(form) do
    if Times.read_time(form.time) == :error,
      do: Times.not_a_time(),
      else: "That day is too far away. Choose an earlier one."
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
      true -> "#{words} No change to save."
    end
  end

  # What was chosen for the other state can still be pressed, which says that it is too late
  # and lets the user choose again.
  defp nothing_to_save?(form, %{instance: instance} = assigns) do
    target = target(form, assigns)

    form.mode == mode(instance) and
      (match?({:wrong, _}, target) or not changes?(target, form, assigns))
  end

  # It went on or off while the user was choosing something for the other state.
  defp changed_words(%{instance: instance, now: now, timezone: zone}) do
    cond do
      match?(%{status: :stopping}, instance.open_run) ->
        "The stop has already been sent. If you still need the instance, start it again."

      mode(instance) == :off ->
        "It isn't running any more. Choose again."

      true ->
        "It has been turned on#{stop_words(current_stop(instance), now, zone)}."
    end
  end

  defp stop_words({:at, at}, now, zone), do: ", and stops #{Times.phrase(at, now, zone)}"
  defp stop_words(_none, _now, _zone), do: ""

  # What happened, and what that means, in the instance's state now.
  defp outcome(%{done: %{dry_run?: true}}, name), do: dry_run(name)

  defp outcome(%{instance: %{open_run: nil} = instance, done: %{action: action}}, name) do
    cond do
      # It can end a little later than the answer.
      action != :save and not Settings.power_actions_live?() -> dry_run(name)
      instance.power_error -> {"#{name} didn't start.", instance.power_error}
      action == :stop -> {"#{name} has stopped.", nil}
      true -> {"#{name} isn't running any more.", nil}
    end
  end

  defp outcome(%{instance: %{open_run: run} = instance} = assigns, name) do
    # A start isn't tried again once a stop has been asked for.
    wanted = if run.status == :stopping, do: :stop, else: :start

    waiting =
      Enum.find(
        run.power_actions,
        &(&1.action == wanted && &1.error && &1.status in [:pending, :sent])
      )

    cond do
      waiting != nil and (wanted == :stop or assigns.done.action != :save) ->
        {"The #{wanted} hasn't worked yet.",
         "The app will try again in a few minutes. #{waiting.error}"}

      run.status == :stopping ->
        {"Stopping #{name}.", "You can turn it on again when it has stopped."}

      run.status == :stop_failed ->
        {"#{name} didn't stop.", instance.power_error}

      assigns.done.action == :save ->
        {"Saved.", stop_sentence(run, assigns)}

      run.status == :starting ->
        {"Turning on #{name}.", stop_sentence(run, assigns)}

      true ->
        {"#{name} is on.", stop_sentence(run, assigns)}
    end
  end

  defp dry_run(name) do
    {"This is a dry run, so nothing was sent to AWS.",
     "#{name} was left as it is. The log says what would have been sent."}
  end

  defp stop_sentence(run, assigns) do
    case Transitions.stop_of(run) do
      :indefinite ->
        "No stop time. It will stay on until someone stops it."

      {:at, at} ->
        if DateTime.after?(at, assigns.now),
          do: "It will stop #{Times.phrase(at, assigns.now, assigns.timezone)}.",
          else: "Its stop is due."
    end
  end

  # Hours can't be added to no stop time, so they count from now.
  defp ends_keep_on?(form, instance),
    do:
      form.mode == :on and form.choice == "hours" and form.minutes > 0 and
        current_stop(instance) == :indefinite

  defp from_now_words(%{form: form, instance: instance, name: name} = assigns) do
    with {:at, at} <- target(%{form | choice: "hours"}, assigns) do
      stop = "It will now stop #{Times.phrase(at, assigns.now, assigns.timezone)}"

      if current_stop(instance) == :indefinite,
        do: "#{name} is set to keep on. #{stop}, #{Times.length_words(form.minutes)} from now.",
        else: "Someone has given #{name} a stop time. #{stop}."
    else
      {:wrong, message} -> message
    end
  end

  defp hours_title(%{mode: :off}, unit), do: "For some #{unit}"
  defp hours_title(%{minutes: minutes}, unit) when minutes < 0, do: "Subtract #{unit}"
  defp hours_title(_form, unit), do: "Add #{unit}"

  # The main button says what it does.
  defp button_words(%{mode: :on}, _assigns), do: "Save"

  defp button_words(%{choice: "hours"} = form, _assigns),
    do: "Turn on for #{Times.length_words(form.minutes)}"

  defp button_words(form, %{now: now, timezone: zone} = assigns) do
    case target(form, assigns) do
      {:at, at} -> "Turn on until #{Times.until(at, now, zone)}"
      :indefinite -> "Turn on with no stop time"
      {:wrong, _message} -> "Turn on"
    end
  end

  defp silenced_by(%{instance: %{tags: tags}, silence_key: key}),
    do: if(key && Rules.silenced?(tags), do: key)

  # Who couldn't be told about the stop. What became of someone else's subscription is theirs.
  defp untold(%{instance: %{open_run: nil}}), do: []

  defp untold(%{instance: instance, current_user: user, subscription: subscription}) do
    %{open_run: run, locked_by: holder, tags: tags} = instance

    channel =
      cond do
        run.warn_error == nil or Rules.silenced?(tags) ->
          nil

        run.told_channels == [] ->
          "No channel alert for this stop: #{AlertWords.plain(run.warn_error)}. Contact support."

        true ->
          "Only one of two channels got the alert for this stop: " <>
            "#{AlertWords.plain(run.warn_error)}. Contact support."
      end

    # Only while the lock or the subscription that it is about is there.
    people =
      Enum.uniq(
        if(holder, do: [holder.id], else: []) ++ if(subscription, do: [user.id], else: [])
      )

    direct =
      for id <- people,
          %{error: error, told_at: nil} when error != nil <- [
            Enum.find(run.personal_alerts, &(&1.user_id == id))
          ] do
        {whom, what_to_do} =
          if id == user.id,
            do: {"you", "Check your Account page."},
            else: {holder.email, "They can check their Account page."}

        "No direct message to #{whom} about this stop: #{AlertWords.plain(error)}. #{what_to_do}"
      end

    Enum.reject([channel | direct], &is_nil/1)
  end

  defp schedule_words(assigns) do
    %{instance: instance, now: now, timezone: zone} = assigns

    case {Commands.scheduled_end(instance.schedules), next_start(instance)} do
      {nil, nil} when instance.schedules == [] -> "It starts only when someone starts it."
      {nil, nil} -> "It has no more starts."
      {nil, next} -> "Next start: #{Times.phrase(next, now, zone)}"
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
        name: assigns.instance.name || assigns.instance.external_id,
        unit: if(Settings.minutes_for_testing?(), do: "minutes", else: "hours"),
        lock: lock(assigns.instance, assigns.current_user),
        silenced_by: silenced_by(assigns)
      )

    # An admin has working controls, and is asked first.
    assigns =
      assign(assigns,
        shut?: match?({:shut, _}, assigns.lock),
        override?: match?({:admin, _}, assigns.lock)
      )

    ~H"""
    <div data-controls={@instance.external_id}>
      <div class="flex flex-wrap items-baseline gap-x-3">
        <.dynamic_tag tag_name={"h#{@level}"} class="text-2xl font-bold wrap-anywhere">
          {@name}
        </.dynamic_tag>
        <span class="inline-flex items-center gap-x-3">
          <.instance_type instance={@instance} />
          <.silenced instance={@instance} silence_key={@silence_key} />
        </span>
      </div>

      <div class="flex flex-wrap items-center content-start gap-x-5 min-h-7 max-sm:min-h-14 mt-1">
        <.state instance={@instance} mark?={false} />
        <.stop instance={@instance} now={@now} timezone={@timezone} />
        <span :if={!@instance.open_run && !@instance.power_error && next_start(@instance)}>
          Next start: {Times.phrase(next_start(@instance), @now, @timezone)}
        </span>
      </div>

      <.confirm_modal
        id={"stop-modal-#{@instance.id}"}
        title={"Stop #{@name} now?"}
        confirm={"Stop #{@name}"}
        on_confirm={JS.push("stop", value: %{override: @override?}, target: @myself)}
      >
        {lock_warning(@lock)}Anyone using it will lose their connection.
      </.confirm_modal>

      <.confirm_modal
        id={"keep-modal-#{@instance.id}"}
        title={"Give #{@name} a stop time?"}
        confirm="Save"
        kind="btn-primary"
        on_confirm={
          JS.push("save",
            value: %{mode: @form.mode, asked: true, override: @override?},
            target: @myself
          )
        }
      >
        {lock_warning(@lock)}{from_now_words(assigns)}
      </.confirm_modal>

      <.confirm_modal
        id={"lock-modal-#{@instance.id}"}
        title={if @form.mode == :on, do: "Change #{@name} anyway?", else: "Turn on #{@name} anyway?"}
        confirm={button_words(@form, assigns)}
        kind="btn-primary"
        on_confirm={JS.push("save", value: %{mode: @form.mode, override: true}, target: @myself)}
      >
        {lock_warning(@lock)}{sentence(assigns, @form)}
      </.confirm_modal>

      <.confirm_modal
        id={"unlock-modal-#{@instance.id}"}
        title={"Unlock #{@name}?"}
        confirm={"Unlock #{@name}"}
        on_confirm={JS.push("unlock", value: %{override: @override?}, target: @myself)}
      >
        {lock_warning(@lock)}Without the lock, anyone can {if @on?,
          do: "change or stop",
          else: "start"} it.
      </.confirm_modal>

      <.lock_and_subscribe
        lock={@lock}
        unlock_on_stop?={@instance.unlock_on_stop}
        ask={ask("unlock-modal-#{@instance.id}")}
        on?={@on? and !@stopping?}
        subscription={@subscription}
        reachable={@reachable}
        subscribing?={@subscribing?}
        target={@myself}
      />

      <div class="grid">
        <%!-- Out of sight they still take their space, so that nothing around them moves. --%>
        <div
          class={["[grid-area:1/1] min-w-0", if(@done, do: "invisible", else: "settle")]}
          inert={@done != nil}
        >
          <div id="notice" aria-live="polite" class="h-14 mt-3 mb-2 overflow-y-auto">
            <%= cond do %>
              <% @instance.power_error -> %>
                <p class="text-error wrap-anywhere">
                  {Times.capitalize(Times.phrase(@instance.power_error_at, @now, @timezone))}: {@instance.power_error}
                </p>
              <% untold(assigns) != [] -> %>
                <p :for={line <- untold(assigns)} class="text-error wrap-anywhere">{line}</p>
              <% @silenced_by -> %>
                <p id="silenced" class="wrap-anywhere">
                  Channel alerts are silenced by its tag {@silenced_by}.
                </p>
              <% @instance.schedules != [] and not unreachable?(@instance) -> %>
                <p class="text-base-content/70">
                  {if @on?, do: "Changing the stop time", else: "Turning it on now"} does not change the schedule.
                </p>
              <% true -> %>
            <% end %>
            <p :if={unreachable?(@instance)}>
              <.unreachable />
              Can't reach AWS, state is out of date, contact support. Last known state: {Times.phrase(
                @instance.last_seen_at,
                @now,
                @timezone
              )}.
            </p>
          </div>

          <form
            id="choices"
            phx-change="change"
            phx-target={@myself}
            phx-auto-recover="ignore"
          >
            <%!-- Enter presses the first submit button, so this makes it do nothing. --%>
            <button type="submit" disabled hidden></button>
            <fieldset class="min-w-0">
              <%!-- A new ID each time that the user comes back, which gives it the focus. --%>
              <legend
                id={"choices-heading-#{@visits}"}
                tabindex="-1"
                phx-mounted={@visits > 0 && JS.focus()}
                class="flex items-center gap-2 text-lg font-bold mb-3 outline-none"
              >
                {if @form.mode == :on, do: "Change the stop time", else: "Choose how long it stays on"}
                <.help id="help-choices" about="these choices" title="How long it stays on">
                  <:step>Choose one of the four ways.</:step>
                  <:step>Press the blue button. Nothing changes until you do.</:step>
                </.help>
              </legend>
              <%!-- Not around the last choice: its help works when someone else has locked it. --%>
              <fieldset role="presentation" class="min-w-0 space-y-2" disabled={@shut?}>
                <.choice value="hours" picked={@form.choice}>
                  <:title>{hours_title(@form, @unit)}</:title>
                  <.length_stepper id="hours" minutes={@form.minutes} target={@myself} unit={@unit} />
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
                  <.time_field id="until-time" name="time" aria-label="Time" value={@form.time} />
                </.choice>

                <.choice value="keep" picked={@form.choice}>
                  <:title>Keep on</:title>
                  <span><.no_stop_time /></span>
                </.choice>
              </fieldset>
              <.choice
                value="follow"
                picked={@form.choice}
                disabled={!@under_way? or @shut?}
                shut?={@shut?}
              >
                <:title>Follow the schedule</:title>
                <:help>
                  <.help id="help-follow" about="following the schedule" title="Follow the schedule">
                    <:step>Choose this to let the schedule stop it.</:step>
                    <:step>Press Edit to see or change its schedules.</:step>
                  </.help>
                </:help>
                <:button>
                  <.schedules_button
                    instance={@instance}
                    address={@schedule_address}
                    shut?={@shut?}
                  />
                </:button>
                <p class="w-full wrap-anywhere">{schedules_words(@instance, @now, @timezone)}</p>
                <p class="w-full text-base-content/70">{schedule_words(assigns)}</p>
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
            <%!-- High enough for two lines, such as "Turn on until 19:30, 22 September 2027". --%>
            <div class="grid gap-x-8 gap-y-6 sm:grid-cols-[minmax(0,22rem)_9rem]">
              <button
                id="save"
                type="button"
                phx-click={
                  cond do
                    ends_keep_on?(@form, @instance) -> ask("keep-modal-#{@instance.id}")
                    @override? -> ask("lock-modal-#{@instance.id}")
                    true -> JS.push("save", value: %{mode: @form.mode}, target: @myself)
                  end
                }
                class="btn btn-primary settle w-full h-14 leading-tight"
                disabled={
                  @shut? or (@stopping? and @form.mode == :off) or nothing_to_save?(@form, assigns)
                }
              >
                {button_words(@form, assigns)}
              </button>
              <button
                id="stop-now"
                type="button"
                phx-click={ask("stop-modal-#{@instance.id}")}
                disabled={!@on? or @busy? or @shut?}
                class="btn btn-error w-36 h-14"
              >
                Stop now
              </button>
            </div>
          </form>

          <p :if={@level == 2} class="mt-6">
            <.link id="more-about" navigate={~p"/instances/#{@instance.id}"} class="link">
              History and tags
            </.link>
          </p>
        </div>
        <.outcome
          :if={@done}
          said={outcome(assigns, @name)}
          close={@close}
          level={@level + 1}
          target={@myself}
        />
      </div>
    </div>
    """
  end

  attr :lock, :any, required: true
  attr :unlock_on_stop?, :boolean, required: true
  attr :on?, :boolean, required: true
  attr :ask, JS, required: true, doc: "opens the question before someone else's lock is ended"
  attr :subscription, :any, required: true, doc: "the user's own, or nil"
  attr :reachable, :any, required: true, doc: "see `CloudScheduler.Scheduling.Subscriptions`"
  attr :subscribing?, :boolean, required: true
  attr :target, :any, required: true

  # Two rows, always both there and always the same height, so that neither button moves
  # anything.
  defp lock_and_subscribe(assigns) do
    own? = match?({:own, _}, assigns.lock)

    assigns =
      assign(assigns,
        own?: own?,
        override?: match?({:admin, _}, assigns.lock),
        # Whoever holds the lock gets the same message.
        subscribed?: assigns.subscription != nil or (own? and assigns.reachable == :ok)
      )

    ~H"""
    <div class="mt-3 rounded-lg border-2 border-base-content/50 divide-y-2 divide-base-content/50">
      <.lock_row
        id="lock-box"
        label="Lock"
        lit?={@own?}
        icon={if @lock == :open, do: "hero-lock-open-solid", else: "hero-lock-closed-solid"}
      >
        <:title>
          <span id="lock-title" title={@lock != :open && !@own? && lock_title(@lock)}>{lock_heading(
            @lock
          )}</span>
        </:title>
        {lock_words(@lock, @on?)}
        <%!-- Another ID for each, so that a double click doesn't undo itself. --%>
        <:button>
          <button
            :if={@lock == :open}
            id="lock"
            type="button"
            phx-click="lock"
            phx-target={@target}
            disabled={!@on?}
            class="btn btn-plain settle w-36 px-2"
          >
            <.icon name="hero-lock-closed-solid" class="size-5" /> Lock
          </button>
          <button
            :if={@own? or @override?}
            id="unlock"
            type="button"
            phx-click={if @override?, do: @ask, else: JS.push("unlock", target: @target)}
            class="btn btn-plain settle w-36 px-2"
          >
            <.icon name="hero-lock-open-solid" class="size-5" /> Unlock
          </button>
        </:button>
        <:tick>
          <.tick
            id="unlock-on-stop"
            on?={@unlock_on_stop?}
            event="unlock_on_stop"
            value={%{override: @override?}}
            disabled={@lock == :open or match?({:shut, _}, @lock)}
            target={@target}
          >
            Unlock when it stops
          </.tick>
        </:tick>
        <:help>
          <.help id="help-lock" about="the lock" title="Lock an instance" guide={:lock}>
            <:step>Press Lock. Only you or an admin can change it.</:step>
            <:step>You'll get a direct message before it stops.</:step>
            <:step>Press Unlock when you finish.</:step>
          </.help>
        </:help>
      </.lock_row>

      <.lock_row
        id="subscribe-box"
        label="Subscribe"
        lit?={@subscribed?}
        icon={if @subscribed?, do: "hero-chat-bubble-left-solid", else: "hero-chat-bubble-left"}
      >
        <:title>
          <span id="subscribe-title">{if @subscribed?, do: "Subscribed", else: "Not subscribed"}</span>
        </:title>
        <%= case @reachable do %>
          <% {:error, :set_up} -> %>
            Set up direct messages on your <.link navigate={~p"/me"} class="link">Account page</.link>
            first.
          <% {:error, why} -> %>
            {why}
          <% :ok -> %>
            {subscribe_words(assigns)}
        <% end %>
        <:button>
          <button
            :if={!@own? and @subscription == nil}
            id="subscribe"
            type="button"
            phx-click="subscribe"
            phx-target={@target}
            disabled={@reachable != :ok}
            class="btn btn-plain settle w-36 px-2"
          >
            Subscribe
          </button>
          <button
            :if={!@own? and @subscription != nil}
            id="unsubscribe"
            type="button"
            phx-click="unsubscribe"
            phx-target={@target}
            class="btn btn-plain settle w-36 px-2"
          >
            Unsubscribe
          </button>
        </:button>
        <:tick>
          <.tick
            id="unsubscribe-on-stop"
            on?={@subscription == nil or @subscription.end_on_stop}
            event="unsubscribe_on_stop"
            disabled={@own? or @subscription == nil}
            target={@target}
          >
            Unsubscribe when it stops
          </.tick>
        </:tick>
        <:help>
          <.help
            id="help-subscribe"
            about="subscribing"
            title="Subscribe to an instance"
            guide={:subscribe}
          >
            <:step>Press Subscribe. You'll get a direct message before it stops.</:step>
            <:step>It doesn't stop other people changing it.</:step>
            <:step>Press Unsubscribe to end the messages.</:step>
          </.help>
        </:help>
      </.lock_row>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :icon, :string, required: true
  attr :lit?, :boolean, required: true, doc: "whether it is on for this user"
  slot :title, required: true
  slot :inner_block, required: true
  slot :button, required: true
  slot :tick, required: true
  slot :help, required: true

  defp lock_row(assigns) do
    ~H"""
    <section
      id={@id}
      aria-label={@label}
      tabindex="-1"
      phx-hook=".KeepFocus"
      class="grid grid-rows-[1fr_auto] relative h-42 max-sm:h-60 px-3 pt-3 pb-1 overflow-y-auto outline-none"
    >
      <div class="flex max-sm:flex-wrap items-start gap-x-3 gap-y-1">
        <span class={[
          "grid place-items-center size-11 shrink-0 rounded-lg border-2",
          if(@lit?,
            do: "border-primary bg-primary text-primary-content",
            else: "border-base-content/50"
          )
        ]}>
          <.icon name={@icon} class="size-6" />
        </span>
        <div class="flex-1 max-sm:basis-[calc(100%-4rem)] min-w-0">
          <p class="font-bold wrap-anywhere">{render_slot(@title)}</p>
          <p aria-live="polite">{render_slot(@inner_block)}</p>
        </div>
        <div class="max-sm:ml-14">{render_slot(@button)}</div>
      </div>
      {render_slot(@tick)}
      <%!-- In the corner, because beside the title it would move when that changes. --%>
      <div class="absolute bottom-3 right-3">{render_slot(@help)}</div>
    </section>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".KeepFocus">
      // The two buttons of a row take each other's place, and so the focus of whoever
      // pressed one.
      export default {
        mounted() {
          this.el.addEventListener("click", event => { this.pressed = event.target.closest("button") })
        },
        updated() {
          if (!this.pressed || this.pressed.isConnected) return
          this.pressed = null
          // Behind a question that is still open, it waits for the answer.
          const question = document.querySelector("dialog[open]")
          if (question) question.addEventListener("close", () => this.focus(), {once: true})
          else this.focus()
        },
        // Lock is disabled while the instance is off, and then the row itself gets it.
        focus() {
          const now = document.activeElement
          // Right after a question is closed its own button can still have it.
          if (now === document.body || now.closest("dialog:not([open])"))
            (this.el.querySelector("button:enabled:not([data-help], .help-box *)") || this.el).focus({preventScroll: true})
        }
      }
    </script>
    """
  end

  attr :id, :string, required: true
  attr :on?, :boolean, required: true
  attr :event, :string, required: true
  attr :value, :map, default: %{}
  attr :disabled, :boolean, required: true
  attr :target, :any, required: true
  slot :inner_block, required: true

  # Not an input: a browser would keep its own idea of the tick while it has the focus.
  defp tick(assigns) do
    ~H"""
    <label class="flex items-center gap-3 w-fit min-h-11 ml-14 max-[24rem]:ml-0 mr-10 has-enabled:cursor-pointer has-disabled:text-base-content/60">
      <button
        id={@id}
        type="button"
        role="checkbox"
        aria-checked={to_string(@on?)}
        phx-click={JS.push(@event, value: Map.put(@value, :on, !@on?), target: @target)}
        disabled={@disabled}
        class="checkbox checkbox-primary border-base-content/55"
      ></button> {render_slot(@inner_block)}
    </label>
    """
  end

  # A name is enough here. The full address is in its tooltip, and in an admin's question.
  defp lock_heading(:open), do: "Not locked"
  defp lock_heading({:own, _user}), do: "Locked by you"
  defp lock_heading({_whose, holder}), do: "Locked by #{holder_name(holder)}"

  defp holder_name(%{email: email}),
    do: if(DirectAdmin.email?(email), do: "an admin", else: User.name(email))

  defp lock_words(:open, false), do: "You can lock it once it is running."
  defp lock_words(:open, true), do: "Anyone can change it."
  defp lock_words({:own, _user}, _on?), do: "Only you or an admin can change it."

  defp lock_words({:shut, %{email: email} = holder}, _on?) do
    if DirectAdmin.email?(email),
      do: "Only an admin can change it.",
      else: "Only #{holder_name(holder)} or an admin can change it."
  end

  defp lock_words({:admin, _holder}, _on?),
    do: "You can still change it, because you are an admin."

  defp subscribe_words(%{subscribing?: true}), do: "One moment."
  defp subscribe_words(%{own?: true}), do: "Your lock includes the direct message."

  defp subscribe_words(%{subscription: nil}),
    do: "You won't get a direct message before it stops."

  defp subscribe_words(_subscribed), do: "You'll get a direct message before it stops."

  attr :said, :any, required: true, doc: "what happened, and what that means"
  attr :close, :string, required: true
  attr :level, :integer, required: true
  attr :target, :any, required: true

  defp outcome(assigns) do
    ~H"""
    <section id="outcome" class="[grid-area:1/1] min-w-0 pt-6">
      <div aria-live="polite" class="h-52 overflow-y-auto wrap-anywhere">
        <.dynamic_tag
          tag_name={"h#{@level}"}
          id="outcome-heading"
          tabindex="-1"
          phx-hook=".TakeFocus"
          class="text-xl font-bold outline-none"
        >
          {elem(@said, 0)}
        </.dynamic_tag>
        <p class="mt-3">{elem(@said, 1)}</p>
      </div>
      <div class="flex flex-wrap gap-3">
        <button
          id="back-to-choices"
          type="button"
          phx-click="back"
          phx-target={@target}
          class="btn btn-plain settle"
        >
          Back to the choices
        </button>
        <.link :if={@close} id="close-panel" patch={@close} class="btn btn-plain settle">Close</.link>
      </div>
    </section>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".TakeFocus">
      // Not from someone who is typing somewhere else by now.
      export default {
        mounted() {
          const now = document.activeElement
          if (now && now !== document.body && !now.closest("[data-controls]")) return
          this.el.focus({preventScroll: true})
          // Up to the name and the state, which say what the instance is doing now.
          const controls = this.el.closest("[data-controls]")
          const panel = this.el.closest("aside")
          if (panel) panel.scrollTop = 0
          if (controls.getBoundingClientRect().top < 0) controls.scrollIntoView()
        }
      }
    </script>
    """
  end

  attr :value, :string, required: true
  attr :picked, :string, required: true
  attr :disabled, :boolean, default: false
  attr :shut?, :boolean, default: false, doc: "someone else's lock keeps this user out"
  slot :title, required: true
  slot :help
  slot :button
  slot :inner_block, required: true

  # A click anywhere in the row picks it: the label's `after` covers the row, and
  # the controls lie on top of that.
  defp choice(assigns) do
    ~H"""
    <div class={
      [
        @shut? && "shut",
        # The others are in a group that keeps them apart.
        @value == "follow" && "mt-2",
        "choice relative flex items-center gap-x-3 gap-y-1 px-3 py-2 rounded-lg border-2",
        case @value do
          "until" -> "flex-wrap"
          # Room for the longest words about a schedule, which can change by themselves.
          "follow" -> "flex-wrap content-start h-38 max-sm:h-52 overflow-y-auto"
          _other -> "min-h-18 max-sm:flex-wrap"
        end,
        if(@value == @picked,
          do: "border-primary bg-primary/12",
          else: "border-base-content/50"
        )
      ]
    }>
      <label class={[
        "flex items-center gap-3 min-h-11 shrink-0 after:absolute after:inset-0",
        if(@value == "follow", do: "-mr-1", else: "w-46"),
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
      {render_slot(@help)}
      <div :if={@button != []} class="relative z-10 ml-auto">{render_slot(@button)}</div>
      <div class={[
        "flex items-center gap-x-2 min-w-0",
        @value in ~w(hours until) && "relative z-10",
        @value == "until" && "flex-wrap gap-y-2 pl-9 sm:max-xl:pl-0",
        @value == "follow" && "w-full flex-wrap pl-9"
      ]}>
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end
end
