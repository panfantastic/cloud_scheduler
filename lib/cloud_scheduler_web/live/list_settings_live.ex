defmodule CloudSchedulerWeb.ListSettingsLive do
  @moduledoc """
  How the instances list is arranged for everyone, with a preview. Only for the people in
  `ACCOUNT_ADMIN_EMAILS`. SPEC.md, section 8.
  """
  use CloudSchedulerWeb, :live_view

  import CloudSchedulerWeb.Help
  import CloudSchedulerWeb.InstanceComponents
  import CloudSchedulerWeb.ListFilters

  on_mount {CloudSchedulerWeb.SignIn, {:account_admin, "/settings/list"}}

  alias CloudScheduler.{Clock, Configuration, Inventory, Settings}
  alias CloudScheduler.Inventory.{Grouping, ListField, ListLayout}
  alias CloudSchedulerWeb.{ListFilters, Times, Viewer}

  @unsaved "Not saved yet."
  @unchanged "No changes to save."
  @saved "Saved. Everyone now sees the list this way."

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Inventory.subscribe()
      Viewer.every_minute()
    end

    saved = Settings.list_layout()

    {:ok,
     socket
     |> assign(
       page_title: "Instances list settings",
       # As it was when this person last looked at it, and with their changes.
       saved: saved,
       arrangement: saved,
       # Whether there is an empty row, for one more group. Each removal gives the rows new
       # buttons, so that the second half of a double click removes no other group.
       adding?: false,
       removals: 0,
       meanwhile?: false,
       filters: ListFilters.read(%{})
     )
     |> load()}
  end

  @impl true
  def handle_event("change", %{"_target" => target} = params, socket),
    do: {:noreply, edited(socket, change(socket, target, params))}

  def handle_event("add_group", _params, socket),
    do: {:noreply, assign(socket, :adding?, can_add?(socket.assigns))}

  # By its tag, because the rows may have changed since the click.
  def handle_event("remove_group", %{"tag" => tag}, socket) do
    %{arrangement: %{groups: groups} = layout, removals: removals} = socket.assigns

    {:noreply,
     socket
     |> assign(
       arrangement: %{layout | groups: List.keydelete(groups, tag, 0)},
       adding?: socket.assigns.adding? and tag != nil,
       removals: removals + 1
     )
     |> load()}
  end

  # After a lost connection the browser sends all that it still shows, and `then`, which is
  # what was saved when it last heard from here.
  def handle_event("recover", params, socket) do
    with {:ok, layout} <- from_browser(params),
         {:ok, saved} <- ListLayout.decode(text(params["then"])),
         false <- same?(layout, saved) do
      meanwhile? = not same?(saved, socket.assigns.saved)
      {:noreply, socket |> assign(arrangement: layout, meanwhile?: meanwhile?) |> load()}
    else
      _nothing_changed -> {:noreply, socket}
    end
  end

  def handle_event("undo", _params, socket) do
    {:noreply,
     socket
     |> assign(arrangement: socket.assigns.saved, adding?: false, meanwhile?: false)
     |> load()}
  end

  # `then` is what the browser showed as saved.
  def handle_event("save", params, socket) do
    %{arrangement: layout, saved: saved, current_user: user} = socket.assigns

    if same?(layout, saved) do
      {:noreply, socket}
    else
      seen = with {:ok, seen} <- ListLayout.decode(text(params["then"])), do: seen
      seen = if seen == :error, do: saved, else: seen

      case Configuration.change_list(layout, user, seen) do
        :ok ->
          {:noreply, socket |> put_flash(:info, @saved) |> push_navigate(to: ~p"/settings")}

        {:error, :changed} ->
          {:noreply, socket |> assign(saved: Settings.list_layout(), meanwhile?: true) |> load()}

        {:error, :forbidden} ->
          {:noreply, redirect(socket, to: ~p"/settings/list")}
      end
    end
  end

  # Only tries them out in the preview.
  def handle_event("filter", params, socket),
    do: {:noreply, socket |> assign(:filters, ListFilters.read(params)) |> load()}

  @impl true
  def handle_info(news, socket) when news in [:inventory_changed, :minute] do
    %{arrangement: layout, saved: old, meanwhile?: meanwhile?} = socket.assigns
    saved = Settings.list_layout()

    {:noreply,
     cond do
       same?(saved, old) ->
         socket

       # What someone has chosen stays, and otherwise the page follows what others save.
       same?(layout, old) ->
         socket |> assign(saved: saved, arrangement: saved) |> load() |> still_adding()

       true ->
         assign(socket, saved: saved, meanwhile?: meanwhile? or not same?(layout, saved))
     end
     |> load()
     |> hold(socket)}
  end

  # As on the list itself, a row doesn't move because its instance has started or stopped.
  defp hold(socket, %{assigns: before}) do
    if elem(before.arrangement.sort, 0) != :name and
         same?(before.arrangement, socket.assigns.arrangement),
       do: update(socket, :sections, &Grouping.hold(&1, before.sections)),
       else: socket
  end

  # An empty row that got a tag is a row like the others.
  defp edited(%{assigns: %{arrangement: old}} = socket, layout) do
    adding? = socket.assigns.adding? and length(layout.groups) <= length(old.groups)
    socket |> assign(arrangement: layout, adding?: adding?) |> load()
  end

  # Someone else's groups can have used up what an empty row was for.
  defp still_adding(socket),
    do: update(socket, :adding?, &(&1 and can_add?(socket.assigns)))

  defp can_add?(%{arrangement: layout, tags: tags}) do
    length(layout.groups) < ListLayout.most_groups() and free(layout, all_keys(tags)) != []
  end

  defp all_keys(tags), do: ListField.details_for(:group) ++ tags

  # What no group has yet.
  defp free(%{groups: groups}, keys),
    do: Enum.reject(keys, &List.keymember?(groups, &1, 0))

  defp change(socket, target, params) do
    %{arrangement: layout, tags: tags} = socket.assigns

    case target do
      ["group", at] ->
        put_group(layout, at, text(params["group"][at]), all_keys(tags))

      ["order", at] ->
        with_row(layout, at, &ListLayout.put_group_order(&1, &2, params["order"][at]))

      ["sort"] ->
        ListLayout.put_sort(layout, params["sort"])

      ["sort_order"] ->
        ListLayout.put_sort_order(layout, params["sort_order"])

      ["search" | _] ->
        %{layout | search: ticked(params["search"], ListField.details_for(:search) ++ tags)}

      ["filters" | _] ->
        %{layout | filters: ticked(params["filters"], ListField.details_for(:filter) ++ tags)}

      _other ->
        layout
    end
  end

  defp put_group(layout, at, key, keys) do
    if key == "" or key in keys,
      do: with_row(layout, at, &ListLayout.put_group(&1, &2, key)),
      else: layout
  end

  defp with_row(layout, at, change) do
    case Integer.parse(at) do
      {row, ""} -> change.(layout, row)
      _ -> layout
    end
  end

  defp ticked(chosen, tags) when is_list(chosen), do: Enum.filter(tags, &(&1 in chosen))
  defp ticked(_chosen, _tags), do: []

  # Rows without a group send no order.
  defp from_browser(params) do
    rows =
      for at <- 0..(ListLayout.most_groups() - 1),
          tag = text(params["group"]["#{at}"]),
          tag != "",
          do: [tag, params["order"]["#{at}"] || "asc"]

    %{
      groups: Enum.uniq_by(rows, &hd/1),
      sort: [params["sort"], params["sort_order"]],
      search: listed(params["search"]),
      filters: listed(params["filters"])
    }
    |> Jason.encode!()
    |> ListLayout.decode()
  end

  defp listed(tags) when is_list(tags), do: Enum.reject(tags, &(&1 == ""))
  defp listed(_tags), do: []

  defp text(value) when is_binary(value), do: value
  defp text(_value), do: ""

  defp same?(one, other), do: ListLayout.encode(one) == ListLayout.encode(other)

  defp load(socket) do
    %{arrangement: layout, saved: saved, filters: filters} = socket.assigns
    # As on the list itself, no row comes or goes because its instance has started or stopped.
    same? = socket.assigns[:shown_for] == {filters, layout}
    power = if same?, do: socket.assigns.power, else: %{}
    {shown, power} = ListFilters.instances(filters, layout, details(), power)
    every = Inventory.list_instances!(%{show_unmanaged: true})

    assign(socket,
      now: Clock.now(),
      shown_for: {filters, layout},
      power: power,
      changed?: not same?(layout, saved),
      tags: ListLayout.offered(every, [layout, saved]),
      all: if(filters.show_unmanaged, do: every, else: Enum.filter(every, & &1.managed)),
      sections: Grouping.sections(shown, length(Inventory.list_accounts!()), layout)
    )
  end

  # A new row offers what is left. In another one, a tag that is in use swaps the two rows.
  defp keys_for(group, layout, tags) do
    for {label, keys} <- [{"AWS details", ListField.details_for(:group)}, {"Tags", tags}],
        keys = if(group, do: keys, else: free(layout, keys)),
        keys != [],
        do: {label, keys}
  end

  defp message(%{changed?: true, meanwhile?: true}),
    do:
      "Not saved yet. Someone else has saved other changes meanwhile. Undo changes shows " <>
        "theirs, and saving replaces them with yours."

  defp message(%{changed?: true}), do: @unsaved
  defp message(_unchanged), do: @unchanged

  defp row_label(0), do: "Group by"
  defp row_label(_at), do: "Then by"

  @impl true
  def render(assigns) do
    {sort, order} = assigns.arrangement.sort

    assigns =
      assign(assigns,
        sort: sort,
        sort_order: order,
        rows:
          Enum.with_index(assigns.arrangement.groups ++ if(assigns.adding?, do: [nil], else: []))
      )

    ~H"""
    <Layouts.app page={:settings} flash={@flash} current_user={@current_user}>
      <div>
        <.link id="back" navigate={~p"/settings"} class="link">Back to Settings</.link>
        <h1 class="text-2xl font-bold mt-3">Instances list settings</h1>
        <p>This changes the list for everyone.</p>
      </div>
      <.confirm_modal
        id="leave-modal"
        title="Leave without saving?"
        confirm="Leave"
        cancel="Keep editing"
        on_confirm={JS.dispatch("unsaved:leave", to: "#unsaved")}
      >
        Your changes to the list will be lost.
      </.confirm_modal>

      <div
        id="unsaved"
        phx-hook=".Unsaved"
        data-changed={to_string(@changed?)}
        class="grid gap-8 xl:grid-cols-[34rem_minmax(0,1fr)]"
      >
        <div>
          <form
            id="list-settings"
            phx-change="change"
            phx-submit="save"
            phx-auto-recover="recover"
            class="space-y-8"
          >
            <%!-- Enter presses the first submit button, so this makes it do nothing. --%>
            <button type="submit" disabled hidden></button>
            <input type="hidden" name="then" value={ListLayout.encode(@saved)} />

            <div id="menus" phx-hook=".Menus" class="space-y-8">
              <section>
                <div class="flex items-center gap-2">
                  <h2 id="groups-heading" tabindex="-1" class="text-lg font-bold outline-none">
                    Groups
                  </h2>
                  <.help id="help-groups" about="groups" title="Groups">
                    <:step>Choose what splits the list, such as a tag.</:step>
                    <:step>Add a group to split each one again.</:step>
                    <:step>Look at the preview, then press Save.</:step>
                  </.help>
                </div>
                <%!-- Room for three rows and the button, so that few groups move nothing below. --%>
                <div id="groups" class="min-h-52 max-sm:min-h-79">
                  <p :if={@rows == []} class="mt-3">Not grouped. All instances are in one list.</p>
                  <div
                    :for={{group, at} <- @rows}
                    class="grid grid-cols-[1fr_1fr_2.5rem] sm:grid-cols-[6rem_1fr_1fr_2.5rem] items-center gap-3 mt-3"
                  >
                    <label for={"group-#{at}"} class="max-sm:col-span-3">{row_label(at)}</label>
                    <select
                      id={"group-#{at}"}
                      name={"group[#{at}]"}
                      data-value={if group, do: elem(group, 0)}
                      phx-mounted={!group && JS.focus()}
                      class="select w-full"
                    >
                      <option :if={!group} value="">Choose one</option>
                      <optgroup
                        :for={{label, keys} <- keys_for(group, @arrangement, @tags)}
                        label={label}
                      >
                        <option
                          :for={key <- keys}
                          value={key}
                          selected={group != nil and key == elem(group, 0)}
                        >
                          {if ListField.detail?(key),
                            do: Times.capitalize(ListField.label(key)),
                            else: key}
                        </option>
                      </optgroup>
                    </select>
                    <select
                      id={"order-#{at}"}
                      name={"order[#{at}]"}
                      data-value={if group, do: elem(group, 1), else: :asc}
                      aria-label={"Order of group #{at + 1}"}
                      disabled={group == nil}
                      class="select w-full"
                    >
                      <option value="asc" selected={group == nil or elem(group, 1) == :asc}>
                        A to Z
                      </option>
                      <option value="desc" selected={group != nil and elem(group, 1) == :desc}>
                        Z to A
                      </option>
                    </select>
                    <.trash_button
                      id={"remove-group-#{at}-#{@removals}"}
                      label={"Remove group #{at + 1}"}
                      class="settle"
                      phx-click={
                        JS.push("remove_group", value: %{tag: if(group, do: elem(group, 0))})
                        |> JS.focus(to: "#groups-heading")
                      }
                    />
                  </div>
                  <div class="flex flex-wrap items-center gap-3 mt-3">
                    <button
                      id="add-group"
                      type="button"
                      phx-click="add_group"
                      disabled={@adding? or !can_add?(assigns)}
                      class="btn btn-plain"
                    >
                      <.icon name="hero-plus" class="size-5" /> Add a group
                    </button>
                    <span :if={length(@rows) == ListLayout.most_groups()}>Ten groups is the most.</span>
                  </div>
                </div>
                <p class="mt-3">Instances without a value come last.</p>
              </section>

              <section>
                <h2 class="text-lg font-bold">Inside each group</h2>
                <div class="grid grid-cols-[1fr_1fr_2.5rem] sm:grid-cols-[6rem_1fr_1fr_2.5rem] items-center gap-3 mt-3">
                  <label for="sort" class="max-sm:col-span-3">Sort by</label>
                  <select id="sort" name="sort" data-value={@sort} class="select w-full">
                    <option
                      :for={{sort, {label, _orders}} <- ListLayout.sorts()}
                      value={sort}
                      selected={sort == @sort}
                    >
                      {label}
                    </option>
                  </select>
                  <select
                    id="sort-order"
                    name="sort_order"
                    data-value={@sort_order}
                    aria-label="Order of the instances"
                    class="select w-full"
                  >
                    <option
                      :for={{order, label} <- elem(ListLayout.sorts()[@sort], 1)}
                      value={order}
                      selected={order == @sort_order}
                    >
                      {label}
                    </option>
                  </select>
                </div>
              </section>
            </div>

            <section>
              <div class="flex items-center gap-2">
                <h2 class="text-lg font-bold">Search and filters</h2>
                <.help id="help-search" about="search and filters" title="Search and filters">
                  <:step>Tick Search, and typing in the search box finds it.</:step>
                  <:step>Tick Filter, and it gets a menu above the list.</:step>
                  <:step>Press Save. The list changes for everyone.</:step>
                </.help>
              </div>
              <p>
                Tick Search to let the search box look there. It always looks in the name and ID.
                Tick Filter to give something its own menu.
              </p>
              <%!-- So that these are sent even when nothing is ticked. --%>
              <input type="hidden" name="search[]" value="" />
              <input type="hidden" name="filters[]" value="" />
              <table id="aws-details" class="w-full table-fixed mt-3">
                <thead class="text-left">
                  <tr>
                    <th class="py-2">AWS details</th>
                    <th class="py-2 w-24">Search</th>
                    <th class="py-2 w-24">Filter</th>
                  </tr>
                </thead>
                <tbody>
                  <tr
                    :for={{key, label, uses} <- ListField.details()}
                    class="border-t border-base-content/25"
                  >
                    <td class="py-2 pr-3">{Times.capitalize(label)}</td>
                    <td>
                      <.tick
                        :if={:search in uses}
                        name="search[]"
                        tag={key}
                        on={@arrangement.search}
                        label="Search in"
                      />
                    </td>
                    <td>
                      <.tick name="filters[]" tag={key} on={@arrangement.filters} label="Filter by" />
                    </td>
                  </tr>
                </tbody>
              </table>
              <div id="tags" class="mt-6 max-h-110 overflow-y-auto">
                <table class="w-full table-fixed">
                  <thead class="sticky top-0 bg-base-100 text-left">
                    <tr>
                      <th class="py-2">Tags</th>
                      <th class="py-2 w-24">Search</th>
                      <th class="py-2 w-24">Filter</th>
                    </tr>
                  </thead>
                  <tbody>
                    <tr :for={tag <- @tags} class="border-t border-base-content/25">
                      <td class="py-2 pr-3 wrap-anywhere">{tag}</td>
                      <td>
                        <.tick name="search[]" tag={tag} on={@arrangement.search} label="Search in" />
                      </td>
                      <td>
                        <.tick name="filters[]" tag={tag} on={@arrangement.filters} label="Filter by" />
                      </td>
                    </tr>
                  </tbody>
                </table>
              </div>
            </section>
          </form>

          <%!-- Room for the longest message, so that the buttons stay where they are. --%>
          <p
            id="list-message"
            aria-live="polite"
            class="mt-6 min-h-20 max-sm:min-h-34 flex items-end font-bold"
          >
            {message(assigns)}
          </p>
          <div class="flex flex-wrap gap-3 mt-2">
            <button
              id="save-list"
              type="button"
              phx-click="save"
              phx-value-then={ListLayout.encode(@saved)}
              disabled={!@changed?}
              class="btn btn-primary"
            >
              Save list settings
            </button>
            <button
              id="undo-list"
              type="button"
              phx-click="undo"
              disabled={!@changed?}
              class="btn btn-plain"
            >
              Undo changes
            </button>
          </div>
        </div>

        <%!-- As high as the choices beside it, however long the list is. --%>
        <section id="preview" aria-labelledby="preview-heading" class="relative max-xl:h-144">
          <div class="surface absolute inset-0 overflow-y-auto rounded-lg border-2 border-base-content/50 p-6 space-y-6">
            <h2 id="preview-heading" class="text-lg font-bold">Preview of the list</h2>
            <.list_filters
              id="preview-filters"
              layout={@arrangement}
              filters={@filters}
              instances={@all}
              phx-change="filter"
              phx-submit="filter"
            />
            <p :if={@sections == []}>No instances to show.</p>
            <div :for={{label, instances} <- @sections}>
              <h3 :if={label != ""} class="pb-2 font-bold wrap-anywhere">{label}</h3>
              <ul class="divide-y divide-base-content/25 border-y border-base-content/25">
                <li
                  :for={instance <- instances}
                  data-preview={instance.name || instance.external_id}
                  class={[
                    "grid grid-cols-[minmax(0,1fr)_8rem_minmax(0,1fr)] gap-x-4 py-2",
                    !instance.controllable && "opacity-40"
                  ]}
                >
                  <span class="wrap-anywhere">
                    <span class="font-bold">{instance.name || instance.external_id}</span>
                    <span class="block min-h-[1lh]"><.instance_type instance={instance} /></span>
                  </span>
                  <div><.state instance={instance} /></div>
                  <span><.stop instance={instance} now={@now} timezone={@timezone} /></span>
                </li>
              </ul>
            </div>
          </div>
        </section>
      </div>
    </Layouts.app>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".Unsaved">
      export default {
        mounted() {
          this.modal = document.getElementById("leave-modal")
          this.unheard = false
          this.changed = () => !this.leaving && (this.unheard || this.el.dataset.changed === "true")
          this.ask = (dispatcher, leave) => {
            this.leave = leave
            this.modal.dispatchEvent(new CustomEvent("confirm:open", {detail: {dispatcher}}))
          }
          // Until the app has answered, only the browser knows of a change.
          this.el.querySelector("form").addEventListener("input", () => { this.unheard = true })
          this.click = event => {
            const link = event.target.closest("a[href]")
            const elsewhere = event.ctrlKey || event.metaKey || event.shiftKey || event.button !== 0
            if (!link || elsewhere || link.target === "_blank" || !this.changed()) return
            event.preventDefault()
            event.stopPropagation()
            this.ask(link, () => link.click())
          }
          // The browser's Back and Forward. LiveView puts the address back.
          this.navigate = event => {
            const {pop, direction} = event.detail
            if (!pop || !this.changed()) return
            event.preventDefault()
            this.ask(document.getElementById("back"), () => history.go(direction === "forward" ? 1 : -1))
          }
          // Closing the tab or loading the page again. The browser has its own question.
          this.unload = event => { if (this.changed()) event.preventDefault() }
          document.addEventListener("click", this.click, true)
          window.addEventListener("phx:before-navigate", this.navigate)
          window.addEventListener("beforeunload", this.unload)
          this.el.addEventListener("unsaved:leave", () => {
            this.leaving = true
            this.leave()
          })
        },
        updated() { this.unheard = false },
        destroyed() {
          document.removeEventListener("click", this.click, true)
          window.removeEventListener("phx:before-navigate", this.navigate)
          window.removeEventListener("beforeunload", this.unload)
        }
      }
    </script>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".Menus">
      // LiveView leaves a menu alone while the cursor is in it, even if its row now has
      // another tag.
      export default {
        updated() {
          this.el.querySelectorAll("select").forEach(menu => { menu.value = menu.dataset.value ?? "" })
        }
      }
    </script>
    """
  end

  attr :name, :string, required: true
  attr :tag, :string, required: true
  attr :on, :list, required: true
  attr :label, :string, required: true

  # The label fills the cell, which makes it easier to hit.
  defp tick(assigns) do
    ~H"""
    <label class="flex items-center h-11 w-full cursor-pointer">
      <input
        type="checkbox"
        name={@name}
        value={@tag}
        checked={@tag in @on}
        class="checkbox checkbox-primary border-base-content/55"
      />
      <span class="sr-only">{@label} {ListField.label(@tag)}</span>
    </label>
    """
  end
end
