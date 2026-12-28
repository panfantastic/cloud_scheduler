defmodule CloudSchedulerWeb.AccountsLive do
  @moduledoc """
  The cloud accounts, how reading each region is going, and their settings. Only
  for the people in `ACCOUNT_ADMIN_EMAILS`.
  """
  use CloudSchedulerWeb, :live_view

  on_mount {CloudSchedulerWeb.SignIn, :account_admin}

  alias CloudScheduler.Inventory
  alias CloudScheduler.Inventory.CloudAccount

  # Typed as text with commas between.
  @lists ["regions", "group_tag_keys"]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Inventory.subscribe()
    {:ok, assign(socket, page_title: "Accounts", accounts: Inventory.list_accounts!())}
  end

  @impl true
  def handle_params(params, _uri, socket) do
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
    case AshPhoenix.Form.submit(socket.assigns.form, params: params) do
      {:ok, account} ->
        {:noreply,
         socket
         |> put_flash(:info, "#{account.name} is saved. Changes show within a few minutes.")
         |> push_patch(to: ~p"/accounts")}

      {:error, form} ->
        {:noreply, assign(socket, :form, form)}
    end
  end

  @impl true
  def handle_info(:inventory_changed, socket) do
    {:noreply, assign(socket, :accounts, Inventory.list_accounts!())}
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
      %{region: region, at: at, source: source, error: Map.get(status, :last_error)}
    end
  end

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
        <.button variant="primary" patch={~p"/accounts/new"}>Add account</.button>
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
          <.link
            patch={~p"/accounts/#{account.id}/edit"}
            class="link text-sm"
            aria-label={"Edit #{account.name}"}
          >
            Edit
          </.link>
        </div>

        <dl class="grid sm:grid-cols-[12rem_1fr] gap-x-4 gap-y-1 text-sm">
          <.detail label="Role" value={account.role_arn} />
          <.detail label="STS external ID" value={account.sts_external_id} />
          <.detail label="Grouped by" value={joined(account.group_tag_keys)} />
          <.detail label="Slack channel tag" value={account.slack_tag_key} />
          <.detail label="Default Slack channel" value={account.default_slack_channel} />
        </dl>

        <div class="overflow-x-auto">
          <table class="table table-sm">
            <thead>
              <tr>
                <th>Region</th>
                <th>Last update</th>
                <th>How</th>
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
                  {region.error}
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

      <.form for={@form} id="account-form" phx-change="validate" phx-submit="save" class="max-w-xl">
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
          field={@form[:group_tag_keys]}
          value={joined(@form[:group_tag_keys].value)}
          label="Group by these tags, in order, with commas between"
        />
        <.input field={@form[:slack_tag_key]} label="Tag that names a Slack channel" />
        <.input field={@form[:default_slack_channel]} label="Default Slack channel" />
        <div class="flex gap-2 mt-4">
          <.button variant="primary" phx-disable-with="Saving...">Save</.button>
          <.button patch={~p"/accounts"}>Cancel</.button>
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
