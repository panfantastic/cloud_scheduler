defmodule CloudSchedulerWeb.SettingsLive do
  @moduledoc """
  The settings that can be changed while the app runs. Only for the people in
  `ACCOUNT_ADMIN_EMAILS`. SPEC.md, section 8.
  """
  use CloudSchedulerWeb, :live_view

  import CloudSchedulerWeb.SlackChannel
  import CloudSchedulerWeb.ZoneField

  on_mount {CloudSchedulerWeb.SignIn, {:account_admin, "/settings"}}

  alias CloudScheduler.{AlertChannels, Clock, Configuration, Inventory, Settings}
  alias CloudScheduler.Configuration.Rules
  alias CloudScheduler.Inventory.ListLayout
  alias CloudSchedulerWeb.{Older, Times, Viewer, Zones}

  # In the order of the page: a label, and what it is for.
  @fields [
    default_run_minutes:
      {"How long a start lasts",
       "When nobody chooses. Also for instances that are started outside the app."},
    warn_minutes:
      {"Warn this long before a stop",
       "In the Slack channels. People choose the time of their own messages on Account."},
    quiet_poll_minutes:
      {"Ask AWS after hearing nothing for",
       "Shorter shows changes made in AWS sooner. At most half the warning time."},
    full_poll_minutes:
      {"Ask AWS at least every", "Even when events arrive, in case one was missed."},
    action_first_wait_minutes:
      {"Try a start or stop again after", "Each wait after that is twice as long."},
    action_give_up_minutes:
      {"Give up on a start or stop after", "Then the instance shows an error."},
    event_log_days:
      {"Keep events for", "In the event log of each account. Older ones are deleted."},
    run_history_days:
      {"Keep history for",
       "The runs of each instance, with what was done to them, after they end. Older ones are deleted."}
  ]

  # Fewer of these delete something, so they are asked about. Each has the name under which
  # the number that someone said yes to comes back.
  @days [event_log_days: "days", run_history_days: "run_days"]

  @zone_label "Fallback time zone"

  # It has a form and a Save of its own.
  @slack [:default_slack_channel, :channel_tag_key, :silence_tag_key]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Inventory.subscribe()
      Viewer.every_minute()
    end

    current = Configuration.current()

    {:ok,
     assign(socket,
       page_title: "Settings",
       fields: @fields,
       zone_label: @zone_label,
       # As they were when they were last looked at, and with what is typed.
       current: current,
       form: current,
       arrangement: Settings.list_layout(),
       message: nil,
       slack_message: nil,
       mixed_tags: Configuration.mixed_channel_tags(),
       settled?: false,
       history: Older.again(&Configuration.history/1, nil)
     )}
  end

  @impl true
  def handle_event("change", %{"_target" => [field | _]} = params, socket) do
    # Only the field that was changed: the browser can still show an old value in others.
    form =
      Map.new(socket.assigns.form, fn {name, text} ->
        {name, if(to_string(name) == field, do: text(params[field]), else: text)}
      end)

    {:noreply, assign(socket, form: form, message: nil, slack_message: nil)}
  end

  # After a lost connection the browser sends everything that it still shows. Someone
  # typed only what differs from the value that was in use then.
  def handle_event("recover", params, socket) do
    form =
      Map.new(socket.assigns.form, fn {name, now} ->
        shown = text(params[to_string(name)])
        {name, if(shown == text(params["then"][to_string(name)]), do: now, else: shown)}
      end)

    {:noreply, assign(socket, form: form)}
  end

  def handle_event("older", _params, socket),
    do:
      {:noreply,
       update(socket, :history, fn shown -> Older.more(&Configuration.history/1, shown) end)}

  # It comes with the numbers that someone said yes to, when those delete something. The page
  # can't decide whether to ask: a quick click comes before it knows what was typed.
  def handle_event("save", params, socket) do
    %{form: form} = socket.assigns

    if Enum.any?(fewer_days(socket.assigns), &(params[@days[&1]] != form[&1])),
      do:
        {:noreply, push_event(socket, "confirm:ask", %{id: "days-modal", from: "save-settings"})},
      else: {:noreply, save(socket, others(socket.assigns), :message)}
  end

  # The change is broadcast, and then the notice goes.
  def handle_event("no_channel_tag", _params, socket) do
    case Configuration.use_no_channel_tag(socket.assigns.current_user) do
      {:error, :forbidden} -> {:noreply, redirect(socket, to: ~p"/settings")}
      _done -> {:noreply, socket}
    end
  end

  def handle_event("save_slack", _params, socket),
    do: {:noreply, save(socket, slack(socket.assigns), :slack_message)}

  # What is typed in the other form stays there.
  defp save(socket, changes, message) do
    left = Map.drop(changes(socket.assigns), Map.keys(changes))

    case changes != %{} && Configuration.change(changes, socket.assigns.current_user) do
      :ok ->
        current = Configuration.current()

        assign(socket,
          current: current,
          form: Map.merge(current, left),
          history: Older.again(&Configuration.history/1, socket.assigns.history)
        )
        |> assign(message, "Saved. This counts from now.")

      {:error, :forbidden} ->
        redirect(socket, to: ~p"/settings")

      # The page says what is wrong, or that nothing has changed.
      _nothing_saved ->
        socket
    end
  end

  @impl true
  def handle_info(news, socket) when news in [:inventory_changed, :minute] do
    current = Configuration.current()

    # What someone has typed stays, and the rest follows what others save.
    form = Map.merge(current, changes(socket.assigns))

    {:noreply,
     assign(socket,
       current: current,
       form: form,
       arrangement: Settings.list_layout(),
       settled?: Configuration.mixed_channel_tags() == nil,
       history: Older.again(&Configuration.history/1, socket.assigns.history),
       now: Clock.now()
     )}
  end

  defp text(value) when is_binary(value), do: value
  defp text(_value), do: ""

  defp changes(%{form: form, current: current}),
    do: Map.filter(form, fn {name, text} -> kept(name, text) != current[name] end)

  defp slack_names, do: @slack
  defp slack(assigns), do: Map.take(changes(assigns), @slack)
  defp others(assigns), do: Map.drop(changes(assigns), @slack)

  defp kept(:default_slack_channel, text), do: AlertChannels.clean(text) || ""
  defp kept(_name, text), do: String.trim(text)

  defp who(%{changed_by: nil, name: :list_layout}),
    do: "From the accounts' own grouping, by an update of the app"

  defp who(%{changed_by: nil}), do: "From the accounts, by an update of the app"
  defp who(%{changed_by: user}), do: user.email

  defp label(:list_layout), do: "Instances list"
  defp label(:default_timezone), do: @zone_label
  defp label(:default_slack_channel), do: "Default Slack channel"
  defp label(:channel_tag_key), do: "Tag that names a Slack channel"
  defp label(:silence_tag_key), do: "Tag that silences an instance"
  defp label(name), do: @fields |> Keyword.fetch!(name) |> elem(0)

  defp from_to(%{name: :list_layout, value: value}) do
    {:ok, layout} = ListLayout.decode(value)
    layout |> ListLayout.describe() |> Enum.join(" ")
  end

  defp from_to(%{name: :default_timezone} = change), do: "#{change.old_value} to #{change.value}"

  # Nobody chose between the accounts' different ones, or chose none of them.
  defp from_to(%{name: :channel_tag_key, value: "", old_value: ""}), do: "none"

  defp from_to(%{name: name} = change) when name in @slack,
    do: "#{or_none(change.old_value)} to #{or_none(change.value)}"

  defp from_to(change), do: "#{change.old_value} to #{change.value} #{unit(change.name)}"

  defp or_none(""), do: "none"
  defp or_none(text), do: text

  defp unit(name) when name in [:event_log_days, :run_history_days], do: "days"
  defp unit(_name), do: "minutes"

  # Those that delete something, which can't be undone.
  defp fewer_days(%{form: form, current: current} = assigns) do
    if Configuration.errors(others(assigns)) == %{} do
      for {name, _param} <- @days,
          String.to_integer(String.trim(form[name])) < String.to_integer(current[name]),
          do: name
    else
      []
    end
  end

  defp delete_title([:run_history_days]), do: "Delete older history?"
  defp delete_title([_events, _history]), do: "Delete older events and history?"
  defp delete_title(_events), do: "Delete older events?"

  defp said_yes(form), do: Map.new(@days, fn {name, param} -> {param, form[name]} end)

  # Why there is nothing to save, or nil.
  defp why_not(changes, _errors) when changes == %{}, do: "No changes to save."
  defp why_not(_changes, errors) when errors == %{}, do: nil
  defp why_not(_changes, _errors), do: "Put right what is marked, and then save."

  defp zones(form), do: Enum.uniq([form.default_timezone, "Etc/UTC" | Zones.all()])

  @impl true
  def render(assigns) do
    changes = others(assigns)
    errors = Configuration.errors(changes)
    slack = slack(assigns)
    slack_errors = Map.take(Configuration.errors(slack), @slack)

    assigns =
      assign(assigns,
        errors: errors,
        why_not: why_not(changes, errors),
        fewer: fewer_days(assigns),
        slack_errors: slack_errors,
        slack_why_not: why_not(slack, slack_errors)
      )

    ~H"""
    <Layouts.app page={:settings} flash={@flash} current_user={@current_user}>
      <h1 class="text-2xl font-bold">Settings</h1>
      <section
        aria-labelledby="slack-heading"
        class="surface max-w-3xl rounded-lg border-2 border-base-content/50 p-4"
      >
        <h2 id="slack-heading" class="text-lg font-bold">Slack</h2>
        <.mixed_tags_notice tags={@mixed_tags} settled?={@settled?}>
          <p>Type the one to use under <b>Tag that names a Slack channel</b>, and save.</p>
          <button type="button" id="no-channel-tag" phx-click="no_channel_tag" class="btn btn-plain">
            Use no tag
          </button>
        </.mixed_tags_notice>
        <form id="slack" phx-change="change" phx-auto-recover="recover" class="mt-3">
          <input
            :for={name <- slack_names()}
            type="hidden"
            name={"then[#{name}]"}
            value={@current[name]}
          />
          <%!-- Enter does nothing, as below. --%>
          <button type="submit" disabled hidden></button>
          <.channel_field
            id="default_slack_channel"
            name="default_slack_channel"
            value={@form.default_slack_channel}
            label="Default channel"
            error={@slack_errors[:default_slack_channel]}
            phx-debounce="300"
          >
            Gets the alerts from every provider account, unless the account overrides it.
          </.channel_field>
          <div class="mt-4">
            <.channel_field
              id="channel_tag_key"
              name="channel_tag_key"
              value={@form.channel_tag_key}
              label="Tag that names a Slack channel"
              error={@slack_errors[:channel_tag_key]}
              mistake={Rules.no_tag_key()}
              phx-debounce="300"
            >
              The key of an AWS tag. If an instance has it, the channel in it is used in place of the
              account's specific channel.
            </.channel_field>
          </div>
          <div class="mt-4">
            <.channel_field
              id="silence_tag_key"
              name="silence_tag_key"
              value={@form.silence_tag_key}
              label="Tag that silences an instance"
              error={@slack_errors[:silence_tag_key]}
              mistake={Rules.no_tag_key()}
              phx-debounce="300"
            >
              The key of an AWS tag. An instance that has it set to {hd(Settings.managed_tag_values())} sends no alerts to
              channels. Whoever locks it or subscribes to it still gets their direct message.
            </.channel_field>
          </div>
        </form>
        <div class="flex flex-wrap items-center gap-3 mt-5">
          <button
            id="save-slack"
            type="button"
            phx-click="save_slack"
            disabled={@slack_why_not != nil}
            class="btn btn-primary w-28"
          >
            Save<span class="sr-only"> the Slack settings</span>
          </button>
          <p
            id="slack-saved"
            aria-live="polite"
            class="min-h-7 max-sm:min-h-14 max-sm:w-full font-bold"
          >
            {@slack_message || @slack_why_not || "Not saved yet."}
          </p>
        </div>
      </section>
      <section
        id="list-summary"
        aria-labelledby="list-heading"
        class="surface max-w-3xl flex items-center justify-between gap-4 rounded-lg border-2 border-base-content/50 p-4"
      >
        <div class="wrap-anywhere">
          <h2 id="list-heading" class="font-bold">Instances list</h2>
          <p :for={line <- ListLayout.describe(@arrangement)}>{line}</p>
        </div>
        <.link navigate={~p"/settings/list"} class="btn btn-plain">
          Edit<span class="sr-only"> how the list is arranged</span>
        </.link>
      </section>
      <p>Runs and schedules that are already there keep their times.</p>

      <form id="settings" phx-change="change" phx-auto-recover="recover" class="max-w-3xl">
        <input
          :for={{name, value} <- Map.drop(@current, slack_names())}
          type="hidden"
          name={"then[#{name}]"}
          value={value}
        />
        <%!-- Enter presses the first submit button, so this makes it do nothing. --%>
        <button type="submit" disabled hidden></button>
        <div :for={{name, {label, help}} <- @fields} class="mt-4">
          <label for={name} class="font-bold">{label}</label>
          <p id={"help-#{name}"}>{help}</p>
          <div class="flex flex-wrap items-center gap-x-3 mt-1">
            <input
              id={name}
              type="text"
              inputmode="numeric"
              name={name}
              value={@form[name]}
              phx-debounce="300"
              autocomplete="off"
              aria-describedby={"help-#{name} error-#{name}"}
              class="input w-28"
            />
            <span>{unit(name)}</span>
          </div>
          <.wrong name={name} error={@errors[name]} />
        </div>
        <div class="mt-4">
          <label for="default_timezone" class="font-bold">{@zone_label}</label>
          <p id="help-default_timezone">
            A new schedule starts out with the local time of its instance's AWS region. This one is
            used if the app doesn't know that region, also in messages on Slack.
          </p>
          <.zone_field
            id="default_timezone"
            name="default_timezone"
            value={@form.default_timezone}
            zones={zones(@form)}
            aria-describedby="help-default_timezone error-default_timezone"
            class="w-72 mt-1"
          />
          <.wrong name={:default_timezone} error={@errors[:default_timezone]} />
        </div>
      </form>

      <div>
        <button
          id="save-settings"
          type="button"
          phx-click="save"
          disabled={@why_not != nil}
          class="btn btn-primary w-44"
        >
          Save settings
        </button>
        <.confirm_modal
          id="days-modal"
          title={delete_title(@fewer)}
          confirm="Save and delete"
          on_confirm={JS.push("save", value: said_yes(@form))}
        >
          <p :if={@fewer != [:run_history_days]}>
            Events are kept for {@form.event_log_days} days instead of {@current.event_log_days}. In
            every account, older ones are deleted within about a minute, and can't be brought back.
          </p>
          <p :if={:run_history_days in @fewer}>
            History is kept for {@form.run_history_days} days instead of {@current.run_history_days}.
            For every instance, runs that ended before that are deleted within about a minute, and
            can't be brought back.
          </p>
        </.confirm_modal>
        <p id="saved" aria-live="polite" class="min-h-7 max-sm:min-h-14 mt-2 font-bold">
          {@message || @why_not}
        </p>
      </div>

      <section class="pt-6">
        <h2 class="text-lg font-bold">Changes</h2>
        <p :if={@history.items == []}>Nobody has changed anything here yet.</p>
        <ul id="changes" class="mt-2 space-y-3">
          <li :for={change <- @history.items} class="border-l-2 border-base-300 pl-4">
            <p class="font-bold">{label(change.name)}: {from_to(change)}</p>
            <p>{who(change)}, {Times.phrase(change.changed_at, @now, @timezone)}</p>
          </li>
        </ul>
        <button
          :if={@history.more?}
          id="show-older"
          type="button"
          phx-click="older"
          class="btn btn-plain mt-4"
        >
          Show older changes
        </button>
      </section>

      <p id="version" class="pt-6">Version {Application.spec(:cloud_scheduler, :vsn)}</p>
    </Layouts.app>
    """
  end

  attr :name, :atom, required: true
  attr :error, :string, default: nil

  # Room for a mistake, so that nothing moves when there is one.
  defp wrong(assigns) do
    ~H"""
    <p id={"error-#{@name}"} aria-live="polite" class="min-h-7 max-sm:min-h-14 text-error">
      {@error}
    </p>
    """
  end
end
