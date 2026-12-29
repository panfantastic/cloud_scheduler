defmodule CloudSchedulerWeb.InstancesLive do
  @moduledoc "The home page: every instance, grouped by its account's tags."
  use CloudSchedulerWeb, :live_view

  import CloudSchedulerWeb.InstanceComponents
  import CloudSchedulerWeb.SchedulesModal

  alias CloudScheduler.{Clock, Inventory, Settings}
  alias CloudScheduler.Inventory.Grouping
  alias CloudSchedulerWeb.{ManageComponent, Times, Viewer}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Inventory.subscribe()
      Viewer.every_minute()
    end

    {:ok, assign(socket, page_title: "Instances", tag_key: Settings.managed_tag_key())}
  end

  # The filters and what the panel shows live in the address, so that they survive a
  # reload and can be shared.
  @impl true
  def handle_params(params, _uri, socket) do
    filters = %{
      search: text(params["search"]),
      show_unmanaged: params["show_unmanaged"] == "true",
      tags: tags(params["tags"])
    }

    # Pressing Manage again brings the choices back.
    if params == socket.assigns[:params] and params["manage"] do
      send_update(ManageComponent, id: params["manage"], done: nil)
    end

    {:noreply,
     socket
     |> assign(
       params: params,
       filters: filters,
       manage: Viewer.id(params["manage"]),
       schedule: Viewer.id(params["schedule"]),
       said: nil
     )
     |> load()}
  end

  @impl true
  def handle_event("filter", params, socket) do
    filters = %{
      search: text(params["search"]),
      show_unmanaged: params["show_unmanaged"] == "true",
      tags: tags(params["tags"])
    }

    {:noreply,
     push_patch(socket, to: address(filters, socket.assigns.manage, socket.assigns.schedule))}
  end

  defp address(filters, manage, schedule \\ nil) do
    query =
      Enum.reject(
        [
          search: filters.search,
          show_unmanaged: filters.show_unmanaged && "true",
          tags: filters.tags,
          manage: manage,
          schedule: schedule
        ],
        fn {_key, value} -> value in ["", nil, false, %{}] end
      )

    ~p"/?#{query}"
  end

  @impl true
  def handle_info(news, socket) when news in [:inventory_changed, :minute],
    do: {:noreply, load(socket)}

  # From the editor, which goes back to the list by itself.
  def handle_info({:schedule, said}, socket), do: {:noreply, assign(socket, :said, said)}

  defp load(socket) do
    %{filters: filters} = socket.assigns
    accounts = Inventory.list_accounts!()

    shown = Inventory.list_instances!(filters, load: details())

    # The choices don't shrink as filters are picked.
    all = Inventory.list_instances!(%{show_unmanaged: filters.show_unmanaged})

    assign(socket,
      accounts: accounts,
      all_off?: accounts == [] and Inventory.list_kept_accounts!() != [],
      now: Clock.now(),
      groups: shown |> Grouping.group(length(accounts)) |> flatten([]),
      managed: managed(socket.assigns.manage),
      count: length(shown),
      choices: choices(accounts, all, filters.tags),
      problems: problems(accounts)
    )
  end

  # Each group with its whole path as one label, so that every row lines up.
  defp flatten({:instances, []}, _path), do: []
  defp flatten({:instances, instances}, path), do: [{Enum.join(path, ", "), instances}]

  defp flatten({:groups, groups}, path),
    do: Enum.flat_map(groups, fn {label, tree} -> flatten(tree, path ++ [label]) end)

  # The instance in the panel stays there while the filters hide its row.
  defp managed(nil), do: nil

  defp managed(id) do
    with {:ok, instance} <- Inventory.get_instance(id, load: details()),
         true <- controls?(instance) do
      instance
    else
      _gone -> nil
    end
  end

  # A choice of values for each tag that some account groups by.
  defp choices(accounts, instances, chosen) do
    for key <- accounts |> Enum.flat_map(& &1.group_tag_keys) |> Enum.uniq() do
      values =
        instances
        |> Enum.map(& &1.tags[key])
        |> Enum.reject(&(&1 in [nil, ""]))
        |> Enum.map(&String.downcase/1)

      # A chosen value stays on offer, even once nothing has it.
      picked = chosen |> Map.get(key, "") |> String.downcase()
      {key, picked, [picked | values] |> Enum.reject(&(&1 == "")) |> Enum.uniq() |> Enum.sort()}
    end
  end

  # Short enough to stay in the space that is kept for it.
  defp problems(accounts) do
    accounts
    |> Enum.flat_map(fn account ->
      case for(
             s <- account.region_statuses,
             s.last_error,
             s.region in account.regions,
             do: s.region
           ) do
        failed when length(failed) > 1 and length(failed) == length(account.regions) ->
          [account.name]

        failed ->
          Enum.map(failed, &"#{account.name} #{&1}")
      end
    end)
    |> case do
      [_, _, _, _ | _] = many -> Enum.take(many, 2) ++ ["#{length(many) - 2} more"]
      few -> few
    end
  end

  defp text(value) when is_binary(value), do: value
  defp text(_value), do: ""

  defp tags(tags) when is_map(tags) do
    Map.filter(tags, fn {_key, value} -> is_binary(value) and value != "" end)
  end

  defp tags(_tags), do: %{}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user}>
      <.dry_run_note />
      <%!-- Room for the warning, so that the list stays where it is. --%>
      <div class="flex flex-wrap items-center gap-x-8 min-h-20">
        <h1 class="text-2xl font-bold">Instances</h1>
        <div
          :if={@problems != []}
          id="problems"
          role="alert"
          class="alert alert-warning flex-1 basis-80 max-w-fit"
        >
          <.icon name="hero-exclamation-triangle" class="size-5" />
          <span>
            Can't reach AWS, state is out of date, contact support. Affected: {Enum.join(
              @problems,
              ", "
            )}.
            <.link
              :if={Settings.account_admin?(@current_user.email)}
              navigate={~p"/accounts"}
              class="link"
            >See what went wrong</.link>
          </span>
        </div>
      </div>

      <form
        :if={@accounts != []}
        id="filters"
        phx-change="filter"
        phx-submit="filter"
        class="flex flex-wrap items-end gap-4"
      >
        <label class="flex flex-col gap-1">
          Search
          <input
            type="search"
            name="search"
            value={@filters.search}
            phx-debounce="200"
            placeholder="Name or ID"
            class="input"
          />
        </label>
        <div :for={{key, picked, values} <- @choices} class="flex flex-col gap-1">
          <label for={"filter-#{key}"}>{Times.capitalize(key)}</label>
          <select id={"filter-#{key}"} name={"tags[#{key}]"} class="select">
            <option value="">All</option>
            <option :for={value <- values} value={value} selected={value == picked}>{value}</option>
          </select>
        </div>
        <label class="flex items-center gap-2 h-11">
          <input
            type="checkbox"
            name="show_unmanaged"
            value="true"
            checked={@filters.show_unmanaged}
            class="toggle"
          /> Show unmanaged
        </label>
      </form>

      <p :if={@accounts == []} class="text-base-content/70">
        {if @all_off?, do: "Every account is switched off.", else: "No accounts yet."}
        <span :if={!@all_off? and Settings.account_admin?(@current_user.email)}>
          <.link navigate={~p"/accounts/new"} class="link">Add one</.link> to see its instances.
        </span>
      </p>
      <p :if={@accounts != [] and @count == 0} class="text-base-content/70">
        No instances to show.
      </p>

      <div class="xl:grid xl:grid-cols-[minmax(0,1fr)_30rem] xl:gap-4">
        <div id="instances" class="space-y-6">
          <section :for={{label, instances} <- @groups} data-group={label}>
            <h2 :if={label != ""} class="px-3 pb-2 text-lg font-bold">{label}</h2>
            <ul class="divide-y divide-base-content/25 border-y border-base-content/25">
              <.row
                :for={instance <- instances}
                instance={instance}
                chosen?={@managed != nil and @managed.id == instance.id}
                address={address(@filters, instance.id)}
                tag_key={@tag_key}
                now={@now}
                timezone={@timezone}
                current_user={@current_user}
              />
            </ul>
          </section>
        </div>

        <aside
          id="manage"
          aria-label="Manage an instance"
          class="surface hidden xl:block self-start sticky top-4 max-h-[calc(100vh-2rem)] overflow-y-auto rounded-lg border-2 border-base-content/50 p-6"
        >
          <p :if={!@managed} class="min-h-96">Choose Manage next to an instance to change it.</p>
          <.live_component
            :if={@managed}
            module={ManageComponent}
            id={@managed.id}
            instance={@managed}
            current_user={@current_user}
            now={@now}
            timezone={@timezone}
            level={2}
            schedule_address={&address(@filters, @managed.id, &1)}
            close={address(@filters, nil)}
          />
        </aside>
      </div>
      <.schedules_modal
        :if={@managed && @schedule}
        instance={@managed}
        schedule={@schedule}
        said={@said}
        address={&address(@filters, @managed.id, &1)}
        current_user={@current_user}
        now={@now}
        timezone={@timezone}
      />
    </Layouts.app>
    """
  end

  attr :instance, :map, required: true
  attr :chosen?, :boolean, required: true
  attr :address, :string, required: true
  attr :tag_key, :string, required: true
  attr :now, DateTime, required: true
  attr :timezone, :string, required: true
  attr :current_user, :map, required: true

  defp row(assigns) do
    assigns = assign(assigns, :name, assigns.instance.name || assigns.instance.external_id)

    ~H"""
    <li
      id={"instance-#{@instance.id}"}
      data-instance={@instance.external_id}
      aria-current={@chosen? && "true"}
      aria-disabled={!@instance.controllable && "true"}
      class={[
        "instance-row px-3 py-2",
        @chosen? && "xl:bg-primary/12",
        !@instance.controllable && "opacity-40"
      ]}
    >
      <.link
        navigate={~p"/instances/#{@instance.id}"}
        data-part="name"
        class="link link-hover font-bold wrap-anywhere"
      >{@name}</.link>
      <div data-part="state"><.state instance={@instance} /></div>
      <div data-part="times">
        <p><.stop instance={@instance} now={@now} timezone={@timezone} /></p>
        <p class="text-base-content/70">
          <%= if @instance.managed do %>
            <.schedule_line instance={@instance} now={@now} timezone={@timezone} />
          <% else %>
            <.unmanaged instance={@instance} tag_key={@tag_key} />
          <% end %>
        </p>
      </div>
      <div data-part="lock"><.lock_label instance={@instance} user={@current_user} /></div>
      <%!-- The panel needs a wide screen. Elsewhere the instance has a page. --%>
      <div :if={controls?(@instance)} data-part="manage">
        <.link patch={@address} class="btn btn-plain max-xl:hidden">
          Manage <span class="sr-only">{@name}</span>
        </.link>
        <.link navigate={~p"/instances/#{@instance.id}"} class="btn btn-plain xl:hidden">
          Manage <span class="sr-only">{@name}</span>
        </.link>
      </div>
    </li>
    """
  end
end
