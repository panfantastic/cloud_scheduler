defmodule CloudSchedulerWeb.AccountsLive do
  @moduledoc """
  The cloud accounts, how reading each region is going, and their settings. Only
  for the people in `ACCOUNT_ADMIN_EMAILS`.
  """
  use CloudSchedulerWeb, :live_view

  on_mount {CloudSchedulerWeb.SignIn, {:account_admin, "/accounts"}}

  alias CloudScheduler.{Clock, Inventory}
  alias CloudScheduler.Inventory.{AccessCheck, Checks, CloudAccount}

  @changed "Someone else has changed this account. Press Cancel, and edit it as it is now."

  # Typed as text with commas between.
  @lists ["regions", "group_tag_keys"]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Inventory.subscribe()

    {:ok,
     assign(socket,
       page_title: "Accounts",
       accounts: Inventory.list_accounts!(),
       checking: Checks.running(),
       checked: %{}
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
    form = AshPhoenix.Form.for_create(CloudAccount, :create, prepare_params: &split_lists/2)
    assign(socket, account: nil, form: to_form(form))
  end

  defp open(socket, :edit, %{"id" => id}) do
    account = Inventory.get_account!(id)
    form = AshPhoenix.Form.for_update(account, :update, prepare_params: &split_lists/2)
    assign(socket, account: account, form: to_form(form))
  end

  @impl true
  def handle_event("validate", %{"form" => params}, socket) do
    {:noreply, assign(socket, :form, AshPhoenix.Form.validate(socket.assigns.form, params))}
  end

  def handle_event("save", %{"form" => params}, socket) do
    form = AshPhoenix.Form.validate(socket.assigns.form, params)

    cond do
      socket.assigns.saving ->
        {:noreply, socket}

      changed_meanwhile?(socket.assigns.account) ->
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
        {:noreply, socket |> assign(:refused, []) |> submit(params)}
    end
  end

  def handle_event("check_all", _params, socket),
    do: {:noreply, check(socket, socket.assigns.accounts)}

  def handle_event("check", %{"id" => id}, socket),
    do: {:noreply, check(socket, Enum.filter(socket.assigns.accounts, &(&1.id == id)))}

  @impl true
  def handle_async(:access, {:ok, {this, result, params}}, %{assigns: %{saving: this}} = socket) do
    socket = assign(socket, :saving, nil)

    case result do
      {:error, lines} ->
        {:noreply, assign(socket, :refused, lines)}

      :ok ->
        if changed_meanwhile?(socket.assigns.account),
          do: {:noreply, assign(socket, :refused, [@changed])},
          else: {:noreply, submit(socket, params)}
    end
  end

  # The form was left while this was being checked.
  def handle_async(:access, {:ok, _left}, socket), do: {:noreply, socket}
  def handle_async(:access, {:exit, {:shutdown, :cancel}}, socket), do: {:noreply, socket}

  def handle_async(:access, {:exit, _logged}, socket) do
    lines = ["The check didn't finish. Try again. If this lasts, look in the app's log."]
    {:noreply, assign(socket, saving: nil, refused: lines)}
  end

  # Then what was checked wouldn't be what is stored.
  defp changed_meanwhile?(nil), do: false

  defp changed_meanwhile?(account) do
    values = &Map.take(&1, Ash.Resource.Info.action(CloudAccount, :update).accept)
    values.(Inventory.get_account!(account.id)) != values.(account)
  end

  defp submit(socket, params) do
    case AshPhoenix.Form.submit(socket.assigns.form, params: params) do
      {:ok, account} ->
        socket
        |> put_flash(:info, "#{account.name} is saved.")
        |> check([account], :again)
        |> push_patch(to: ~p"/accounts")

      {:error, form} ->
        assign(socket, :form, form)
    end
  end

  # The values as the account would have them.
  defp typed(form) do
    changeset = form.source.source

    Map.new(
      [:name, :account_ref, :role_arn, :sts_external_id, :regions, :event_queue_name],
      &{&1, Ash.Changeset.get_attribute(changeset, &1)}
    )
  end

  # They count as being checked from now, even if one is over before this looks again.
  defp check(socket, accounts, again \\ nil) do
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
    accounts = Inventory.list_accounts!()

    results =
      for account <- accounts,
          account.id in (socket.assigns.checking -- running),
          into: %{},
          do: {account.id, result(account, account.id in broken, socket.assigns.timezone)}

    {:noreply,
     socket
     |> assign(accounts: accounts, checking: running)
     |> update(:checked, &(&1 |> Map.merge(results) |> Map.drop(running)))}
  end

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

  defp joined(value) when is_list(value), do: Enum.join(value, ", ")
  defp joined(value), do: value

  @impl true
  def render(%{live_action: :index} = assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user}>
      <div class="flex items-center justify-between">
        <h1 class="text-2xl font-semibold">Accounts</h1>
        <div class="flex flex-wrap gap-3">
          <button
            :if={@accounts != []}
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
            <.link
              patch={~p"/accounts/#{account.id}/edit"}
              class="btn btn-plain"
            >
              Edit <span class="sr-only">{account.name}</span>
            </.link>
          </div>
        </div>
        <%!-- Room for how a check went, and below for a long error, so that nothing moves. --%>
        <p data-role="checked" aria-live="polite" class="h-7 overflow-y-auto">
          {@checked[account.id]}
        </p>

        <dl class="grid sm:grid-cols-[12rem_1fr] gap-x-4 gap-y-1 text-sm">
          <.detail label="Role" value={account.role_arn} />
          <.detail label="STS external ID" value={account.sts_external_id} />
          <.detail
            label="Event queue"
            value={account.event_queue_name && "#{account.event_queue_name}, in every region"}
          />
          <.detail label="Grouped by" value={joined(account.group_tag_keys)} />
          <.detail label="Slack channel tag" value={account.slack_tag_key} />
          <.detail label="Default Slack channel" value={account.default_slack_channel} />
        </dl>

        <div class="overflow-x-auto">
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
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user}>
      <h1 class="text-2xl font-semibold">
        {if @account, do: "Edit #{@account.name}", else: "Add account"}
      </h1>

      <.form
        for={@form}
        id="account-form"
        phx-change="validate"
        phx-submit="save"
        class="max-w-xl [&_.label]:text-base"
      >
        <%!-- What is being checked is what gets saved. --%>
        <div inert={@saving != nil}>
          <.input field={@form[:name]} label="Name" />
          <.input field={@form[:account_ref]} label="AWS account number" inputmode="numeric" />
          <.input
            field={@form[:role_arn]}
            label="Role ARN"
            placeholder="arn:aws:iam::123456789012:role/scheduler"
          />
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
          />
          <.input
            field={@form[:group_tag_keys]}
            value={joined(@form[:group_tag_keys].value)}
            label="Group by these tags, in order, with commas between"
          />
          <.input field={@form[:slack_tag_key]} label="Tag that names a Slack channel" />
          <.input field={@form[:default_slack_channel]} label="Default Slack channel" />
        </div>
        <div class="flex gap-3 mt-4">
          <.button id="save-account" variant="primary" disabled={@saving != nil}>Save</.button>
          <.button patch={~p"/accounts"}>Cancel</.button>
        </div>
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
