defmodule CloudScheduler.AlertChannels do
  @moduledoc """
  Which Slack channels get the alerts of an account: the default channel of the app, and the
  account's specific one. SPEC.md, section 6.
  """

  @doc "How a channel is kept: without spaces around it or a \"#\" in front. Nil if that is nothing."
  def clean(text) do
    case text |> to_string() |> String.trim() |> String.trim_leading("#") |> String.trim() do
      "" -> nil
      name -> name
    end
  end

  @mistake "Type the name or ID of one channel, such as ops."

  @doc "The only thing that can be wrong with one."
  def mistake, do: @mistake

  @doc "What is wrong with a clean one, or nil."
  def mistake(name) do
    if name != nil and (String.length(name) > 200 or name =~ ~r/[\s,]/),
      do: @mistake
  end

  @doc "The channels for an instance without one of its own, each with what it is."
  def routes(specific, override?, default) do
    specific = clean(specific)
    default = if override?, do: nil, else: clean(default)

    if default != nil and default == specific do
      [{default, "Default and specific"}]
    else
      for {name, what} <- [{default, "Default channel"}, {specific, "Specific channel"}],
          name != nil,
          do: {name, what}
    end
  end

  @doc "What to do when `routes/3` has none."
  def fix(override?, default) do
    case {override?, clean(default)} do
      {false, _none} -> "Add a specific channel, or a default channel in Settings."
      {true, nil} -> "Add a specific channel."
      {true, _default} -> "Add a specific channel, or turn Override off."
    end
  end

  @doc """
  Who is to be told about an instance with these tags. Each list is for one message, which
  goes to the first in it that works. `tag_key` is that of the tag that names a channel, or nil.
  """
  def groups(account, tags, default, tag_key) do
    default = if account.override_default_channel, do: nil, else: clean(default)
    tagged = clean(tag_key && tags[tag_key])

    own =
      [tagged, clean(account.specific_slack_channel)]
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    # The default channel gets a message of its own, unless the instance's tag names it too.
    groups =
      if default != nil and List.first(own) == default,
        do: [own],
        else: [List.wrap(default), own -- [default]]

    Enum.reject(groups, &(&1 == []))
  end

  defmodule CleanSpecific do
    @moduledoc false
    use Ash.Resource.Change

    alias Ash.Changeset
    alias CloudScheduler.AlertChannels

    @field :specific_slack_channel

    @impl true
    def change(changeset, _opts, _context) do
      if Changeset.changing_attribute?(changeset, @field) do
        name = AlertChannels.clean(Changeset.get_attribute(changeset, @field))
        changeset = Changeset.force_change_attribute(changeset, @field, name)

        case AlertChannels.mistake(name) do
          nil -> changeset
          mistake -> Changeset.add_error(changeset, field: @field, message: mistake)
        end
      else
        changeset
      end
    end
  end
end
