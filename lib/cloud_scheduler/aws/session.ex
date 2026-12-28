defmodule CloudScheduler.AWS.Session do
  @moduledoc """
  Clients for AWS calls. Calls about instances use the role of the account they
  are in, never the app's own. Role credentials are kept until shortly before
  they expire.

  This process only owns the table, so accounts never wait for each other.
  """

  use GenServer

  alias CloudScheduler.AWS.Reply
  alias CloudScheduler.Clock

  @table __MODULE__
  @renew_before_seconds 300
  @timeouts [receive_timeout: 15_000]

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    :ets.new(@table, [:named_table, :public, read_concurrency: true])
    {:ok, nil}
  end

  @doc "Forgets every role's credentials."
  def reset, do: :ets.delete_all_objects(@table)

  @doc "Forgets the credentials of one account's role, so that the next call gets new ones."
  def renew(account) do
    :ets.delete(@table, key(account))
    :ok
  end

  @doc "A client that acts as the account's role in one region."
  def for_account(account, region) do
    key = key(account)

    with nil <- cached(key),
         {:ok, credentials, expires_at} <- assume(account, region) do
      :ets.insert(@table, {key, credentials, expires_at})
      {:ok, client(credentials, region)}
    else
      {:cached, credentials} -> {:ok, client(credentials, region)}
      {:error, error} -> {:error, error}
    end
  end

  @doc "A client that acts as the app's own role."
  def for_app(region) do
    case Application.get_env(:cloud_scheduler, :aws_credentials, &own_credentials/0).() do
      %{access_key_id: _, secret_access_key: _} = credentials ->
        {:ok, client(credentials, region)}

      _ ->
        no_credentials()
    end
  catch
    # The library is still looking for some, and doesn't answer meanwhile.
    :exit, _reason -> no_credentials()
  end

  defp no_credentials, do: {:error, "The app has no AWS credentials of its own"}

  # Loaded only in production. See mix.exs.
  defp own_credentials, do: apply(:aws_credentials, :get_credentials, [])

  defp key(account), do: {account.role_arn, account.sts_external_id}

  defp cached(key) do
    with [{^key, credentials, expires_at}] <- :ets.lookup(@table, key),
         true <- DateTime.diff(expires_at, Clock.now()) > @renew_before_seconds do
      {:cached, credentials}
    else
      _ -> nil
    end
  end

  defp assume(account, region) do
    input = %{"RoleArn" => account.role_arn, "RoleSessionName" => "instance-scheduler"}

    input =
      if account.sts_external_id,
        do: Map.put(input, "ExternalId", account.sts_external_id),
        else: input

    # STS in the region being read: the role's own account must have the region that
    # is asked turned on, and it has this one.
    # https://docs.aws.amazon.com/IAM/latest/UserGuide/id_credentials_temp_enable-regions.html
    with {:ok, client} <- for_app(region),
         {:ok, body, _response} <- AWS.STS.assume_role(client, input, @timeouts) do
      reply = body["AssumeRoleResponse"]["AssumeRoleResult"]["Credentials"]
      {:ok, expires_at, _offset} = DateTime.from_iso8601(reply["Expiration"])

      credentials = %{
        access_key_id: reply["AccessKeyId"],
        secret_access_key: reply["SecretAccessKey"],
        token: reply["SessionToken"]
      }

      {:ok, credentials, expires_at}
    else
      {:error, error} -> {:error, "Can't assume #{account.role_arn}: #{Reply.error(error)}"}
    end
  end

  defp client(credentials, region) do
    %{
      AWS.Client.create(
        credentials.access_key_id,
        credentials.secret_access_key,
        credentials[:token],
        region
      )
      | http_client: Application.fetch_env!(:cloud_scheduler, :aws_http_client)
    }
  end
end
