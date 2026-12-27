defmodule CloudScheduler.Inventory.ChangeNotifier do
  @moduledoc "Tells open pages that an account was added or edited."

  use Ash.Notifier

  @impl true
  def notify(_notification), do: CloudScheduler.Inventory.broadcast_change()
end
