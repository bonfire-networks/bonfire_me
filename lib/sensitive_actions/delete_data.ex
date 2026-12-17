defmodule Bonfire.Me.SensitiveActions.DeleteData do
  @moduledoc """
  Deleting a selection of one's own data (eg. all events, or everything older than a year) after sudo verification, while keeping the profile, its followers and its settings.

  The sudo pages carry one string, the `target`, so what to delete travels in it: `target/3` builds it from a profile, the filters that select the data and whether to tell other servers, and signs it, and `execute/1` reads it back. The target is `"<payload>~<token>"`: the payload holds the profile, filters and federate choice, and the token is a `Bonfire.Me.Auth.URIAuthToken` for that profile, named `"delete_data"` and scoped to the exact payload string, so a link whose filters were edited, or that was made for another profile, is refused. The token is valid for one hour by default (config `max_age` of this module, in milliseconds), and not after `Bonfire.Me.Auth.URIAuthToken.rotate/2` or `rotate_all/1`. The profile must also be owned by the account that is signed in, and the filters are checked again by `Bonfire.Social.BulkDelete.enqueue/4` (which also forces the subject to that profile), so a hand-made target can at most delete the account's own data.

  The payload also holds the scope, `"own"` (the default, and what a target made before there was a scope is) or `"remote"` (an instance admin pruning old remote posts); any other value is refused, and the permission to prune is checked by `Bonfire.Social.BulkDelete.enqueue/4`.

  Limitations: only a person's own profile and the `:own` and `:remote` scopes are supported; the account of a caretaker or an admin cannot delete another profile's data this way. The target holds the filters in the address of the confirm page, so very large selections are not suited to it. A signed link is a bearer credential for its hour: anyone who holds it and is signed in as that account (and passes the sudo check) can confirm it. To delete a whole profile, use `Bonfire.Me.SensitiveActions.DeleteUser`.
  """
  @behaviour Bonfire.Me.SensitiveActions.Action
  use Bonfire.Common.Localise
  use Bonfire.Common.Config
  alias Bonfire.Me.Auth.URIAuthToken
  alias Bonfire.Me.Users

  @token_name "delete_data"
  @separator "~"

  @doc """
  The signed `target` of the confirm page for deleting what `filters` select of `user`'s own data. With `federate: false` the deletions are not sent to other servers (default: they are). With `scope: :remote` it is an instance admin's prune of old remote posts (see `Bonfire.Social.BulkDelete`), which the confirm refuses to queue for anyone who may not do that; the default is `:own`. The scope is signed with the rest, so it cannot be changed in a link. Any other scope raises `ArgumentError`.

  Limitations: `filters` must be encodable as JSON (as the filters of the filters editor are). The target can only be used for the `max_age` of this module (see the moduledoc), so build it when the confirm link is shown, not earlier. An alternative that is not signed does not exist: the sudo pages only carry the `target`.
  """
  def target(user, filters, opts \\ []) do
    user_id = Bonfire.Common.Enums.id(user)

    payload =
      %{
        "user_id" => user_id,
        "filters" => json_filters(filters),
        "federate" => opts[:federate] != false,
        "scope" => scope!(opts[:scope])
      }
      |> Jason.encode!()
      |> Base.url_encode64(padding: false)

    payload <> @separator <> URIAuthToken.sign(user_id, @token_name, payload)
  end

  @impl true
  def describe(context) do
    description =
      case decode(context[:target_id]) do
        {:ok, request, issued_at} ->
          describe_selection(request, issued_at, context[:account])

        _ ->
          l("There is nothing selected to delete.")
      end

    %{
      title: l("Delete your data"),
      description: description,
      success: %{
        title: l("Data deletion requested"),
        description:
          l(
            "The data you selected is being deleted. You can follow it on your federation status page."
          )
      }
    }
  end

  @impl true
  def execute(%{account: %{id: account_id}} = context) do
    with {:ok, %{"user_id" => user_id, "filters" => filters} = request, issued_at} <-
           decode(context[:target_id]),
         %Bonfire.Data.Identity.User{} = user <- Users.get_owned_by_account(user_id, account_id),
         false <- URIAuthToken.revoked?(user, @token_name, issued_at) do
      Bonfire.Common.Utils.maybe_apply(
        Bonfire.Social.BulkDelete,
        :enqueue,
        [scope_atom(request), user, filters, [federate: request["federate"] != false]],
        fallback_return: {:error, "Missing required module: Bonfire.Social.BulkDelete"}
      )
    else
      _ -> {:error, :not_allowed}
    end
  end

  def execute(_), do: {:error, :not_allowed}

  @impl true
  def factors, do: :any

  # the payload is only read once its token is verified for that exact string, for the same profile, and not too old
  defp decode(target) when is_binary(target) do
    with [payload, token] <- String.split(target, @separator, parts: 2),
         {:ok, user_id, issued_at} <- URIAuthToken.verify(token, @token_name, payload),
         true <- fresh?(issued_at),
         {:ok, json} <- Base.url_decode64(payload, padding: false),
         {:ok, %{"user_id" => ^user_id, "filters" => filters} = request}
         when is_map(filters) <- Jason.decode(json),
         # a target made before there was a scope has none, and is an own one
         scope when scope in ["own", "remote"] <- Map.get(request, "scope", "own") do
      {:ok, Map.put(request, "scope", scope), issued_at}
    else
      _ -> {:error, :invalid_target}
    end
  end

  defp decode(_), do: {:error, :invalid_target}

  defp scope!(scope) when scope in [nil, :own, "own"], do: "own"
  defp scope!(scope) when scope in [:remote, "remote"], do: "remote"
  defp scope!(scope), do: raise(ArgumentError, "unsupported delete scope: #{inspect(scope)}")

  defp scope_atom(%{"scope" => "remote"}), do: :remote
  defp scope_atom(_), do: :own

  # issued_at is in microseconds, max_age in milliseconds
  defp fresh?(issued_at) do
    max_age = Config.get([__MODULE__, :max_age], to_timeout(hour: 1))
    System.system_time(:microsecond) - issued_at <= max_age * 1000
  end

  # without an account (nothing to count with) it is only the general text
  defp describe_selection(request, issued_at, account) do
    remote? = request["scope"] == "remote"

    general =
      if remote? do
        l(
          "This deletes copies of other instances' posts from this instance. This action cannot be undone."
        )
      else
        l(
          "This deletes the data you selected from your profile, but keeps your profile, followers and settings. This action cannot be undone."
        )
      end

    case account do
      %{id: account_id} ->
        with %Bonfire.Data.Identity.User{} = user <-
               Users.get_owned_by_account(request["user_id"], account_id),
             false <- URIAuthToken.revoked?(user, @token_name, issued_at),
             count when is_integer(count) <-
               Bonfire.Common.Utils.maybe_apply(
                 Bonfire.Social.BulkDelete,
                 :count,
                 [scope_atom(request), user, request["filters"]],
                 fallback_return: nil
               ) do
          Enum.join([count_text(count) <> "." | filter_summary(request)] ++ [general], " ")
        else
          _ -> l("There is nothing selected to delete.")
        end

      _ ->
        general
    end
  end

  defp count_text(1), do: l("1 item will be deleted")
  defp count_text(count), do: l("%{count} items will be deleted", count: count)

  # what the filters choose, in words, one sentence each
  defp filter_summary(%{"filters" => filters} = request) do
    [
      list_summary(filters["object_types"], &l("Types: %{list}.", list: &1)),
      list_summary(filters["activity_types"], &l("Actions: %{list}.", list: &1)),
      days_summary(filters["time_limit_before"], &l("Older than %{days} days.", days: &1)),
      days_summary(filters["time_limit"], &l("From the last %{days} days.", days: &1)),
      cond do
        request["scope"] == "remote" ->
          nil

        request["federate"] == false ->
          l("Other servers will not be asked to delete their copies.")

        true ->
          l("Other servers will be asked to delete their copies.")
      end
    ]
    |> Enum.reject(&is_nil/1)
  end

  defp list_summary([_ | _] = list, fun), do: list |> Enum.map_join(", ", &to_string/1) |> fun.()
  defp list_summary(_, _), do: nil

  defp days_summary(days, fun) when is_integer(days) and days > 0, do: fun.(days)
  defp days_summary(_, _), do: nil

  # as the job stores them: only what was chosen
  defp json_filters(filters) do
    Bonfire.Common.Utils.maybe_apply(Bonfire.Social.BulkDelete, :stored_filters, [filters],
      fallback_return: %{}
    )
  end
end
