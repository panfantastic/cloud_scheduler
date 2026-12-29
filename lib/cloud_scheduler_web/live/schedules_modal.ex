defmodule CloudSchedulerWeb.SchedulesModal do
  @moduledoc """
  An instance's schedules, in a modal over the panel or the instance's page: all of them,
  or the editor for one. SPEC.md, section 8.

  The address says which, so that it survives a reload. There is never a second modal on
  top: a question takes the place of what it is about.
  """
  use CloudSchedulerWeb, :html

  import CloudSchedulerWeb.InstanceComponents

  alias CloudSchedulerWeb.ScheduleComponent

  attr :instance, :map, required: true
  attr :schedule, :string, required: true, doc: "\"list\", \"new\" or the ID of the one to edit"
  attr :said, :string, required: true, doc: "what the editor has just done, or nil"
  attr :address, :any, required: true, doc: "gives the address for a `schedule`, or nil for none"
  attr :current_user, :map, required: true
  attr :now, DateTime, required: true
  attr :timezone, :string, required: true

  def schedules_modal(assigns) do
    # Without any schedules there is no list to go back to.
    first? = assigns.schedule == "new" and assigns.instance.schedules == []

    assigns =
      assign(assigns,
        name: assigns.instance.name || assigns.instance.external_id,
        lock: lock(assigns.instance, assigns.current_user),
        back: if(first?, do: assigns.address.(nil), else: assigns.address.("list"))
      )

    assigns = assign(assigns, :shut?, match?({:shut, _}, assigns.lock))

    ~H"""
    <dialog
      id="schedules-modal"
      aria-labelledby="list-heading editor-heading ask-remove-heading ask-save-heading"
      phx-hook=".Modal"
      phx-mounted={JS.ignore_attributes(["open"])}
      class="surface mx-auto mt-[6vh] w-256 max-w-[calc(100vw-2rem)] max-h-[88vh] overflow-y-auto p-6 rounded-lg text-base-content backdrop:bg-black/50"
    >
      <.live_component
        :if={@schedule != "list"}
        module={ScheduleComponent}
        id={"schedule-#{@instance.id}-#{@schedule}"}
        schedule_id={@schedule}
        instance={@instance}
        current_user={@current_user}
        now={@now}
        timezone={@timezone}
        back={@back}
        list={@address.("list")}
      />
      <div :if={@schedule == "list"} id="schedules">
        <h2
          id="list-heading"
          tabindex="-1"
          autofocus
          phx-mounted={JS.focus()}
          class="text-2xl font-bold outline-none wrap-anywhere"
        >
          Schedules for {@name}
        </h2>
        <p class="mt-1">Changing a schedule does not change a run that is already on.</p>
        <p id="said" role="status" class="min-h-7 mt-2 font-bold">{@said}</p>
        <.schedule_details
          instance={@instance}
          now={@now}
          timezone={@timezone}
          address={@address}
          shut?={@shut?}
        />
        <div class="flex flex-wrap justify-between gap-3 mt-6">
          <.link
            :if={controls?(@instance) and not @shut?}
            id="add-schedule"
            patch={@address.("new")}
            class="btn btn-plain settle"
          >
            Add a schedule
          </.link>
          <p :if={@shut?} class="max-w-lg wrap-anywhere">
            {elem(@lock, 1).email} has locked this instance, so you can't change its schedules.
          </p>
          <.link
            id="close-schedules"
            data-cancel
            patch={@address.(nil)}
            class="btn btn-plain settle w-28 ml-auto"
          >
            Close
          </.link>
        </div>
      </div>
    </dialog>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".Modal">
      export default {
        mounted() {
          this.el.showModal()
          // Escape does what Cancel or Close does. An open time picker takes it first.
          this.el.addEventListener("keydown", event => {
            if (event.key !== "Escape" || this.el.querySelector(":popover-open")) return
            event.preventDefault()
            this.cancel()
          })
          this.el.addEventListener("cancel", event => {
            if (event.target !== this.el) return
            event.preventDefault()
            this.cancel()
          })
        },
        updated() {
          if (!this.el.open) this.el.showModal()
        },
        destroyed() {
          document.getElementById("edit-schedules")?.focus()
        },
        cancel() {
          this.el.querySelector("[data-cancel]")?.click()
        }
      }
    </script>
    """
  end
end
