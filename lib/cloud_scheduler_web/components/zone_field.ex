defmodule CloudSchedulerWeb.ZoneField do
  @moduledoc """
  A box for a time zone, which is found by typing part of its name.

  The box that people see has no name, so the app never hears what they type. Only
  choosing from the list changes the hidden input, and so the form.
  """
  use Phoenix.Component

  import CloudSchedulerWeb.CoreComponents, only: [icon: 1]

  alias Phoenix.LiveView.JS

  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :value, :string, required: true
  attr :zones, :list, required: true
  attr :class, :string, default: nil
  attr :rest, :global

  def zone_field(assigns) do
    ~H"""
    <div id={"#{@id}-field"} phx-hook=".ZoneField" class={["relative", @class]}>
      <input id={"#{@id}-value"} type="hidden" name={@name} value={@value} />
      <input
        id={@id}
        type="text"
        value={@value}
        role="combobox"
        aria-expanded="false"
        aria-autocomplete="list"
        aria-controls={"#{@id}-options"}
        phx-mounted={JS.ignore_attributes(["aria-expanded", "aria-activedescendant"])}
        autocomplete="off"
        autocapitalize="none"
        spellcheck="false"
        class="input w-full pr-10"
        {@rest}
      />
      <.icon
        name="hero-chevron-down"
        class="size-5 absolute right-3 top-1/2 -translate-y-1/2 pointer-events-none"
      />
      <div
        id={"#{@id}-list"}
        popover="manual"
        phx-update="ignore"
        class="surface fixed m-0 p-0 h-72 overflow-y-auto overscroll-contain rounded-lg border-2 border-primary text-base-content shadow-lg"
      >
        <div id={"#{@id}-options"} role="listbox" aria-label="Time zones">
          <div
            :for={{zone, number} <- Enum.with_index(@zones)}
            id={"#{@id}-option-#{number}"}
            role="option"
            aria-selected="false"
            data-zone={zone}
            class="px-3 py-2 cursor-pointer wrap-anywhere hover:bg-base-200 aria-selected:font-bold data-active:bg-primary data-active:text-primary-content"
          >
            {zone}
          </div>
        </div>
        <p role="status" data-none class="px-3 empty:hidden py-2 wrap-anywhere"></p>
      </div>
    </div>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".ZoneField">
      const gap = 4
      // "new york" and "america/new" both find America/New_York.
      const plain = text => text.toLowerCase().replace(/[_\/\s]+/g, " ").trim()

      export default {
        mounted() {
          this.hidden = this.el.querySelector("input[type=hidden]")
          this.input = this.el.querySelector("[role=combobox]")
          this.list = this.el.querySelector("[popover]")
          this.options = this.list.querySelector("[role=listbox]")
          this.none = this.list.querySelector("[data-none]")
          this.all = [...this.options.children]
          this.found = this.all
          this.open = false

          this.input.addEventListener("click", () => {
            if (this.open) return
            this.show()
            this.input.select()
          })
          this.input.addEventListener("input", event => {
            event.stopPropagation()
            this.show()
            this.filter()
          })
          this.input.addEventListener("change", event => event.stopPropagation())
          this.input.addEventListener("keydown", event => this.key(event))
          this.input.addEventListener("focusout", () => {
            // Going to another window and back changes nothing.
            if (document.activeElement !== this.input) this.leave()
          })
          // So that the box keeps the focus.
          this.list.addEventListener("mousedown", event => event.preventDefault())
          this.list.addEventListener("click", event => {
            const option = event.target.closest("[role=option]")
            if (option) this.choose(option)
          })
          // Scrolling the list itself moves nothing else.
          this.follow = event => { if (event.target !== this.list) this.place() }
          this.elsewhere = event => { if (!this.el.contains(event.target)) this.leave() }
        },
        updated() {
          if (!this.open) this.input.value = this.hidden.value
        },
        destroyed() { this.unfollow() },
        key(event) {
          const steps = {ArrowUp: -1, ArrowDown: 1}[event.key]
          if (event.key === "Escape" && this.open) {
            // The window that the box is in stays open.
            event.stopPropagation()
            this.close()
          } else if (event.key === "Enter") {
            if (!this.open) this.show()
            else if (this.active) this.choose(this.active)
          } else if (steps && !this.open) {
            this.show()
          } else if (steps) {
            const last = this.found.length - 1
            const next = this.found.indexOf(this.active) + steps
            this.activate(this.found[Math.max(0, Math.min(next, last))])
          } else {
            return
          }
          event.preventDefault()
        },
        show() {
          if (this.open) return
          this.open = true
          this.arrange(this.all)
          this.all.forEach(el => el.setAttribute("aria-selected", el.dataset.zone === this.hidden.value))
          this.list.showPopover()
          this.input.setAttribute("aria-expanded", "true")
          this.place()
          this.activate(this.all.find(el => el.dataset.zone === this.hidden.value), "center")
          window.addEventListener("scroll", this.follow, true)
          window.addEventListener("resize", this.follow)
          document.addEventListener("pointerdown", this.elsewhere, true)
        },
        // Someone who has typed a whole name has chosen it.
        leave() {
          const typed = this.all.find(el => plain(el.dataset.zone) === plain(this.input.value))
          if (this.open && typed) this.choose(typed)
          else this.close()
        },
        // What was typed but not chosen is gone, and the box says what holds.
        close() {
          this.input.value = this.hidden.value
          if (!this.open) return
          this.open = false
          this.unfollow()
          this.activate(null)
          this.list.hidePopover()
          this.input.setAttribute("aria-expanded", "false")
        },
        unfollow() {
          window.removeEventListener("scroll", this.follow, true)
          window.removeEventListener("resize", this.follow)
          document.removeEventListener("pointerdown", this.elsewhere, true)
        },
        choose(option) {
          const zone = option.dataset.zone
          // Someone else may have just locked the instance.
          const changed = zone !== this.hidden.value && !this.input.matches(":disabled")
          if (changed) this.hidden.value = zone
          this.close()
          if (changed) this.hidden.dispatchEvent(new Event("input", {bubbles: true}))
        },
        filter() {
          const text = plain(this.input.value)
          const starts = zone => ` ${zone.replace(/-/g, " ")}`.includes(` ${text.replace(/-/g, " ")}`)
          const names = this.all.map(el => [el, plain(el.dataset.zone)]).filter(([, zone]) => zone.includes(text))
          // First those with a word that begins with the text.
          this.arrange([
            ...names.filter(([, zone]) => starts(zone)),
            ...names.filter(([, zone]) => !starts(zone)),
          ].map(([el]) => el))
          this.none.textContent = this.found.length ? "" :
            `No time zone has “${this.input.value.trim()}” in its name. Try a big city nearby, such as London.`
          this.list.scrollTop = 0
          this.activate(this.found[0])
        },
        arrange(found) {
          this.found = found
          this.none.textContent = ""
          this.all.forEach(el => { el.hidden = !found.includes(el) })
          this.options.append(...found)
        },
        activate(option, block = "nearest") {
          if (this.active) this.active.removeAttribute("data-active")
          this.active = option
          if (!option) return this.input.removeAttribute("aria-activedescendant")
          option.setAttribute("data-active", "")
          this.input.setAttribute("aria-activedescendant", option.id)
          // Only the list may scroll, and never the page.
          const [top, height, room] = [option.offsetTop, option.offsetHeight, this.list.clientHeight]
          if (block === "center") this.list.scrollTop = top - (room - height) / 2
          else if (top < this.list.scrollTop) this.list.scrollTop = top
          else if (top + height > this.list.scrollTop + room) this.list.scrollTop = top + height - room
        },
        // Below the box, or above it if there is more room, and never over it.
        place() {
          const box = this.input.getBoundingClientRect()
          const scrolled = this.list.scrollTop
          this.list.style.height = ""
          this.list.style.width = `${box.width}px`
          this.list.style.left = `${box.left}px`
          const full = this.list.offsetHeight
          const [below, above] = [innerHeight - box.bottom - 2 * gap, box.top - 2 * gap]
          const under = below >= full || below >= above
          const height = Math.min(full, Math.max(under ? below : above, 0))
          this.list.style.height = `${height}px`
          this.list.scrollTop = scrolled
          this.list.style.top = `${under ? box.bottom + gap : box.top - gap - height}px`
        }
      }
    </script>
    """
  end
end
