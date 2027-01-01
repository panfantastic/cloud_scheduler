defmodule CloudSchedulerWeb.AccountsLive do
  @moduledoc """
  The cloud accounts, how reading each region is going, and their settings. Only
  for the people in `ACCOUNT_ADMIN_EMAILS`.
  """
  use CloudSchedulerWeb, :live_view

  import CloudSchedulerWeb.Help
  import CloudSchedulerWeb.SlackChannel

  on_mount {CloudSchedulerWeb.SignIn, {:account_admin, "/accounts"}}

  alias CloudScheduler.{AlertChannels, Clock, Inventory, Settings}
  alias CloudSchedulerWeb.Times
  alias CloudScheduler.Inventory.{AccessCheck, AccountSwitch, Checks, CloudAccount}

  @unfinished "The check didn't finish. Try again. If this lasts, look in the app's log."
  @changed "Someone else has changed this account. Press Cancel, and edit it as it is now."

  @fields ~w(name account_ref role_arn sts_external_id regions event_queue_name slack_tag_key
             specific_slack_channel override_default_channel)a

  # Typed as text with commas between.
  @lists ["regions"]

  @reached [:name, :account_ref, :role_arn, :sts_external_id, :regions, :event_queue_name]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Inventory.subscribe()

    {:ok,
     assign(socket,
       page_title: "Provider accounts",
       accounts: Inventory.list_kept_accounts!(),
       checking: Checks.running(),
       checked: %{},
       still_off: %{},
       default_channel: Settings.default_slack_channel()
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    # Leaving the form also leaves a save that is still being checked.
    socket = socket |> cancel_async(:access) |> assign(saving: nil, refused: [])
    {:noreply, open(socket, socket.assigns.live_action, params)}
  end

  defp open(socket, :index, _params), do: assign(socket, account: nil, form: nil)

  defp open(socket, :new, _params) do
    form = new_form()
    assign(socket, account: nil, form: form, start: shown(form))
  end

  defp open(socket, :edit, %{"id" => id}) do
    account = Inventory.get_account!(id)
    form = to_form(AshPhoenix.Form.for_update(account, :update, prepare_params: &split_lists/2))

    # Someone may have removed it a moment ago.
    if account.status == :removed,
      do: push_patch(assign(socket, account: nil, form: nil), to: ~p"/accounts"),
      else:
        assign(socket,
          account: account,
          form: form,
          start: shown(form),
          due_to_stop: AccountSwitch.due_to_stop(account)
        )
  end

  @impl true
  def handle_event("validate", %{"form" => params}, socket) do
    {:noreply, assign(socket, :form, AshPhoenix.Form.validate(socket.assigns.form, params))}
  end

  def handle_event("save", %{"form" => params}, socket) do
    # For a new account, from the start each time: the number can be another one now.
    form = if socket.assigns.account, do: socket.assigns.form, else: new_form()
    form = form |> AshPhoenix.Form.validate(params) |> removed_before(params)

    cond do
      socket.assigns.saving ->
        {:noreply, socket}

      changed_meanwhile?(socket.assigns.account || form.source.data) ->
        {:noreply, assign(socket, refused: [@changed])}

      form.source.valid? ->
        account = socket.assigns.account
        typed = typed(form)
        this = make_ref()

        {:noreply,
         socket
         |> assign(form: form, saving: this, refused: [])
         |> start_async(:access, fn -> {this, AccessCheck.run(account, typed), params} end)}

      # Only to show what is wrong.
      true ->
        {:noreply, socket |> assign(form: form, refused: []) |> submit(params)}
    end
  end

  def handle_event("switch_off", _params, socket) do
    {:noreply, left(socket, AccountSwitch.off(socket.assigns.account))}
  end

  def handle_event("remove", _params, socket) do
    {:noreply, left(socket, AccountSwitch.remove(socket.assigns.account))}
  end

  def handle_event("switch_on", %{"id" => id}, socket) do
    case Enum.find(socket.assigns.accounts, &(&1.id == id and &1.status == :off)) do
      nil ->
        {:noreply, socket}

      account ->
        {:noreply,
         socket
         |> update(:still_off, &Map.put(&1, id, :checking))
         |> start_async({:on, id}, fn -> AccessCheck.run(nil, Map.take(account, @reached)) end)}
    end
  end

  def handle_event("check_all", _params, socket),
    do: {:noreply, check(socket, socket.assigns.accounts)}

  def handle_event("check", %{"id" => id}, socket),
    do: {:noreply, check(socket, Enum.filter(socket.assigns.accounts, &(&1.id == id)))}

  @impl true
  def handle_async({:on, id}, result, socket) do
    account = Inventory.get_account!(id)

    lines =
      case result do
        {:ok, :ok} -> []
        {:ok, {:error, lines}} -> lines
        {:exit, _logged} -> [@unfinished]
      end

    # Someone may have removed it, or switched it on, while this was being checked.
    if lines == [] and account.status == :off, do: AccountSwitch.on(account)

    {:noreply,
     socket
     |> update(:still_off, &if(lines == [], do: Map.delete(&1, id), else: Map.put(&1, id, lines)))
     |> assign(accounts: Inventory.list_kept_accounts!(), checking: Checks.running())}
  end

  def handle_async(:access, {:ok, {this, result, params}}, %{assigns: %{saving: this}} = socket) do
    socket = assign(socket, :saving, nil)

    case result do
      {:error, lines} ->
        {:noreply, assign(socket, :refused, lines)}

      :ok ->
        if changed_meanwhile?(socket.assigns.account || socket.assigns.form.source.data),
          do: {:noreply, assign(socket, :refused, [@changed])},
          else: {:noreply, submit(socket, params)}
    end
  end

  # The form was left while this was being checked.
  def handle_async(:access, {:ok, _left}, socket), do: {:noreply, socket}
  def handle_async(:access, {:exit, {:shutdown, :cancel}}, socket), do: {:noreply, socket}

  def handle_async(:access, {:exit, _logged}, socket) do
    {:noreply, assign(socket, saving: nil, refused: [@unfinished])}
  end

  # Then what was checked wouldn't be what is stored.
  defp changed_meanwhile?(nil), do: false

  defp changed_meanwhile?(account) do
    values = &Map.take(&1, [:status | Ash.Resource.Info.action(CloudAccount, :update).accept])
    values.(Inventory.get_account!(account.id)) != values.(account)
  end

  # The history is tidied for an account that is off or removed too.
  defp back,
    do:
      ", with the schedules and history it had before, except runs that ended over #{days()} ago"

  defp days do
    case Settings.run_history_days() do
      1 -> "1 day"
      n -> "#{n} days"
    end
  end

  defp submit(socket, params) do
    case AshPhoenix.Form.submit(socket.assigns.form, params: params) do
      {:ok, account} ->
        again = if socket.assigns.form.source.source.action.name == :restore, do: back(), else: ""

        socket
        |> put_flash(:info, "#{account.name} is saved#{again}.")
        |> check([account], :again)
        |> to_list()

      {:error, form} ->
        assign(socket, :form, form)
    end
  end

  defp left(socket, %{name: name, status: status}) do
    words = if status == :removed, do: "removed", else: "switched off"
    socket |> put_flash(:info, "#{name} is #{words}.") |> to_list()
  end

  defp new_form do
    CloudAccount
    |> AshPhoenix.Form.for_create(:create, prepare_params: &split_lists/2)
    |> to_form()
  end

  defp to_list(socket), do: push_patch(socket, to: ~p"/accounts")

  # An account that was removed is still there, with its history. Adding it takes it up again.
  defp removed_before(
         %{source: %{source: %{action: %{name: :create}} = changeset}} = form,
         params
       ) do
    ref = Ash.Changeset.get_attribute(changeset, :account_ref)

    case ref && Inventory.get_account_by_ref!(ref) do
      %{status: :removed} = account ->
        account
        |> AshPhoenix.Form.for_update(:restore, prepare_params: &split_lists/2)
        |> to_form()
        |> AshPhoenix.Form.validate(params)

      _other ->
        form
    end
  end

  defp removed_before(form, _params), do: form

  # The values as the account would have them.
  defp typed(form) do
    changeset = form.source.source

    Map.new(@reached, &{&1, Ash.Changeset.get_attribute(changeset, &1)})
  end

  # They count as being checked from now, even if one is over before this looks again.
  defp check(socket, accounts, again \\ nil) do
    accounts = Enum.filter(accounts, &(&1.status == :on))
    if again, do: Checks.start(accounts, again), else: Checks.start(accounts)
    ids = Enum.map(accounts, & &1.id)

    socket
    |> update(:checking, &Enum.uniq(&1 ++ ids))
    |> update(:checked, &Map.drop(&1, ids))
  end

  @impl true
  def handle_info(:inventory_changed, socket) do
    # In this order, so that what a finished check has found is there.
    running = Checks.running()
    broken = Checks.broken()
    accounts = Inventory.list_kept_accounts!()

    results =
      for account <- accounts,
          account.id in (socket.assigns.checking -- running),
          into: %{},
          do: {account.id, result(account, account.id in broken, socket.assigns.timezone)}

    {:noreply,
     socket
     |> assign(accounts: accounts, checking: running)
     |> assign(default_channel: Settings.default_slack_channel())
     |> count_again()
     |> update(:checked, &(&1 |> Map.merge(results) |> Map.drop(running)))}
  end

  # What the questions say about the account that is open.
  defp count_again(%{assigns: %{account: nil}} = socket), do: socket

  defp count_again(%{assigns: %{account: account}} = socket),
    do: assign(socket, :due_to_stop, AccountSwitch.due_to_stop(account))

  defp result(_account, true, _timezone),
    do: "The check didn't finish. Try again. If this lasts, look in the app's log."

  defp result(account, false, timezone) do
    time = Clock.now() |> DateTime.shift_zone!(timezone) |> Calendar.strftime("%H:%M")

    case for(%{error: error} = region when error != nil <- regions(account), do: region.region) do
      [] -> "Checked at #{time}. Every region answered."
      failed -> "Checked at #{time}. Can't read #{joined(failed)}. The reason is below."
    end
  end

  defp split_lists(params, _phase) do
    Enum.reduce(@lists, params, fn key, params ->
      case params do
        %{^key => text} when is_binary(text) ->
          %{params | key => split(text)}

        _ ->
          params
      end
    end)
  end

  # What the fields say, to tell whether anything has changed since the form was opened.
  defp shown(form) do
    Map.new(@fields, fn field ->
      {field, shown(field, form[field].value)}
    end)
  end

  defp shown(:regions, value), do: split(joined(value) || "")
  defp shown(:specific_slack_channel, value), do: AlertChannels.clean(value)
  defp shown(:override_default_channel, value), do: on?(value)
  defp shown(_field, value), do: String.trim("#{value}")

  defp on?(value), do: Phoenix.HTML.Form.normalize_value("checkbox", value)

  # Tag keys can have spaces in them.
  defp split(text) do
    text |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
  end

  # A region that hasn't been read yet has no status.
  defp regions(account) do
    for region <- account.regions do
      status = Enum.find(account.region_statuses, &(&1.region == region)) || %{}
      {at, source} = last_update(status)

      %{
        region: region,
        at: at,
        source: source,
        error: Map.get(status, :last_error),
        queue_error: queue_error(account, status)
      }
    end
  end

  # An error may be left over from a queue that nobody wants any more.
  defp queue_error(%{event_queue_name: name}, %{queue_error: error})
       when name != nil and error != nil,
       do: String.trim_trailing(error, ".")

  defp queue_error(_account, _status), do: nil

  # When the app last heard from AWS, and how.
  defp last_update(status) do
    case {Map.get(status, :last_event_at), Map.get(status, :last_polled_at)} do
      {nil, nil} ->
        {nil, nil}

      {event, polled} ->
        if polled == nil or (event != nil and not DateTime.before?(event, polled)),
          do: {event, "EventBridge"},
          else: {polled, if(status.last_error, do: "Polling failed", else: "Polling")}
    end
  end

  defp left_on([]), do: "Nothing there is due to stop."

  defp left_on(instances) do
    names = Enum.map(instances, &(&1.name || &1.external_id))

    shown =
      if length(names) > 6,
        do: Enum.take(names, 5) ++ ["and #{length(names) - 5} more"],
        else: names

    "Nothing will stop these any more: #{Enum.join(shown, ", ")}."
  end

  defp own_channel(account), do: AlertChannels.clean(account.specific_slack_channel)

  # Only once someone has been in the field.
  defp mistake(field) do
    if used_input?(field) and field.errors != [], do: translate_error(hd(field.errors))
  end

  defp joined(value) when is_list(value), do: Enum.join(value, ", ")
  defp joined(value), do: value

  @impl true
  def render(%{live_action: :index} = assigns) do
    ~H"""
    <Layouts.app page={:accounts} flash={@flash} current_user={@current_user}>
      <div class="flex items-center justify-between">
        <h1 class="text-2xl font-semibold">Provider accounts</h1>
        <div class="flex flex-wrap gap-3">
          <button
            :if={Enum.any?(@accounts, &(&1.status == :on))}
            id="check-all"
            type="button"
            phx-click="check_all"
            class="btn btn-plain"
          >
            Check all
          </button>
          <.button variant="primary" patch={~p"/accounts/new"}>Add account</.button>
        </div>
      </div>

      <p :if={@accounts == []} class="text-base-content/70">No accounts yet.</p>

      <section
        :for={account <- @accounts}
        data-account={account.account_ref}
        class="border border-base-300 rounded-lg p-4 space-y-3"
      >
        <div class="flex items-start justify-between">
          <div>
            <h2 class="text-lg font-semibold">{account.name}</h2>
            <p class="text-sm text-base-content/70">
              {String.upcase(to_string(account.provider))} {account.account_ref}
            </p>
          </div>
          <div class="flex items-center gap-3">
            <button
              :if={account.status == :off}
              id={"on-#{account.id}"}
              type="button"
              phx-click="switch_on"
              phx-value-id={account.id}
              disabled={@still_off[account.id] == :checking}
              class="btn btn-plain w-36"
            >
              {if @still_off[account.id] == :checking, do: "Checking…", else: "Switch on"}
              <span class="sr-only">{account.name}</span>
            </button>
            <button
              :if={account.status == :on}
              id={"check-#{account.id}"}
              type="button"
              data-role="check"
              phx-click="check"
              phx-value-id={account.id}
              class="btn btn-plain w-36"
            >
              {if account.id in @checking, do: "Checking…", else: "Check"}
              <span class="sr-only">{account.name}</span>
            </button>
            <.link navigate={~p"/accounts/#{account.id}/events"} class="btn btn-plain">
              Events <span class="sr-only">of {account.name}</span>
            </.link>
            <.link
              patch={~p"/accounts/#{account.id}/edit"}
              class="btn btn-plain"
            >
              Edit <span class="sr-only">{account.name}</span>
            </.link>
          </div>
        </div>
        <%!-- Room for how a check went, and below for a long error, so that nothing moves. --%>
        <p
          :if={account.status == :on}
          data-role="checked"
          aria-live="polite"
          class="h-7 overflow-y-auto"
        >
          {@checked[account.id]}
        </p>

        <.routes_notice
          :if={account.status == :on and own_channel(account) == nil and Settings.slack_bot_token()}
          account={account}
          default={@default_channel}
        />

        <dl class="grid sm:grid-cols-[12rem_1fr] gap-x-4 gap-y-1 text-sm">
          <.detail label="Role" value={account.role_arn} />
          <.detail label="STS external ID" value={account.sts_external_id} />
          <.detail
            label="Event queue"
            value={account.event_queue_name && "#{account.event_queue_name}, in every region"}
          />
          <.detail label="Slack channel tag" value={account.slack_tag_key} />
          <.detail label="Specific channel" value={account.specific_slack_channel} />
          <.detail
            label="Default channel"
            value={
              if account.override_default_channel, do: "Overridden, so it gets no alerts from here"
            }
          />
        </dl>

        <%!-- Room for why it can't be switched on. --%>
        <div
          :if={account.status == :off}
          data-role="off"
          aria-live="polite"
          class="h-36 overflow-y-auto space-y-2"
        >
          <p>
            <b>Switched off.</b>
            The scheduler does nothing in this account. Once it is switched on, every managed
            instance that is running there gets a stop time, {Times.length_words(
              Settings.default_run_minutes()
            )} from then.
          </p>
          <div :if={is_list(@still_off[account.id])} class="text-error">
            <p class="font-bold">It is still switched off.</p>
            <p :for={line <- @still_off[account.id]} class="wrap-anywhere">{line}</p>
          </div>
        </div>

        <div :if={account.status == :on} class="overflow-x-auto">
          <table class="table table-fixed min-w-4xl [&_tr]:text-base">
            <thead>
              <tr>
                <th class="w-36">Region</th>
                <th class="w-60">Last update</th>
                <th class="w-40">How</th>
                <th>Last error</th>
              </tr>
            </thead>
            <tbody>
              <tr
                :for={region <- regions(account)}
                data-region={region.region}
              >
                <td>{region.region}</td>
                <td data-role="update">
                  <.time id={"update-#{account.id}-#{region.region}"} at={region.at} />
                </td>
                <td data-role="source">{region.source}</td>
                <td data-role="error" class="text-error whitespace-normal break-words">
                  <div class="h-18 flex overflow-y-auto">
                    <div class="my-auto">
                      <p>{region.error}</p>
                      <p :if={region.queue_error}>
                        Can't read the event queue: {region.queue_error}. Polling carries on.
                      </p>
                    </div>
                  </div>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </section>
    </Layouts.app>
    """
  end

  def render(assigns) do
    assigns =
      assign(assigns,
        changed?: shown(assigns.form) != assigns.start,
        override?: on?(assigns.form[:override_default_channel].value),
        shown_name: if(assigns.account, do: assigns.account.name, else: "this account")
      )

    ~H"""
    <Layouts.app page={:accounts} flash={@flash} current_user={@current_user}>
      <div class="flex flex-wrap items-center justify-between gap-3">
        <h1 class="text-2xl font-semibold">
          {if @account, do: "Edit #{@account.name}", else: "Add account"}
        </h1>
        <div :if={@account} class="flex gap-3">
          <button
            :if={@account.status == :on}
            type="button"
            phx-click={ask("off-modal")}
            class="btn btn-plain"
          >
            Switch off
          </button>
          <.trash_button
            id="remove-account"
            label="Remove this account"
            phx-click={ask("remove-modal")}
          />
        </div>
      </div>

      <.confirm_modal
        :if={@account && @account.status == :on}
        id="off-modal"
        title={"Switch off #{@account.name} now?"}
        confirm={"Switch off #{@account.name}"}
        on_confirm={JS.push("switch_off")}
      >
        The scheduler will do nothing in this account until it is switched on again. {left_on(
          @due_to_stop
        )} Its schedules are kept. Runs in its history are deleted {days()} after they end, as always.
      </.confirm_modal>
      <.confirm_modal
        :if={@account}
        id="remove-modal"
        title={"Remove #{@account.name} now?"}
        confirm={"Remove #{@account.name}"}
        on_confirm={JS.push("remove")}
      >
        The scheduler will do nothing more in this account. {left_on(@due_to_stop)} Its schedules and
        history come back if you add the same account number again, except runs that ended over {days()} before that.
      </.confirm_modal>

      <.form
        for={@form}
        id="account-form"
        phx-change="validate"
        phx-submit="save"
        class="max-w-xl [&_.label]:text-base [&_.label]:whitespace-normal"
      >
        <%!-- What is being checked is what gets saved. --%>
        <div inert={@saving != nil}>
          <.input field={@form[:name]} label="Name" />
          <.input field={@form[:account_ref]} label="AWS account number" inputmode="numeric" />
          <.input
            field={@form[:role_arn]}
            label="Role ARN"
            placeholder="arn:aws:iam::123456789012:role/scheduler"
          >
            <:help>
              <.help id="help-role" about="the role ARN" title="Find the role ARN">
                <:step>In that AWS account, open IAM, then Roles.</:step>
                <:step>Open the role that the scheduler uses there.</:step>
                <:step>Copy the ARN from its summary.</:step>
              </.help>
            </:help>
          </.input>
          <.input
            field={@form[:sts_external_id]}
            label="STS external ID (only if the role asks for one)"
          />
          <.input
            field={@form[:regions]}
            value={joined(@form[:regions].value)}
            label="Regions, with commas between"
            placeholder="eu-west-1, eu-west-2"
          />
          <.input
            field={@form[:event_queue_name]}
            label="SQS event queue name (leave empty for polling only)"
          >
            <:help>
              <.help id="help-queue" about="the event queue" title="Find the queue name">
                <:step>In that AWS account, open Simple Queue Service (SQS).</:step>
                <:step>Copy the queue's name, not its ARN.</:step>
                <:step>Use the same name in every region.</:step>
              </.help>
            </:help>
          </.input>
        </div>
        <section
          aria-labelledby="slack-heading"
          class="surface mt-6 rounded-lg border-2 border-base-content/50 p-4"
        >
          <div inert={@saving != nil} class="space-y-5">
            <h2 id="slack-heading" class="text-lg font-bold">Slack</h2>
            <.channel_field
              id={@form[:specific_slack_channel].id}
              name={@form[:specific_slack_channel].name}
              value={@form[:specific_slack_channel].value}
              label="Specific channel"
              error={mistake(@form[:specific_slack_channel])}
            >
              Optional. Gets the alerts from {@shown_name} only.
            </.channel_field>
            <div class="flex items-center justify-between gap-4">
              <div>
                <label for={@form[:override_default_channel].id} class="font-bold">
                  Override the default channel
                </label>
                <p id="override-help">
                  When on, the default channel gets no alerts from {@shown_name}.
                </p>
              </div>
              <div class="flex items-center gap-3">
                <span id="override-word" aria-hidden="true" class="w-8 text-right font-bold">
                  {if @override?, do: "On", else: "Off"}
                </span>
                <input type="hidden" name={@form[:override_default_channel].name} value="false" />
                <input
                  id={@form[:override_default_channel].id}
                  type="checkbox"
                  role="switch"
                  name={@form[:override_default_channel].name}
                  value="true"
                  checked={@override?}
                  aria-describedby="override-help"
                  class="toggle checked:bg-primary checked:border-primary checked:text-primary-content"
                />
              </div>
            </div>
            <.alert_routes
              account_name={@shown_name}
              specific={@form[:specific_slack_channel].value}
              override?={@override?}
              default={@default_channel}
            />
            <div class="[&_.label]:font-bold [&_.label]:text-base-content [&_.fieldset]:mb-0">
              <.input
                field={@form[:slack_tag_key]}
                label="Tag that names a Slack channel"
                aria-describedby="slack-tag-help"
              />
              <p id="slack-tag-help">
                If an instance has this tag, its channel replaces the specific channel.
              </p>
            </div>
          </div>
          <div class="flex flex-wrap items-center gap-3 mt-5">
            <.button id="save-account" variant="primary" disabled={@saving != nil or !@changed?}>
              Save
            </.button>
            <.button patch={~p"/accounts"}>Cancel</.button>
            <p id="account-status" aria-live="polite" class="min-h-7 max-sm:w-full font-bold">
              {cond do
                @changed? -> "Not saved yet."
                @account -> "No changes to save."
                true -> "Fill in the account's details first."
              end}
            </p>
          </div>
        </section>
        <%!-- Last on the page, so that however long it is, nothing moves. --%>
        <div id="account-check" aria-live="polite" class="min-h-40 pt-4 space-y-2">
          <p :if={@saving}>
            Checking this with AWS before it is saved. This can take a few seconds.
          </p>
          <div :if={@refused != []} class="text-error space-y-2">
            <p class="font-bold">Nothing was saved.</p>
            <p :for={line <- @refused} class="wrap-anywhere">{line}</p>
          </div>
        </div>
      </.form>
    </Layouts.app>
    """
  end

  attr :label, :string, required: true
  attr :value, :string, required: true

  defp detail(assigns) do
    ~H"""
    <dt :if={@value not in [nil, ""]} class="text-base-content/70">{@label}</dt>
    <dd :if={@value not in [nil, ""]} class="break-all">{@value}</dd>
    """
  end
end
