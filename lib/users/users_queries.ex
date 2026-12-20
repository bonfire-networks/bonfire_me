defmodule Bonfire.Me.Users.Queries do
  @moduledoc "Queries for `Bonfire.Me.Users`"

  import Untangle
  import Ecto.Query
  # alias Bonfire.Me.Integration
  # alias Bonfire.Me.Users
  alias Bonfire.Data.Identity.User
  alias Bonfire.Data.Identity.Account
  alias Bonfire.Data.Identity.Accounted
  use Bonfire.Common.Utils
  import Bonfire.Common.Extend
  import EctoSparkles

  use Arrows

  @behaviour Bonfire.Common.QueryModule
  def schema_module, do: User
  def context_module, do: Bonfire.Me.Users

  @doc """
  Queries for a user based on the given filter.

  ## Examples

      iex> Bonfire.Me.Users.Queries.query(id: "some_id")

      iex> Bonfire.Me.Users.Queries.query(username: "some_username")

      iex> Bonfire.Me.Users.Queries.query(:invalid_filter)
      {:error, "Could not query"}
  """
  def query(filters, _opts \\ [])
  def query({:id, id}, opts), do: by_id(id, opts)
  def query({:username, username}, opts), do: by_username_or_id(username, opts)
  def query([filter], opts), do: query(filter, opts)

  def query(filter, _opts) do
    error(filter, "No such filter defined")
    {:error, "Could not query"}
  end

  # defp query(), do: from(u in User, as: :user)

  def base_query do
    from(u in User,
      as: :user
      # join: a in assoc(u, :accounted),
      # join: c in assoc(u, :character), as: :character,
      # join: p in assoc(u, :profile), as: :profile,
      # left_join: ic in assoc(p, :icon),
      # left_join: ia in assoc(u, :instance_admin),
      # preload: [instance_admin: ia, character: c, profile: {p, [icon: ic]}]
    )
  end

  @doc """
  Searches for users based on a text string.

  ## Examples

      iex> Bonfire.Me.Users.Queries.search("userna")
  """
  def search(text, opts \\ []) when is_binary(text) do
    query =
      (opts[:query] || base_query())
      |> proload([
        # :instance_admin,
        :character,
        # : [:icon]
        :profile
      ])
      |> or_where(
        [profile: p, character: c],
        ilike(p.name, ^"#{text}%") or
          ilike(p.name, ^"% #{text}%") or
          ilike(p.summary, ^"#{text}%") or
          ilike(p.summary, ^"% #{text}%") or
          ilike(c.username, ^"#{text}%") or
          ilike(c.username, ^"% #{text}%")
      )
      |> prepend_order_by([profile: p, character: c], [
        {:desc,
         fragment(
           "(? <% ?)::int + (? <% ?)::int + (? <% ?)::int",
           ^text,
           c.username,
           ^text,
           p.name,
           ^text,
           p.summary
         )}
      ])

    if opts[:local_only] do
      query
      |> join_peered()
      |> where([peered: p], is_nil(p.id))
    else
      query
    end
  end

  # def search(text) when is_binary(text) do
  #   from(u in User,
  #     as: :user,
  #     # join: a in assoc(u, :accounted),
  #     join: c in assoc(u, :character),
  #     join: p in assoc(u, :profile),
  #     left_join: ic in assoc(p, :icon),
  #     left_join: ia in assoc(u, :instance_admin),
  #     preload: [instance_admin: ia, character: c, profile: {p, [icon: ic]}],
  #     where:
  #       ilike(p.name, ^"#{text}%") or
  #         ilike(p.name, ^"% #{text}%") or
  #         ilike(c.username, ^"#{text}%") or
  #         ilike(c.username, ^"% #{text}%")
  #   )
  # end

  @doc """
  Returns for the current user based on the user ID.

  ## Examples

      iex> Bonfire.Me.Users.Queries.current("user_id")
  """
  def current(user_id), do: by_username_or_id(user_id, :current)

  @doc """
  Returns for the current user based on the user ID and account ID.

  ## Examples

      iex> Bonfire.Me.Users.Queries.current("user_id", "account_id")
  """
  def current(user_id, account_id) when is_binary(account_id) do
    base_by_id(user_id)
    # NOTE: this to avoid loading the wrong account in the case of SharedUser
    |> reusable_join(
      :left,
      [user],
      accounted in Accounted,
      as: :accounted,
      on:
        accounted.account_id == ^account_id and
          accounted.id == user.id
    )
    |> reusable_join(
      :left,
      [accounted: accounted],
      account in Account,
      as: :account,
      on: accounted.account_id == account.id
    )
    |> user_proloads(:current)
  end

  def current(user_id, _), do: current(user_id)

  @doc "Loads a profile only for its owning account; shared-profile caretakers are not owners."
  def current_owned_by_account(user_id, account_id) do
    current(user_id, account_id)
    |> where([accounted: accounted], not is_nil(accounted.id))
  end

  @doc "Like `current/2` but only matching when the account actually has access to the user: their own accounted row, or a caretaker-account link when acting as a shared user (the switch-user list includes those via `SharedUsers.by_account`). `current/2` is a loader whose account join merely selects the preloaded context; use this for user/account pairings that come from untrusted input."
  def current_in_account(user_id, account_id) when is_binary(account_id) do
    current(user_id, account_id)
    |> scope_to_account(account_id)
  end

  defp scope_to_account(query, account_id) do
    if maybe_module(Bonfire.Me.SharedUsers) do
      query
      |> reusable_join(:left, [user], su in assoc(user, :shared_user), as: :shared_user)
      |> reusable_join(:left, [shared_user: su], ca in assoc(su, :caretaker_accounts),
        as: :caretaker_account,
        on: ca.id == ^account_id
      )
      |> where(
        [accounted: accounted, caretaker_account: ca],
        not is_nil(accounted.id) or not is_nil(ca.id)
      )
    else
      where(query, [accounted: accounted], not is_nil(accounted.id))
    end
  end

  def base_by_id(id) when is_binary(id), do: from(u in User, as: :user, where: u.id == ^id)

  @doc """
  Gets a user by ID.

  ## Examples

      iex> Bonfire.Me.Users.Queries.by_id("user_id")
  """
  def by_id(id, opts \\ []),
    do:
      base_by_id(id)
      |> user_proloads(opts)

  @doc """
  Builds a query for fetching multiple users by their IDs.

  ## Examples

      iex> Bonfire.Me.Users.Queries.by_ids(["id1", "id2"])
  """
  def by_ids(ids, opts \\ []) when is_list(ids) do
    from(u in User, as: :user, where: u.id in ^ids)
    |> user_proloads(opts)
  end

  @doc """
  Finds a user by username or ID.

  ## Examples

      iex> Bonfire.Me.Users.Queries.by_username_or_id("username_or_id")
  """
  def by_username_or_id(username_or_id, opts \\ []) do
    if Types.is_uid?(username_or_id),
      do: by_id(username_or_id, opts),
      else: by_username_query(username_or_id, opts)
  end

  @doc """
  Finds a user by username.

  ## Examples

      iex> Bonfire.Me.Users.Queries.by_username_query("username")
  """
  def by_username_query(username, opts \\ []) do
    from(u in User, as: :user)
    |> user_proloads(opts)
    |> where([character: c], c.username == ^username)
  end

  @doc """
  Finds a user by username or user ID and account ID.

  ## Examples

      iex> Bonfire.Me.Users.Queries.by_user_and_account("username_or_user_id", "account_id")
  """
  def by_user_and_account(username_or_user_id, account_id) do
    if user_id = Types.uid(username_or_user_id) do
      # if module = maybe_module(Bonfire.Me.SharedUsers) do # TODO
      #   module.by_username_and_account_query(user_id, account_id)
      # else
      from(u in User, as: :user)
      |> user_proloads(:local)
      |> where([account: account], account.id == ^Types.uid(account_id))
      |> where([character: c], c.id == ^user_id)

      # end
    else
      module = maybe_module(Bonfire.Me.SharedUsers)

      if module && module_enabled?(Bonfire.Data.SharedUser) do
        module.by_username_and_account_query(username_or_user_id, account_id)
      else
        from(u in User, as: :user)
        |> user_proloads(:local)
        |> where([account: account], account.id == ^Types.uid(account_id))
        |> where([character: c], c.username == ^username_or_user_id)
      end
    end
  end

  @doc """
  Finds users by account ID.

  ## Examples

      iex> Bonfire.Me.Users.Queries.by_account("account_id")
  """
  def by_account(account_id, opts \\ []) do
    from(u in User, as: :user)
    |> user_proloads(:local)
    |> where([account: account], account.id == ^Types.uid!(account_id))
    |> maybe_exclude_user_id(opts)
  end

  def maybe_exclude_user_id(query, opts) do
    case opts[:exclude_user_id] do
      nil -> query
      exclude_id -> where(query, [u], u.id != ^exclude_id)
    end
  end

  @doc """
  Finds a user by canonical URI.

  ## Examples

      iex> Bonfire.Me.Users.Queries.by_canonical_uri("canonical_uri")
  """
  def by_canonical_uri(canonical_uri, opts \\ []) do
    from(u in User, as: :user)
    |> user_proloads(opts)
    |> where([peered: p], p.canonical_uri == ^canonical_uri)
  end

  def user_proloads(query, :current) do
    user_proloads(query, :minimal)
    # NOTE: we load account and its settings here so the LoadCurrentUser LivePlug can set the current_account without a separate query
    |> proload([:settings, account: {"account_", [:settings, :instance_admin]}])
    |> user_proloads(:shared_user)

    # |> proload(accounted: [account: [:settings]])
  end

  def user_proloads(query, :local) do
    user_proloads(query, :locals)
    |> proload([
      :account
    ])
  end

  def user_proloads(query, :locals) do
    user_proloads(query, :admins)
    |> proload([
      # :settings,
      # character: [:follow_count],
    ])
  end

  def user_proloads(query, :admins) do
    user_proloads(query, :minimal)
    |> proload([
      :instance_admin
    ])
  end

  def user_proloads(query, :profile) do
    user_proloads(query, :default)
    |> proload([
      :instance_admin,
      profile: [:icon, :image]
    ])
  end

  def user_proloads(query, :minimal) do
    # `character.peered` for locality (reused by :local/:locals/:admins/:current, incl. current_user)
    proload(query,
      character: [:peered],
      profile: [:icon]
    )
  end

  def user_proloads(query, :internal) do
    proload(query, [
      :instance_admin,
      character: [:peered]
    ])
  end

  def user_proloads(query, :shared_user) do
    if maybe_module(Bonfire.Me.SharedUsers) do
      proload(query, [
        :shared_user
      ])
    else
      query
    end
  end

  def user_proloads(query, opts) when is_list(opts) do
    user_proloads(query, e(opts, :preload, :default))
  end

  def user_proloads(query, _default) do
    query
    |> proload(
      profile: [:icon],
      character: [:peered]
    )
  end

  @doc """
  Counts the number of users.

  ## Examples

      iex> Bonfire.Me.Users.Queries.count(:all)

      iex> Bonfire.Me.Users.Queries.count(:local)

      iex> Bonfire.Me.Users.Queries.count(:remote)
  """
  def count(:local) do
    count(nil)
    |> join_peered()
    |> where([peered: p], is_nil(p.id))
  end

  def count(:remote) do
    count(nil)
    |> join_peered()
    |> where([peered: p], not is_nil(p.id))
  end

  # people who can sign in, not the instance's federation bot or other users with no account
  def count(:with_account) do
    count(nil)
    |> join(:inner, [u], ac in assoc(u, :accounted), as: :accounted)
  end

  def count(_) do
    select(User, [u], count(u.id))
  end

  @doc """
  Returns the query to list admin users.
  """
  def admins(opts \\ []) do
    from(u in User, as: :user)
    |> user_proloads(e(opts, :preload, :admins))
    |> where([instance_admin: ia], ia.is_instance_admin == true)
    |> exclude_ids(e(opts, :exclude_ids, nil))
  end

  defp exclude_ids(query, [_ | _] = ids), do: where(query, [user: u], u.id not in ^ids)
  defp exclude_ids(query, _), do: query

  @doc """
  Returns the query to list the users who hold `verb` for the whole instance, as `Bonfire.Boundaries.can?(user, verb, :instance)` says they do: an admin (the account flag is read before any grant), or whoever is granted the verb on the instance ACL, directly or through a circle they are in, unless they are denied it the same way. The roles of the instance (the admin and mod circles, or any other) give it by grants, so they are all covered.
  """
  def instance_wide(verb, opts \\ []) do
    acl = Bonfire.Boundaries.Scaffold.Instance.instance_acl()
    verb_id = Bonfire.Boundaries.Verbs.get_id!(verb)
    granted = instance_wide_subjects(acl, verb_id, true)
    denied = instance_wide_subjects(acl, verb_id, false)

    from(u in User, as: :user)
    |> user_proloads(e(opts, :preload, :admins))
    |> where(
      [user: u, instance_admin: ia],
      ia.is_instance_admin == true or
        ((u.id in subquery(granted) or
            exists(
              from(e in Bonfire.Data.AccessControl.Encircle,
                where: e.subject_id == parent_as(:user).id and e.circle_id in subquery(granted)
              )
            )) and
           not (u.id in subquery(denied) or
                  exists(
                    from(e in Bonfire.Data.AccessControl.Encircle,
                      where:
                        e.subject_id == parent_as(:user).id and e.circle_id in subquery(denied)
                    )
                  )))
    )
  end

  defp instance_wide_subjects(acl, verb_id, value) do
    from(g in Bonfire.Data.AccessControl.Grant,
      where: g.acl_id == ^acl and g.verb_id == ^verb_id and g.value == ^value,
      select: g.subject_id
    )
  end

  @doc """
  Lists all users, or local or remote users, or users by instance ID.

  ## Examples

      iex> Bonfire.Me.Users.Queries.list(:all)

      iex> Bonfire.Me.Users.Queries.list(:local)

      iex> Bonfire.Me.Users.Queries.list(:remote)

      iex> Bonfire.Me.Users.Queries.list({:instance, "instance_id"})
  """
  def list(:local) do
    list(nil)
    |> join_peered()
    |> where([peered: p], is_nil(p.id))
  end

  def list(:remote) do
    list(nil)
    |> join_peered()
    |> where([peered: p], not is_nil(p.id))
  end

  def list({:instance, id}) do
    list(nil)
    |> join_peered()
    |> reusable_join(:left, [peered: p], peer in assoc(p, :peer), as: :peer)
    |> where([peer: p], p.id == ^id)
  end

  def list(_) do
    from(u in User,
      as: :user,
      # join: a in assoc(u, :accounted),
      join: c in assoc(u, :character),
      as: :character,
      # left: a user with no profile row is still a user
      left_join: p in assoc(u, :profile),
      left_join: ic in assoc(p, :icon),
      left_join: ia in assoc(u, :instance_admin),
      #  TODO: in config
      where:
        u.id not in ^maybe_apply(
          Bonfire.Federate.ActivityPub.AdapterUtils,
          :service_character_ids,
          [],
          fallback_return: []
        ),
      preload: [instance_admin: ia, character: c, profile: {p, [icon: ic]}]
    )
  end

  @doc "Narrows a users query to the shared users (the ones that organisations and teams are) when `shared?` is `true`, or to the users that are not shared when it is `false`."
  def shared(query, shared?) when is_boolean(shared?) do
    query = reusable_join(query, :left, [user: u], su in assoc(u, :shared_user), as: :shared_user)

    if shared? do
      where(query, [shared_user: su], not is_nil(su.id))
    else
      where(query, [shared_user: su], is_nil(su.id))
    end
  end

  def join_peered(q) do
    q
    |> reusable_join(:left, [u], character in assoc(u, :character), as: :character)
    |> reusable_join(:left, [character: c], peered in assoc(c, :peered), as: :peered)
  end
end
