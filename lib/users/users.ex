defmodule Bonfire.Me.Users do
  @moduledoc """
  A User represents a visible identity within the system belonging to an Account (see `Bonfire.Me.Accounts`) and having a Profile (see `Bonfire.Me.Profiles`) and a Character identified by a username (see `Bonfire.Me.Characters`).
  """

  use Arrows
  use Bonfire.Common.Utils
  alias Bonfire.Me.Integration
  import Integration
  import Ecto.Query, only: [limit: 2]
  import Bonfire.Boundaries.Queries
  # alias ActivityPub.Actor
  alias Bonfire.Data.Identity.Account
  alias Bonfire.Data.Identity.User

  alias Bonfire.Me.Characters
  alias Bonfire.Me.Profiles
  alias Bonfire.Me.Users.Queries
  alias Bonfire.Me.Accounts

  alias Bonfire.Boundaries.Circles
  alias Bonfire.Common.Utils
  alias Ecto.Changeset
  alias Needle.Changesets
  # alias Needle.ULID

  @type changeset_name :: :create
  @type changeset_extra :: Account.t() | :remote | :no_account | :no_account

  @behaviour Bonfire.Common.ContextModule
  def schema_module, do: User
  def query_module, do: Bonfire.Me.Users.Queries

  @behaviour Bonfire.Federate.ActivityPub.FederationModules
  def federation_module, do: ["Person", "Author"]

  ### Queries

  @doc """
  Gets the current user by ID.

  ## Examples

      iex> Bonfire.Me.Users.get_current(nil)
      nil

      > Bonfire.Me.Users.get_current("user_id")
      %Bonfire.Data.Identity.User{}
  """
  def get_current(nil), do: nil

  def get_current(id) when is_binary(id),
    do: repo().maybe_one(Queries.current(id)) |> Characters.mark_as(:local)

  # NOTE: account_id only selects which account context gets preloaded (SharedUser disambiguation); it does NOT check membership. Use `get_in_account/2` when the pairing comes from untrusted input.
  def get_current(id, account_id) when is_binary(id),
    do: repo().maybe_one(Queries.current(id, Types.uid(account_id))) |> Characters.mark_as(:local)

  def get_current(_, _), do: nil

  @doc "Loads a profile for an owner-only operation. Unlike `get_in_account/2`, caretaker access to a shared profile does not qualify. Missing or malformed identifiers return nil."
  def get_owned_by_account(user_id, account_id) do
    with user_id when is_binary(user_id) <- Types.uid(user_id),
         account_id when is_binary(account_id) <- Types.uid(account_id) do
      Queries.current_owned_by_account(user_id, account_id)
      |> repo().maybe_one()
      |> Characters.mark_as(:local)
    else
      _ -> nil
    end
  end

  @doc "Like `get_current/2`, but only returns the user when the account actually has access to it: its own user, or a shared user it caretakes. Use for user/account pairings from untrusted input (e.g. URL params); the session's pairing was already validated when written."
  def get_in_account(id, account_id) when is_binary(id) and is_binary(account_id),
    do:
      repo().maybe_one(Queries.current_in_account(id, Types.uid(account_id)))
      |> Characters.mark_as(:local)

  def get_in_account(_, _), do: nil

  @doc """
  Fetches the current user by ID.

  ## Examples

      > Bonfire.Me.Users.fetch_current("user_id")
      %Bonfire.Data.Identity.User{}
  """
  def fetch_current(id), do: repo().single(Queries.current(id))

  # def query(filters, opts \\ [])
  # def query([id: id], opts) when is_binary(id), do: by_id(id, opts)
  # def query(filters, opts) when is_binary(term) do
  #   Queries.query(filters, opts)
  # end

  @doc """
  Gets a user by ID.

  ## Examples

      > Bonfire.Me.Users.by_id("user_id")
      %Bonfire.Data.Identity.User{}

      > Bonfire.Me.Users.by_id(["user_id"])
      %Bonfire.Data.Identity.User{}
  """
  def by_id(id, opts \\ [])

  def by_id(id, opts) when is_binary(id),
    do: repo().single(Queries.by_id(id, opts))

  def by_id([id], opts), do: by_id(id, opts)

  @doc """
  Gets multiple users by their IDs.

  ## Examples

      > Bonfire.Me.Users.by_ids(["user_id1", "user_id2"])
      [%Bonfire.Data.Identity.User{}, ...]
  """
  def by_ids(ids, opts \\ []) when is_list(ids) do
    if ids == [] do
      []
    else
      Queries.by_ids(ids, opts)
      |> repo().all()
    end
  end

  @doc """
  Finds a user by `username`, `@username`, `username@this-instance` or `username@remote.domain`;
  a remote one is fetched over webfinger when ActivityPub is enabled. Used by Mastodon's
  `/api/v1/accounts/lookup`, through GraphQL `user(filter: {username:})`.
  """
  def by_acct(acct) when is_binary(acct) do
    acct = String.trim_leading(acct, "@")

    case String.split(acct, "@", parts: 2) do
      [username, domain] -> by_acct(username, domain)
      [username] -> by_username(username)
    end
  end

  def by_acct(_), do: {:error, :not_found}

  defp by_acct("", _domain), do: {:error, :not_found}

  defp by_acct(username, domain) do
    if domain == Bonfire.Common.URIs.base_domain() do
      by_username(username)
    else
      fetch_remote_by_acct("#{username}@#{domain}")
    end
  end

  defp fetch_remote_by_acct(webfinger) do
    if module_enabled?(ActivityPub.Actor) do
      with {:ok, actor} <- ActivityPub.Actor.fetch_by_username(webfinger),
           pointer_id when not is_nil(pointer_id) <- e(actor, :pointer_id, nil) do
        by_id(pointer_id)
      else
        _ -> {:error, :not_found}
      end
    else
      {:error, :not_found}
    end
  end

  @doc """
  Gets a user by username.

  ## Examples

      > Bonfire.Me.Users.by_username("username")
      %Bonfire.Data.Identity.User{}
  """
  # FIXME: if the username looks like a valid ULID, it will actually go looking for the wrong thing and not find them.
  def by_username(username, opts \\ []) when is_binary(username) do
    # info(self(), username)
    # info(repo())
    Queries.by_username_or_id(username, opts[:preload])
    # |> debug()
    |> repo().single()
  end

  @doc """
  Gets a user by canonical URI.

  ## Examples

      > Bonfire.Me.Users.by_canonical_uri("http://example.com")
      %Bonfire.Data.Identity.User{}
  """
  def by_canonical_uri(uri) when is_binary(uri) do
    Queries.by_canonical_uri(uri)
    # |> info(repo())
    |> repo().single()

    # |> info(uri)
  end

  @doc """
  Gets a user by username, raising an error if not found.

  ## Examples

      > Bonfire.Me.Users.by_username!("username")
      %Bonfire.Data.Identity.User{}
  """
  def by_username!(username, opts \\ []) when is_binary(username),
    do: repo().one(Queries.by_username_or_id(username, opts))

  @doc """
  Gets users by account.

  ## Examples

      > Bonfire.Me.Users.by_account(%Bonfire.Data.Identity.Account{id: "account_id"})
      [%Bonfire.Data.Identity.User{}]

      > Bonfire.Me.Users.by_account!("account_id")
      [%Bonfire.Data.Identity.User{}]
  """
  def by_account(account, opts \\ []) do
    if module = maybe_module(Bonfire.Me.SharedUsers) do
      module.by_account(account, opts)
    else
      own_by_account(account, opts)
    end
  end

  def by_account!(account, opts \\ []) do
    by_account(account, opts)
    |> check_active!()
  end

  @doc "The profiles the account owns, without ones shared with it (`Bonfire.Me.SharedUsers`), eg. for an account-wide `undiscoverable` setting."
  def own_by_account(account_id, opts \\ []),
    do: Queries.by_account(account_id, opts) |> repo().many()

  def ids_by_account(account_id, opts \\ []),
    do: Queries.by_account(account_id, opts) |> repo().pluck(:id)

  @doc """
  Gets a user by username or user ID and account ID, useful for switch-user functionality.

  Will throw an error if any of the account's users is blocked instance-wide by admins.

  ## Examples

      > Bonfire.Me.Users.by_user_and_account("username", "account_id")
      {:ok, %Bonfire.Data.Identity.User{}}
  """
  def by_user_and_account(username_or_user_id, account_id) do
    # check that none of the account's users have been disabled by instance admin - FIXME: can we do it without querying the full list of users?
    check_active!(ids_by_account(account_id))

    with {:ok, user} <-
           repo().single(Queries.by_user_and_account(username_or_user_id, account_id)) do
      # check if user isn't blocked instance-wide (already done above)
      #  {:ok, _} <- check_active(user) do
      {:ok, user}
    end
  end

  @doc """
  Checks if a user is active.

  ## Examples

      > Bonfire.Me.Users.is_active?(user)

  """
  def is_active?(user), do: !Bonfire.Boundaries.Blocks.is_blocked?(user, :ghost, :instance_wide)

  @doc """
  Checks if users are active.

  ## Examples

      iex> Bonfire.Me.Users.check_active([user1])
      [{:ok, %Bonfire.Data.Identity.User{}}]

      iex> Bonfire.Me.Users.check_active(user)
      {:ok, %Bonfire.Data.Identity.User{}}
  """
  # Enum.map(users, &check_active/1)
  def check_active(users) when is_list(users),
    do: Bonfire.Boundaries.Blocks.reject_blocked(users, :ghost, :instance_wide)

  def check_active(user) do
    if is_active?(user), do: {:ok, user}, else: {:error, :inactive_user}
  end

  # Enum.map(users, &check_active!/1)
  def check_active!(users) when is_list(users),
    do: Bonfire.Boundaries.Blocks.check_blocked!(users, :ghost, :instance_wide, :inactive_user)

  def check_active!(user) when is_map(user) or is_binary(user) do
    if is_active?(user), do: user, else: throw(:inactive_user)
  end

  def check_active!(other), do: other

  @doc """
  Resolves a user id or (`@`-optional, with or without a leading `@`) username to an existing LOCAL user, or `nil`. A `name@domain` handle is local only when `domain` is this instance's own; a remote domain (or an email address) is rejected. Resolution only — does NOT preload the account (that is an `Accounts` concern; use `Accounts.preload_account/1` if you need it). Shared by the shared-user invite flow and the profile-transfer target resolution.
  """
  def local_by_id_or_username(id_or_username) do
    id_or_username = id_or_username |> to_string() |> String.trim() |> String.trim_leading("@")

    cond do
      id_or_username == "" ->
        nil

      # a remaining "@" is a `name@domain` handle: LOCAL only when the domain is ours, otherwise a
      # remote actor (or an email) — reject
      String.contains?(id_or_username, "@") ->
        case String.split(id_or_username, "@") do
          [name, domain] when name != "" ->
            if local_domain?(domain), do: from_ok(by_username(name), on_error: nil), else: nil

          _ ->
            nil
        end

      Bonfire.Common.Types.is_ulid?(id_or_username) ->
        from_ok(by_id(id_or_username), on_error: nil)

      true ->
        from_ok(by_username(id_or_username), on_error: nil)
    end
  end

  # whether `domain` is this instance's own domain (so a `name@domain` handle is a local user, not remote)
  defp local_domain?(domain) do
    domain = domain |> to_string() |> String.trim() |> String.downcase()
    local = Bonfire.Common.URIs.base_domain() |> to_string() |> String.downcase()
    local_host = local |> String.split(":") |> List.first()
    domain != "" and domain in [local, local_host]
  end

  @doc """
  Throws if `account` is already at its `max_per_account` cap of user profiles, unless `opts[:skip_max_per_account]` is set or `can_exceed_max_per_account?/2` says the account may have more (pass `current_user:` and `account_users:` in `opts` for it). Returns the list of the account's existing user ids (so callers can reuse it, e.g. for `check_active!`).
  """
  def check_max_per_account!(account, opts \\ []) do
    existing_users_for_account = ids_by_account(account)

    if !opts[:skip_max_per_account] and
         max_per_account() <= length(existing_users_for_account) and
         !can_exceed_max_per_account?(account, opts),
       do:
         throw(
           "You have reached the maximum number of user profiles you can create. Please contact your instance admins."
         )

    existing_users_for_account
  end

  @doc """
  Whether `account` may have more user profiles than `max_per_account`: when the account is an instance admin, or when one of its profiles may `:invite` on the instance (instance moderators may by default, and so may anyone with a custom instance role that grants it). The signed-in profile (`opts[:current_user]`) is checked before the account's other profiles.

  It costs one query for the admin flag when `account` doesn't have `instance_admin` loaded, then one `can?` check per profile in the worst case, so ask only when the account is at its cap, as `check_max_per_account!/2` does. Pass the account's profiles as `opts[:account_users]` when they are already loaded, else they are fetched. It does not cover other reasons to skip the cap (eg. an admin moving a profile into someone else's account): for those pass `skip_max_per_account: true` to `check_max_per_account!/2`.
  """
  def can_exceed_max_per_account?(account, opts \\ []) do
    current_user = current_user(opts)

    Accounts.is_admin!(account) == true or
      can_invite_on_instance?(current_user) or
      (opts[:account_users] || by_account(account))
      |> Enum.reject(&(id(&1) == id(current_user)))
      |> Enum.any?(&can_invite_on_instance?/1)
  end

  defp can_invite_on_instance?(nil), do: false

  defp can_invite_on_instance?(user),
    do: Bonfire.Boundaries.can?(user, :invite, :instance) == true

  defp max_per_account do
    Config.declare_and_get(
      [
        category: :registration,
        name: l("Maximum number of users per account"),
        scopes: [:instance],
        access: [read: :edit],
        type: :integer,
        min: 1
      ],
      [Bonfire.Me.Users, :max_per_account],
      4
    )
  end

  @doc """
  Transfers a user profile from its current account to `target_account` by re-pointing its single (1:1) `Accounted` row. Does NOT touch the `shared_user` mixin, so the profile stays a Person (no Organisation conversion).

  ## Options
  - `:skip_max_per_account` — bypass the target account's `max_per_account` cap (e.g. for admin transfers).
  - `:transfer_admin` — when the profile carries instance-admin, ALSO grant admin to the destination account. Default: admin is only revoked from the source and never carried over (a moved profile must not silently keep admin powers under the new account).
  - `user` may also be a user id, and `target_account` an account's email, a local @username or a user id (standing for that user's account) (`{:error, :target_not_found}` if none matches); both are looked up only after the permission check.
  - `:current_user` (an instance admin) or `skip_boundary_check: true` — required, else `{:error, :not_permitted}`.
  """
  def transfer_to_account(user, target_account, opts \\ []) do
    # check first, so a refused caller learns nothing about which users and accounts exist
    with :ok <- check_instance_admin(opts),
         {:ok, user} <- resolve_transfer_user(user),
         {:ok, target_account} <- resolve_transfer_target(target_account) do
      do_transfer_to_account(user, target_account, opts)
    end
  end

  defp resolve_transfer_user(id) when is_binary(id), do: by_id(id)
  defp resolve_transfer_user(%User{} = user), do: {:ok, user}

  # `target` may be an account, or an email, a local @username or a user id (see `Accounts.by_id_email_or_username/1`)
  defp resolve_transfer_target(target) when is_binary(target) do
    case Accounts.by_id_email_or_username(String.trim(target)) do
      {%{id: _} = account, _user} -> {:ok, account}
      _ -> {:error, :target_not_found}
    end
  end

  defp resolve_transfer_target(%{} = account), do: {:ok, account}

  defp do_transfer_to_account(user, target_account, opts) do
    uid = id(user)
    tid = id(target_account)

    # does this profile carry instance-admin? (account-level flag + admin-circle membership). Checked
    # BEFORE the move (against the SOURCE account) so we can reconcile admin, never carrying it over.
    user = repo().maybe_preload(user, accounted: [account: :instance_admin])

    source_account = e(user, :accounted, :account, nil)
    was_admin? = Bonfire.Me.Accounts.is_admin?(source_account)

    # capacity + active guards against the TARGET account (cap overridable via opts)
    check_max_per_account!(target_account, opts)
    check_active!(ids_by_account(target_account))

    cond do
      # transferring the admin permission: demote the source now (clears its flag); the destination is granted after the move, below. Not `revoke_admin`: the profile stays an admin, so it keeps its admin circle row and the last-admin check does not apply.
      was_admin? and opts[:transfer_admin] ->
        Bonfire.Me.Accounts.update_is_admin(source_account, false)

      # keeping the source admin, but this moved profile was its DISPLAYED admin user — drop that
      # now-foreign link (the user no longer belongs to the source account)
      was_admin? and e(source_account, :instance_admin, :user_id, nil) == uid ->
        Bonfire.Me.Accounts.update_is_admin(source_account, true, nil)

      true ->
        :ok
    end

    case repo().update_all(
           Ecto.Query.from(a in Bonfire.Data.Identity.Accounted, where: a.id == ^uid),
           set: [account_id: tid]
         ) do
      {1, _} ->
        user = repo().preload(user, [accounted: [:account]], force: true)

        # optionally hand the admin permission to the DESTINATION account (grants + adds to admin circle)
        if was_admin? and opts[:transfer_admin], do: do_make_admin(user, [])
        {:ok, repo().preload(user, [accounted: [:account]], force: true)}

      {0, _} ->
        error(user, "Cannot transfer: this profile has no account link (Accounted row)")

      other ->
        error(other, "Unexpected result while transferring the profile")
    end
  end

  @doc """
  Searches for users.

  ## Examples

      > Bonfire.Me.Users.search("username")
      [%Bonfire.Data.Identity.User{}]
  """
  def search(search, opts \\ []) do
    opts =
      to_options(opts)
      # TEMP: to speed things up
      # TODO: drop this skip when profile boundaries are refactored: until then search shows users the searcher couldn't otherwise see
      |> Keyword.put_new(:skip_boundary_check, true)

    case Utils.maybe_apply(Bonfire.Search, :search_by_type, [search, User, opts], &none/2) do
      results when is_list(results) and results != [] -> results
      _ -> search_query(search, opts) |> repo().many()
    end
    |> repo().maybe_preload([:profile, :character])
  end

  defp none(_, _), do: nil

  @doc """
  Query for searching for users.

  ## Examples

      > Bonfire.Me.Users.search_query("search_term")
      %Ecto.Query{}
  """
  def search_query(search, opts \\ []), do: Queries.search(search, opts)

  # def list_all(show \\ :local), do: repo().many(Queries.list(show))
  def list_admins(opts \\ []), do: repo().many(Queries.admins(opts))

  @doc """
  Emails each admin at their account's address, for what whoever runs the instance has to know (eg. a system alert, a failed payment job). Not the instance's sender address (`MAIL_FROM`), which is often a mailbox nobody reads. Returns the addresses emailed, so `[]` when no admin has an email address.

  Opts: `html_body`, added to the plain text one.

  Limits: it reads the admins from the database, so it raises when the database can't be reached (eg. a full disk); a caller that must still be heard then needs its own fallback, as `Bonfire.Common.Telemetry.SystemMonitor.send_alert/2` has. It sends one email per admin, in the calling process, so a caller that mustn't wait should call it from a task. An admin's account with no email address (eg. made from the console) is skipped, with a warning.

      iex> Bonfire.Me.Users.email_admins("Something needs an admin", "What happened")
      ["admin@example.local"]
  """
  def email_admins(subject, text_body, opts \\ []) do
    email =
      Bonfire.Mailer.new()
      |> Bonfire.Mailer.subject(subject)
      |> Bonfire.Mailer.text_body(text_body)
      |> then(&if(html = opts[:html_body], do: Bonfire.Mailer.html_body(&1, html), else: &1))

    list_admins()
    |> repo().maybe_preload(accounted: [account: :email])
    |> Enum.flat_map(fn admin ->
      case e(admin, :accounted, :account, :email, :email_address, nil) do
        nil ->
          warn(admin.id, "admin with no email address, not emailed: #{subject}")
          []

        address ->
          Bonfire.Mailer.send_now(email, address)
          [address]
      end
    end)
  end

  @doc """
  Lists the instance's moderators: the members of the mod circle. `make_admin/1` adds the admin circle only, so an admin is not a moderator unless added to it. An instance with no moderator (every one, until someone is added) has its admins stand in, so that what is sent to its moderators reaches someone. `opts` are those of `list_admins/1`, for that case.

  ## Examples

      iex> Bonfire.Me.Users.list_moderators()
      [%Bonfire.Data.Identity.User{}, ...]
  """
  def list_moderators(opts \\ []) do
    case list_mod_circle_members() do
      [] -> list_admins(opts)
      moderators -> moderators
    end
  end

  @doc """
  Lists the users who hold `verb` for the whole instance (see `Queries.instance_wide/2`): the admins, the mod circle, and anyone else the instance gave it to.

  ## Examples

      iex> Bonfire.Me.Users.list_instance_wide(:mediate)
      [%Bonfire.Data.Identity.User{}, ...]
  """
  def list_instance_wide(verb, opts \\ []), do: repo().many(Queries.instance_wide(verb, opts))

  @doc "Lists the members of the instance's mod circle and its admins, once each: the admins query leaves out the moderators already listed."
  def list_admins_and_moderators(opts \\ []) do
    moderators = list_mod_circle_members()

    moderators ++
      list_admins(Keyword.put(opts, :exclude_ids, Bonfire.Common.Types.uids(moderators)))
  end

  @doc "Whether more than one person looks after the instance, as admin or moderator. Counted by account, as one person can have several profiles."
  def shared_responsibility? do
    list_admins_and_moderators()
    |> repo().maybe_preload(:accounted)
    |> Enum.uniq_by(&(e(&1, :accounted, :account_id, nil) || id(&1)))
    |> length() > 1
  end

  defp list_mod_circle_members,
    do:
      Bonfire.Boundaries.Circles.list_member_users(
        Bonfire.Boundaries.Scaffold.Instance.mod_circle()
      )

  def list_boundarised_query(opts) do
    # Note: users who said they don't want to be publicly discoverable in settings will be filtered based on boundaries (i.e. not shown to guests)
    Queries.list(Keyword.get(opts, :show, :local))
    # Queries.query(filters, opts)
    |> boundarise(user.id, opts ++ [verbs: [:see]])
  end

  def list(opts) do
    opts = to_options(opts)

    # Note: users who said they don't want to be publicly discoverable in settings will be filtered based on boundaries (i.e. not shown to guests)
    list_boundarised_query(opts)
    |> repo().many()
  end

  def list_paginated(opts \\ []) do
    opts =
      to_options(opts)
      |> debug()

    list_boundarised_query(opts)
    # return a page of items (reverse chronological) + pagination metadata
    |> repo().many_paginated(opts)
  end

  def flatten(user) do
    user
    |> Map.merge(user, user.profile)
    |> Map.merge(user, user.character)
  end

  ### Mutations
  ## Create

  # @spec create(params_or_changeset, extra :: changeset_extra) :: Changeset.t
  def create(params_or_changeset, opts \\ [])

  def create(%Changeset{data: %User{}} = changeset, opts) do
    clean_opts = to_options(opts)

    make_admin? =
      (!(opts == :remote or clean_opts[:local] == false) and clean_opts[:make_admin?] != false and
         Config.env() != :test and is_first_user?())
      |> debug("maybe_make_admin?")

    if !clean_opts[:skip_spam_check],
      do:
        Profiles.spam_check!(
          "#{get_attr(changeset, :profile, :name)} #{get_attr(changeset, :profile, :summary)}",
          clean_opts
        )

    repo_insert_fun = (clean_opts[:repo_insert_fun] || :insert) |> debug()

    with {:ok, user} <-
           repo().transact_with(fn -> apply(repo(), repo_insert_fun, [changeset]) end) do
      after_creation(user, make_admin?, opts)
    end
  end

  def create(params, extra) when not is_struct(params) do
    # an error (eg. no account) is returned as is: passed back to `create/2` it would build a changeset from the error tuple, forever
    with %Changeset{} = changeset <- changeset(:create, params, extra) do
      create(changeset)
    end
  end

  defp after_creation(%{} = user, make_admin?, opts) do
    clean_opts =
      to_options(opts)
      |> debug("opts")

    # mark locality before the boundary/category ops below, so their `is_local?` checks classify
    # without an N+1 preload. remote creation also runs through here (same signal as `make_admin?`
    # above) — those resolve their actual `:peered`; a plain signup user is local.
    remote? = opts == :remote or clean_opts[:local] == false

    user =
      if remote?,
        do: Characters.mark_as(user, :remote),
        else: Characters.mark_as(user, :local)

    if module = maybe_module(Bonfire.Boundaries.Scaffold.Users),
      do: module.create_default_boundaries(user, opts)

    case opts[:open_id_provider] do
      {provider, provider_token} ->
        maybe_apply(Bonfire.OpenID.Client, :link_provider_token, [
          user,
          provider,
          provider_token
        ])

      _ ->
        :ok
    end

    user =
      put_privacy_settings(user,
        undiscoverable: clean_opts[:undiscoverable],
        unindexable: clean_opts[:unindexable]
      )
      # settings: whatever is stored by now, so a later `Settings.put` updates that row rather than inserting another
      |> repo().maybe_preload(:settings)

    # promote to a shared user (organisation) up front when requested, so it federates as `Organization` from its first federation; done before `after_mutation` so the returned struct carries the `:shared_user` mixin. Pass `clean_opts` so the creator (the acting user from the creation context) is recorded as the first co-manager.
    maybe_make_shared_user(user, clean_opts[:shared_user_label], clean_opts)

    result =
      if make_admin? do
        make_founder(user, clean_opts[:shared_user_label])
        ~> after_mutation()
      else
        after_mutation(user)
      end

    # someone signing up here, not a remote actor created because we fetched it (a profile looked at, someone mentioned or followed): a hook such as a group's auto-join would otherwise make members of people who never joined
    if not remote?,
      do:
        Config.get([Bonfire.Me.Users, :after_signup_hooks], [])
        |> Enum.each(fn {mod, fun, args} -> maybe_apply(mod, fun, [user | args]) end)

    result
  end

  # The instance's first user, whichever way they signed up (the web form, an app's own sign-up). A shared profile can't be made an admin: the founder's account is one already, from being the first to sign up.
  defp make_founder(user, label) do
    mark_instance_started()

    if is_binary(label), do: {:ok, user}, else: do_make_admin(user, [])
  end

  # Remembers that this instance began when there was a setup page, so that it, and what follows from it, is never offered to instances that were running before. No person acts here, hence the skipped check: it only ever writes this one key.
  defp mark_instance_started do
    with {:error, error} <-
           Bonfire.Common.Settings.put([:ui, :instance_setup, :started], true,
             scope: :instance,
             skip_boundary_check: true
           ) do
      error(error, "Could not remember that the instance setup started")
    end
  end

  # `label` is nil for a personal profile (no-op) or a string (possibly empty, defaulted downstream) for an organisation. `init_shared_user` creates the `Bonfire.Data.SharedUser` mixin and records the creator (resolved from `opts`) as first co-manager; the mutated mixin is picked up by the `:shared_user` preload in `after_mutation`.
  defp maybe_make_shared_user(user, label, opts) when is_binary(label) do
    maybe_apply(
      Bonfire.Me.SharedUsers,
      :init_shared_user,
      [user, if(label == "", do: %{}, else: %{"label" => label}), opts]
    )
  end

  defp maybe_make_shared_user(_user, _label, _opts), do: nil

  defp after_mutation(%{} = user, previous_user \\ nil) do
    # preload what actor formatting needs after a mutation: profile, the character with its :peered (locality lives on character.peered), and :shared_user so `format_actor` can classify the actor type (Person vs Organization)
    user = repo().maybe_preload(user, [:profile, :shared_user, character: [:peered]])

    maybe_index_user(user, previous_user)

    # invalidate_cached_current(user)

    {:ok, user}
  end

  # @doc """
  # Key under which the fully-preloaded current user (as loaded by `get_current/2`)
  # may be cached. Centralised here so mutation paths can invalidate it.
  # """
  # def current_user_cache_key(user_or_id), do: "current_user:#{uid(user_or_id)}"

  # @doc "Drops the cached current-user (see `Bonfire.UI.Me.LivePlugs.LoadCurrentUser`) after a mutation that affects it."
  # def invalidate_cached_current(user_or_id) do
  #   if id = uid(user_or_id), do: Bonfire.Common.Cache.remove(current_user_cache_key(id))
  # end

  # @doc "Drops the cached current-user of every user of an account (eg. when account-level settings change)."
  # def invalidate_cached_current_for_account(account_or_id) do
  #   if account_id = uid(account_or_id) do
  #     ids_by_account(account_id)
  #     |> Enum.each(&invalidate_cached_current/1)
  #   end
  # rescue
  #   e ->
  #     error(e, "Could not invalidate cached current_user for account")
  #     nil
  # end

  defp get_attr(changeset, assoc, key) do
    ed(changeset, :changes, assoc, :changes, key, nil)
  end

  ## instance admin

  # who may change instance admins and moderators: an instance admin acting as `current_user`, or an explicit `skip_boundary_check: true` (no person acts: mix tasks, bootstrap, repairs). A missing user is never read as "system".
  defp check_instance_admin(opts) do
    opts = to_options(opts)

    cond do
      opts[:skip_boundary_check] == true ->
        :ok

      acting_user = current_user(opts) ->
        acting_user = repo().maybe_preload(acting_user, accounted: [account: :instance_admin])

        if Accounts.is_admin?(e(acting_user, :accounted, :account, nil)),
          do: :ok,
          else: {:error, :not_permitted}

      true ->
        {:error, :not_permitted}
    end
  end

  @doc "Grants a user superpowers. With `moderator: true`, makes them an instance moderator too (`make_moderator/2`): admins are not moderators otherwise. Needs `current_user:` (an instance admin) or `skip_boundary_check: true` in `opts`, else `{:error, :not_permitted}`."
  def make_admin(user_or_username, opts \\ [])

  def make_admin(username, opts) when is_binary(username) do
    # check before the lookup, so a refused caller cannot tell a missing username from an existing one
    with :ok <- check_instance_admin(opts) do
      by_username(username)
      ~> do_make_admin(opts)
    end
  end

  def make_admin(%User{} = user, opts) do
    with :ok <- check_instance_admin(opts) do
      do_make_admin(user, opts)
    end
  end

  defp do_make_admin(%User{} = user, opts) do
    if shared_profile?(user) do
      # admin powers belong to the account, and a shared profile is also used by its caretaker accounts
      error(user, "A shared profile cannot be made an admin")
    else
      with {:ok, account} <- Accounts.update_is_admin(user, true) do
        add_to_admin_circle(user)
        if opts[:moderator], do: do_make_moderator(user)
        # the admins stand in for the moderators while there are none
        refresh_declared_moderators()
        {:ok, Map.put(user, :account, account)}
      end
    end
  end

  # force: a struct loaded before the profile became shared carries a stale `shared_user: nil`
  defp shared_profile?(%User{} = user),
    do: Bonfire.Common.URIs.shared_user?(repo().preload(user, :shared_user, force: true))

  @doc "Makes a user an instance moderator: adds them to the mod circle. Their admin powers, if they have any, are not changed. Needs `current_user:` (an instance admin) or `skip_boundary_check: true` in `opts`, else `{:error, :not_permitted}`."
  def make_moderator(user_or_username, opts \\ [])

  def make_moderator(username, opts) when is_binary(username) do
    with :ok <- check_instance_admin(opts) do
      by_username(username)
      ~> do_make_moderator()
    end
  end

  def make_moderator(%User{} = user, opts) do
    with :ok <- check_instance_admin(opts) do
      do_make_moderator(user)
    end
  end

  defp do_make_moderator(%User{} = user) do
    if shared_profile?(user) do
      # the circle's grants would go to the caretaker accounts acting as the shared profile
      error(user, "A shared profile cannot be made a moderator")
    else
      with {:ok, _} <-
             Bonfire.Boundaries.Circles.add_to_circles(
               user,
               Bonfire.Boundaries.Scaffold.Instance.mod_circle(),
               skip_boundary_check: true
             ) do
        refresh_declared_moderators()
        {:ok, user}
      end
    end
  end

  # 6 hours
  @declared_moderators_cache_ttl 1_000 * 60 * 60 * 6

  @doc """
  Lists the people the instance shows as running it: its moderators (`list_moderators/1`, so its admins while it has none), with what a list of people shown needs preloaded. Cached for 6 hours, and cleared when someone is made or revoked a moderator or an admin. Pass the standard `:cache` opt (`cache: :refresh` busts it and recomputes).
  """
  def list_declared_moderators(opts \\ []) do
    Bonfire.Common.Cache.maybe_apply_cached(
      &do_list_declared_moderators/0,
      [],
      Keyword.put_new(opts, :expire, @declared_moderators_cache_ttl)
    )
  end

  defp do_list_declared_moderators,
    do: repo().maybe_preload(list_moderators(), [:character, profile: :icon])

  defp refresh_declared_moderators, do: list_declared_moderators(cache: :reset)

  @doc """
  The instance's moderators that `viewer` (a user, a context, or `nil` for a visitor) may see, as the instance chose in `[Bonfire.Me.Users, :show_moderators_to]`: `:guests` (everyone, the default), `:users` (signed-in people only) or `:nobody`.

  Use this, not `list_declared_moderators/1`, wherever the list is shown to someone, including in APIs. `opts` go to `list_declared_moderators/1`, eg. the cache options.
  """
  def list_visible_moderators(viewer, opts \\ []) do
    if moderators_visible?(viewer), do: List.wrap(list_declared_moderators(opts)), else: []
  end

  @doc "Whether `viewer` may see who moderates the instance. See `list_visible_moderators/1`."
  def moderators_visible?(viewer) do
    case show_moderators_to() do
      :nobody -> false
      :users -> not is_nil(Bonfire.Common.Utils.current_user_id(viewer))
      _guests -> true
    end
  end

  @doc """
  Whether `context` (a socket, assigns or an API context) may see a directory shown to `show_to`, the value of `[Bonfire.UI.Me.UsersDirectoryLive, :show_to]`, which the users directory, the known instances page and `/api/v1/instance/peers` follow.

  Returns `:ok`, or why not: `:disabled` (`:nobody`, or unset, ie. `nil` or `false`, for anyone but an admin), `:needs_login` (a visitor, for `:users` or `:admins`) or `:unauthorized` (a signed-in non-admin, for `:admins`). Each caller decides what an unset value means to it, and how to refuse.

  ## Examples

      iex> Bonfire.Me.Users.directory_access(:guests, %{})
      :ok

      iex> Bonfire.Me.Users.directory_access(:nobody, %{})
      :disabled
  """
  def directory_access(show_to, context) do
    signed_in? = not is_nil(current_user(context) || current_account_id(context))

    case show_to do
      :guests ->
        :ok

      :nobody ->
        :disabled

      unset when unset in [nil, false] ->
        if directory_admin?(context), do: :ok, else: :disabled

      _ when not signed_in? ->
        :needs_login

      :admins ->
        if directory_admin?(context), do: :ok, else: :unauthorized

      # `:users`, and any other stored value
      _ ->
        :ok
    end
  end

  # the current-user query doesn't load `:instance_admin`, which `is_admin?/1` reads as false when unloaded
  defp directory_admin?(context) do
    case current_account(context) || current_account(current_user(context)) do
      %Account{} = account ->
        Accounts.is_admin?(repo().maybe_preload(account, :instance_admin)) == true

      _ ->
        false
    end
  end

  # an instance setting, so read from config, where instance settings are mirrored
  defp show_moderators_to do
    case Config.declare_and_get(
           [
             category: :registration,
             name: l("Who can see who moderates this instance?"),
             description:
               l(
                 "Wherever moderators are listed: the homepage, About, widgets and apps. People can still message the moderators either way."
               ),
             scopes: [:instance],
             access: [read: :edit],
             type: {:enum, [:guests, :users, :nobody]},
             labels: %{
               guests: l("Everyone, including visitors"),
               users: l("Signed-in people only"),
               nobody: l("Nobody")
             }
           ],
           [Bonfire.Me.Users, :show_moderators_to],
           nil
         )
         |> Bonfire.Common.Types.maybe_to_atom() do
      value when value in [:guests, :users, :nobody] ->
        value

      _ ->
        # an instance that hid them from guests with the toggle this replaces
        if Bonfire.Common.Config.get([Bonfire.UI.Me.WidgetUsersLive, :show_guests], true) == false,
          do: :users,
          else: :guests
    end
  end

  @doc "Takes a user out of the mod circle. Their admin powers, if they have any, are not changed. Needs `current_user:` (an instance admin) or `skip_boundary_check: true` in `opts`, else `{:error, :not_permitted}`."
  def revoke_moderator(user_or_username, opts \\ [])

  def revoke_moderator(username, opts) when is_binary(username) do
    with :ok <- check_instance_admin(opts) do
      by_username(username)
      ~> do_revoke_moderator()
    end
  end

  def revoke_moderator(%User{} = user, opts) do
    with :ok <- check_instance_admin(opts) do
      do_revoke_moderator(user)
    end
  end

  defp do_revoke_moderator(%User{} = user) do
    Bonfire.Boundaries.Circles.remove_from_circles(
      user,
      Bonfire.Boundaries.Scaffold.Instance.mod_circle(),
      skip_boundary_check: true
    )

    refresh_declared_moderators()
    {:ok, user}
  end

  defp add_to_admin_circle(user) do
    Bonfire.Boundaries.Circles.add_to_circles(
      user,
      Bonfire.Boundaries.Scaffold.Instance.admin_circle(),
      skip_boundary_check: true
    )
  end

  @doc "Revokes a user's superpowers. Needs `current_user:` (an instance admin) or `skip_boundary_check: true` in `opts`, else `{:error, :not_permitted}`."
  def revoke_admin(user_or_username, opts \\ [])

  def revoke_admin(username, opts) when is_binary(username) do
    with :ok <- check_instance_admin(opts) do
      by_username(username)
      ~> do_revoke_admin()
    end
  end

  def revoke_admin(%User{} = user, opts) do
    with :ok <- check_instance_admin(opts) do
      do_revoke_admin(user)
    end
  end

  defp do_revoke_admin(%User{} = user) do
    # leave the circle first, so refusing the last admin leaves the account flag untouched
    with :ok <- remove_from_admin_circle(user) do
      if other_admin_profile_in_account?(user) do
        # admin powers belong to the account, which keeps them while another of its profiles is still an admin
        refresh_declared_moderators()
        {:ok, user}
      else
        with {:ok, _account} <- Accounts.update_is_admin(user, false) do
          # the admins stand in for the moderators while there are none
          refresh_declared_moderators()

          {:ok,
           user
           |> Map.put(
             :account,
             Map.put(e(user, :account, %{}), :instance_admin, nil)
           )
           |> Map.put(:instance_admin, nil)}
        end
      end
    end
  end

  # whether another profile of the user's account is in the admin circle: one EXISTS query
  defp other_admin_profile_in_account?(%User{id: user_id}) do
    Ecto.Query.from(e in Bonfire.Data.AccessControl.Encircle,
      join: sibling in Bonfire.Data.Identity.Accounted,
      on: sibling.id == e.subject_id,
      join: mine in Bonfire.Data.Identity.Accounted,
      on: mine.account_id == sibling.account_id and mine.id == ^user_id,
      where:
        e.circle_id == ^Bonfire.Boundaries.Scaffold.Instance.admin_circle() and
          e.subject_id != ^user_id
    )
    |> repo().exists?()
  end

  @doc "Removes the user from the admin circle, unless that would leave the circle empty. Unchecked on purpose: it only ever drops powers (used by `revoke_admin/2` after its check, and when a profile becomes shared)."
  def remove_from_admin_circle(user) do
    with :ok <- check_not_last_admin(user) do
      Bonfire.Boundaries.Circles.remove_from_circles(
        user,
        Bonfire.Boundaries.Scaffold.Instance.admin_circle(),
        skip_boundary_check: true
      )

      :ok
    end
  end

  @doc "Returns an error if the given users include every member of the admin circle, so removing them would leave the instance without an admin."
  def check_not_last_admin(users) do
    ids = Bonfire.Common.Types.uids(users)

    admins =
      Ecto.Query.from(e in Bonfire.Data.AccessControl.Encircle,
        where: e.circle_id == ^Bonfire.Boundaries.Scaffold.Instance.admin_circle()
      )

    removing? = repo().exists?(Ecto.Query.where(admins, [e], e.subject_id in ^ids))
    remaining? = repo().exists?(Ecto.Query.where(admins, [e], e.subject_id not in ^ids))

    if removing? and not remaining?,
      do:
        error(ids, l("This is the last admin of the instance. Make someone else an admin first.")),
      else: :ok
  end

  def get_only_in_account(%Account{id: id}) do
    q = limit(Queries.by_account(id), 2)

    repo().all(q)
    |> case do
      [solo] -> {:ok, solo}
      _ -> :error
    end
  end

  ## Update

  def update(%User{} = user, params, extra \\ []) do
    # TODO: check who is doing the update (except if extra==:remote)

    changeset = changeset(:update, user, params, extra)

    Profiles.spam_check!(
      "#{get_attr(changeset, :profile, :name)} #{get_attr(changeset, :profile, :summary)}",
      to_options(extra) ++ [current_user: user]
    )

    changeset
    # |> debug("csss")
    |> repo().update()
    |> debug("updatted")
    ~> after_mutation(user)
    ~> then(fn updated ->
      maybe_apply(
        Bonfire.Federate.ActivityPub.Adapter,
        :local_actor_updated,
        [updated, extra != :remote],
        fallback_return: {:ok, updated}
      )
    end)
  end

  ## Delete

  def enqueue_delete(%{} = user) when is_struct(user) do
    with {:ok, _} = queued <-
           user
           |> repo().maybe_preload([:character])
           |> Bonfire.Me.DeleteWorker.enqueue_delete() do
      # the devices using this profile go back to choosing one at once, rather than once the job has run
      maybe_apply(Bonfire.Me.Users.LiveHandler, :deselect_user_everywhere, [id(user)])
      queued
    end
  end

  def enqueue_delete(user) when is_binary(user) do
    enqueue_delete(
      by_username(user) ||
        Bonfire.Boundaries.load_pointer(user, include_deleted: true, skip_boundary_check: true)
    )
  end

  # Call `enqueue_delete/1` instead
  @doc false
  def delete(user, opts \\ [])

  def delete(users, opts) when is_list(users) do
    # Enum.map(users, &delete(&1, opts))
    # |> List.first()
    results = Enum.map(users, &delete(&1, opts))

    case Enum.filter(results, &match?({:error, _}, &1)) do
      [] -> {:ok, results}
      errors -> error(errors, "Could not delete some of the users")
    end
  end

  def delete(%{} = user, opts) do
    assocs =
      [
        :follow_count,
        :like_count,
        :settings,
        :self,
        :accounted,
        :encircles,
        :actor,
        :character,
        :profile
        # profile: [:icon, :image] # handled by Media.delete
      ]
      |> debug("user_delete_assocs")

    # TO CHECK: deletion of user's edges (likes/follows/etc), and boundaries (circles/ACLs/etc)
    # TO CHECK: deletion of user's objects (based on caretaker) and activities

    # also preload `character.peered` so the federation act's `is_local?(current_user)` (this user
    # is passed as `current_user` below) classifies its locality without an on-demand (raising) preload
    # and `settings`, so the epic's modularity checks (`Extend.maybe_module/2`) read them from this user instead of refetching by id, which raises in test when none are stored
    user =
      repo().maybe_preload(user, profile: [:icon, :image], character: [:peered], settings: [])

    # user = repo().maybe_preload(user, assocs)
    Bonfire.Common.Utils.maybe_apply(
      Bonfire.Social.Objects,
      :maybe_generic_delete,
      [
        User,
        user,
        Keyword.merge(opts,
          current_user: user,
          delete_associations: assocs,
          delete_caretaken: true,
          delete_media: [e(user, :profile, :icon, nil), e(user, :profile, :banner, nil)]
        )
        # |> debug("maybe_generic_delete_opts")
      ]
    )
    |> debug("attempted to delete user with generic_delete")

    # Bonfire.Social.Objects.maybe_generic_delete(
    #   User,
    #   user,
    #   opts ++
    #     [
    #       current_user: user,
    #       delete_associations: assocs,
    #       delete_caretaken: true
    #     ]
    # )
  end

  # def delete(users) when is_list(users) do
  # end
  ### ActivityPub

  def by_ap_id(ap_id) do
    with {:ok, %{username: username}} <- ActivityPub.Actor.get_cached(ap_id: ap_id) do
      by_username(username)
    end
  end

  def by_ap_id!(ap_id) do
    with %ActivityPub.Actor{} = actor <- ActivityPub.Actor.get_cached!(ap_id: ap_id) do
      by_username!(actor.username)
    end
  end

  def ap_receive_activity(_creator, _activity, object) do
    debug(object, "Users.ap_receive_activity")

    Bonfire.Common.Utils.maybe_apply(
      Bonfire.Federate.ActivityPub.Adapter,
      :maybe_create_remote_actor,
      [e(object, :data, object)]
    )
  end

  @doc "Creates a remote user"
  def create_remote(params, opts \\ []) do
    # a person who declares they approve followers by hand is asked rather than followed outright
    opts =
      if manually_approves_followers?(opts[:remote_declarations]),
        do: Keyword.put(opts, :request_before_follow, true),
        else: opts

    with {:ok, user} <- create(changeset(:create, %User{}, params, :remote), opts) do
      # debug(user)
      # |> add_acl("public")

      {:ok, user}
    end
  end

  # what is this? it is only referenced by the commented out call in the above function.
  # def add_acl(%{} = user, preset) do
  #   user # FIXME: can we do this in main create changeset?
  #     |> repo().maybe_preload(:controlled)
  #     |> User.changeset(%{})
  #     |> Bonfire.Boundaries.Acls.cast(user, preset)
  #     |> repo().update()
  # end

  @doc "Updates a remote user"
  def update_remote_actor(user, params) do
    {declarations, params} = Map.pop(params, :remote_declarations)

    # |> repo().reload() # to avoid stale struct errors
    with {:ok, _} = updated <- update(user, params, :remote) do
      # only when declarations came with it (an update of the image alone brings none, and must not change who may follow), and a map without the flag says followable, as for groups
      if is_map(declarations),
        do:
          maybe_apply(Bonfire.Boundaries.Scaffold.Users, :set_request_before_follow, [
            user,
            manually_approves_followers?(declarations)
          ])

      updated
    end
  end

  defp manually_approves_followers?(%{manually_approves_followers: true}), do: true
  defp manually_approves_followers?(_), do: false

  def format_actor(user) do
    type = shared_user_actor_type(user) || "Person"

    Bonfire.Common.Utils.maybe_apply(
      Bonfire.Federate.ActivityPub.AdapterUtils,
      :format_actor,
      [user, type]
    )
  end

  # A remote non-Person actor stores the AS2 type it arrived as in its label, so emit that back. Any other label is a local team's own wording ("Team", "Collective"…) rather than an AS2 type, so those federate as Organization. Returns nil for a user that isn't shared at all.
  defp shared_user_actor_type(user) do
    if Bonfire.Common.URIs.shared_user?(user) do
      case e(repo().maybe_preload(user, :shared_user), :shared_user, :label, nil) do
        label when is_binary(label) ->
          if label in Bonfire.Me.SharedUsers.federation_module(),
            do: label,
            else: "Organization"

        _ ->
          "Organization"
      end
    end
  end

  ## Adapter callbacks

  def update_local_actor(%User{} = user, params) do
    with {:ok, user} <- update(repo().reload(user), params),
         actor <- format_actor(user) do
      {:ok, actor}
    end
  end

  def update_local_actor(actor, params) do
    with {:ok, user} <- by_username(actor.username) do
      update_local_actor(user, params)
    end
  end

  ## Changesets ############

  @spec changeset(
          name :: changeset_name,
          params :: map,
          extra :: Account.t() | %{current_account: Account.t()} | :remote | :no_account
        ) :: Changeset.t()

  @spec changeset(
          name :: changeset_name,
          user :: User.t(),
          params :: map,
          extra :: Account.t() | %{current_account: Account.t()} | :remote | :no_account
        ) :: Changeset.t()

  def changeset(name, user \\ %User{}, params, extra)

  def changeset(action, user, %{keys: keys} = params, extra) when not is_nil(keys) do
    # for AP library
    changeset(
      action,
      user,
      params
      |> deep_merge(%{character: %{actor: %{signing_key: keys}}})
      |> Map.drop([:keys]),
      extra
    )
  end

  def changeset(:create, user, params, %Account{} = account),
    do: create_changeset(user, params, account, [])

  # a context (eg. conn or socket assigns) with the signed-in profile, whose permissions may lift the account's `max_per_account` cap
  def changeset(:create, user, params, %{current_account: %Account{} = account} = context),
    do: create_changeset(user, params, account, current_user: current_user(context))

  # a local user that belongs to no account, such as the instance's federation bot: nobody signs in as it
  def changeset(:create, user, params, :no_account) do
    params
    |> User.changeset(user, ...)
    |> Changesets.put_assoc!(:encircles, [
      %{circle_id: Circles.get_id!(:local)}
    ])
    |> Changesets.put_assoc!(:character, %{})
    |> Changesets.cast_assoc(:character,
      required: true,
      with: &Characters.changeset/2
    )
    |> Changeset.cast_assoc(:profile,
      required: true,
      with: &Profiles.changeset(&1, &2, local: true)
    )
  end

  def changeset(:create, user, params, :remote) do
    params
    |> debug("chhhs")
    |> User.changeset(user, ...)
    |> Changesets.put_assoc!(:encircles, [
      %{circle_id: Circles.get_id!(:activity_pub)}
    ])
    |> Changesets.put_assoc!(:character, %{})
    |> Changesets.cast_assoc(:character,
      required: true,
      with: &Characters.remote_changeset/2
    )
    |> Changeset.cast_assoc(:profile, with: &Profiles.changeset_simple/2)
    |> Changeset.cast_assoc(:peered)
  end

  def changeset(:create, _user, _params, _) do
    {:error, "Not authenticated"}
  end

  def changeset(:update, user, params, extra) do
    user = repo().preload(user, [:profile, :extra_info, character: [:actor]])

    # Ecto doesn't liked mixed keys so we convert them all to strings
    # TODO: use atoms instead?
    params = Enums.stringify_keys(params, true)

    # add the ID for update
    params =
      params
      # |> Map.merge(%{"id" => user.id})
      |> Map.merge(%{"profile" => %{"id" => user.id}}, fn _, a, b ->
        Map.merge(a, b)
      end)
      |> Map.merge(%{"character" => %{"id" => user.id}}, fn _, a, b ->
        Map.merge(a, b)
      end)

    # FIXME: Tag with Geolocation # TODO: move to Profiles changeset?
    case e(params["profile"], :location, nil) do
      location when is_binary(location) and location != "" ->
        maybe_apply(Bonfire.Geolocate.Geolocations, :thing_add_location, [user, user, location])

      # TODO: also set user's timezone?
      # TzWorld.timezone_at(%Geo.Point{_})

      _ ->
        user
    end
    |> debug("location added?")

    Ecto.Changeset.cast(user, params, [])
    # |> info()
    |> Changeset.cast_assoc(:character, with: &Characters.changeset/2)
    # `update_remote_actor/2` passes `:remote`: a remote profile comes from its server, so our length limits, meant for what people type here, don't refuse it, as on its creation
    |> Changeset.cast_assoc(:profile,
      with:
        if(extra == :remote,
          do: &Profiles.changeset_simple/2,
          else: &Profiles.changeset(&1, &2, local: true, current_user: user)
        )
    )
    |> Needle.Changesets.cast_assoc(:extra_info,
      with: &Bonfire.Data.Identity.ExtraInfo.changeset/2
    )

    # |> debug("users update changeset")
  end

  defp create_changeset(user, params, %Account{} = account, opts) do
    # check that we can still create more users for this account
    existing_users_for_account = check_max_per_account!(account, opts)

    # check that none of the account's users have been disabled by instance admin - FIXME: can we do it without querying the full list of users?
    check_active!(existing_users_for_account)

    params
    # |> debug("params")
    |> User.changeset(user, ...)
    # |> debug("initial cs")
    |> Changesets.put_assoc!(:accounted, %{account_id: account.id})
    |> Changesets.put_assoc!(:encircles, [
      %{circle_id: Circles.get_id!(:local)}
    ])
    |> Changesets.put_assoc!(:character, %{})
    |> Changesets.cast_assoc(:character,
      required: true,
      with: &Characters.changeset/2
    )
    |> Changeset.cast_assoc(:profile,
      required: true,
      with: &Profiles.changeset(&1, &2, local: true)
    )
    |> debug("full cs")
  end

  # defp put_character(changeset) do
  #   user_id = Needle.Changesets.get_field(changeset, :id)
  #   Changeset.put_assoc(changeset, :character, %{id: user_id})
  # end

  def indexing_object_format(u, opts \\ []) do
    u =
      if Keyword.get(opts, :preload_if_needed) == false do
        # caller says the assocs are already materialised (e.g. a hand-built user whose bare-map
        # `character` has no loadable `:peered`) — skip the preload rather than choke on a
        # non-struct assoc; `:peered` is only read via `e/3` below (for `is_remote`).
        u
      else
        repo().maybe_preload(
          u,
          [:profile, character: [:peered]],
          Keyword.merge([follow_pointers: false], opts)
        )
      end

    %{
      "id" => u.id,
      "index_type" => Types.module_to_str(User),
      # "url" => path(obj),
      "profile" => Bonfire.Me.Profiles.indexing_object_format(u.profile),
      "character" => Bonfire.Me.Characters.indexing_object_format(u.character)
    }
    |> debug()
  end

  def maybe_index_user(object, previous \\ nil)

  def maybe_index_user(object, previous) when is_map(object) do
    # check discovery settings
    user = repo().maybe_preload(previous || object, :settings)
    boundary = if search_index_for(user) == :closed, do: "private", else: "public"
    maybe_apply(Bonfire.Search, :maybe_index, [object, boundary, user], user)
  end

  def maybe_index_user(_other, _), do: nil

  @doc """
  Returns which search index a user should be indexed into — `:closed` if they opted out
  of discovery (the `undiscoverable` setting), otherwise `:public`. Shared by per-user
  indexing (`maybe_index_user/1`) and batched reindexing (`Bonfire.Me.Users.ReindexLocal`).
  """
  def search_index_for(user) do
    user = repo().maybe_preload(user, :settings)

    if Bonfire.Common.Settings.get([Bonfire.Me.Users, :undiscoverable], nil, current_user: user),
      do: :closed,
      else: :public
  end

  @doc """
  Saves a user's discoverability and search-indexing choices as settings, and returns the updated user.

  Used both when a local account is created (from the signup form's toggles) and when a remote actor is first seen (from their `discoverable` / `indexable` ActivityPub properties), so a remote author's opt-out is honoured by the same consent check in `Bonfire.Search.maybe_index/3` that applies to local ones.

  Both options are optional; `nil` leaves the corresponding setting untouched.

  ## Examples

      > put_privacy_settings(user, undiscoverable: true, unindexable: false)
      %Bonfire.Data.Identity.User{}
  """
  def put_privacy_settings(user, opts) do
    user =
      if not is_nil(opts[:undiscoverable]),
        do:
          Bonfire.Common.Settings.put(
            [Bonfire.Me.Users, :undiscoverable],
            opts[:undiscoverable],
            current_user: user
          )
          |> current_user(),
        else: user

    if opts[:unindexable] do
      Bonfire.Common.Settings.put([Bonfire.Search.Indexer, :modularity], :disabled,
        current_user: user
      )
      |> current_user()
    else
      user
    end
  end

  def count(show \\ :local), do: repo().one(Queries.count(show))

  def maybe_count(show \\ :local) do
    if Settings.declare_and_get(
         [
           category: :registration,
           # worded positively: the row it replaces was an inverted "Hide the number of total users" checkbox
           name: l("Show the number of members"),
           scopes: [:instance],
           access: [read: :edit],
           type: :boolean
         ],
         [Bonfire.Me.Users, :public_count],
         true,
         :instance
       ),
       do: count(show)
  end

  def is_first_user? do
    # Cache the result to avoid repeated COUNT queries during tests
    case ProcessTree.get(:is_first_user_cached) do
      false ->
        false

      _nil_or_true ->
        # only users with an account count: the instance's federation bot has none, and exists before anyone signs up
        result = count(:with_account) < 1
        Process.put(:is_first_user_cached, result)
        result
    end
  end

  @doc """
  Clears cached values for testing. Call this in test setup/teardown.
  """
  def clear_cache do
    Process.delete(:is_first_user_cached)
  end

  def make_user(attrs, account, opts \\ []) do
    with {:ok, user} <- changeset(:create, attrs, account) |> create(opts) do
      {:ok, Map.put(user, :settings, nil)}
    end
  end

  # how many times a random number is tried after a taken username
  @handle_suffix_attempts 5

  @doc """
  The user here for an author from another site (eg. a WordPress or Ghost author), by their email: the user of their account when they already have one, otherwise a new account (see `Bonfire.Me.Accounts.get_or_provision_by_email/1`, which sends nothing, so they can claim it later) with a user named `name`, its username the first free one of `handle_candidates` (see `get_or_create_for_account/4`).
  """
  def get_or_create_for_external_author(email, name, handle_candidates) do
    with {:ok, new?, account} <- Accounts.get_or_provision_by_email(email) do
      get_or_create_for_account(account, name, handle_candidates, new?: new?)
    end
  end

  @doc """
  A user of `account`: its existing one unless `new?: true` (the one with id `preferred_user_id:` when the account has several, else its first), otherwise a new one named `name`, its username the first of `handle_candidates` that's free, then each again with a random number after it (`_2` to `_99`, a few tries). Returns `{:error, :handle_exhausted}` when none is free.
  """
  def get_or_create_for_account(account, name, handle_candidates, opts \\ []) do
    existing =
      if !opts[:new?] do
        users = by_account!(account)
        Enum.find(users, &(&1.id == opts[:preferred_user_id])) || List.first(users)
      end

    case existing do
      nil ->
        handle_candidates
        |> Enum.filter(&(is_binary(&1) and &1 != ""))
        |> Enum.uniq()
        |> try_create_user(account, name, 1)

      user ->
        {:ok, user}
    end
  end

  defp try_create_user(_bases, _account, _name, attempt)
       when attempt > @handle_suffix_attempts do
    error("Could not find a free handle from any candidate")
    {:error, :handle_exhausted}
  end

  defp try_create_user(bases, account, name, attempt) do
    suffix = if attempt == 1, do: nil, else: Enum.random(2..99)

    result =
      Enum.find_value(bases, fn base ->
        username = base |> handle_with_suffix(suffix) |> Characters.clean_username("")

        case create(%{profile: %{name: name}, character: %{username: username}}, account) do
          {:ok, user} ->
            {:ok, user}

          {:error, %Ecto.Changeset{} = cs} ->
            debug(cs, "Users.create failed for #{username}")
            nil
        end
      end)

    case result do
      {:ok, user} -> {:ok, user}
      nil -> try_create_user(bases, account, name, attempt + 1)
    end
  end

  defp handle_with_suffix(base, nil), do: base
  defp handle_with_suffix(base, n), do: "#{base}_#{n}"

  def get_or_create_service_user(
        service_character_username,
        data \\ %{summary: nil, website: nil, location: nil}
      ) do
    with {:ok, user} <-
           Bonfire.Me.Users.by_username(Characters.clean_username(service_character_username)) do
      user
    else
      {:error, :not_found} ->
        create_service_character(service_character_username, data)
    end
  end

  def get_or_create_service_character(
        service_character_id,
        service_character_username,
        bio \\ nil,
        name \\ nil
      ) do
    service_char =
      with {:ok, user} <- Bonfire.Me.Users.by_id(service_character_id) do
        user
      else
        {:error, :not_found} ->
          create_service_character(
            service_character_id,
            service_character_username,
            %{
              id: service_character_id,
              summary: bio,
              website: nil,
              location: nil
            }
            # the display name, when it is not the username
            |> Map.merge(if name, do: %{name: name}, else: %{})
          )
      end

    # the service actor is a known singleton and never a shared user, and it's loaded here rather than via `get_character` (which preloads `:shared_user`), so mark it not-shared in-memory to classify it without a DB preload
    Bonfire.Common.Utils.maybe_apply(
      Bonfire.Me.SharedUsers,
      :mark_not_shared,
      [service_char],
      fallback_return: service_char
    )
  end

  # The service character is made on first use, so the first requests of a new instance that arrive together can all make it at once. Its id is fixed, so only one insert gets through, and the others raise a unique violation (on its membership of the local users circle, a constraint its changeset doesn't declare). The character then stored under that id is this same one, made by the other request, so it is returned. Any other error still raises, as does a violation with no character stored after it.
  defp create_service_character(service_character_id, service_character_username, data) do
    create_service_character(service_character_username, data)
  rescue
    e in Ecto.ConstraintError ->
      # after a failed insert, Postgres refuses every query until the transaction ends, so the character can't be read inside a caller's transaction
      with :unique <- e.type,
           false <- repo().in_transaction?(),
           {:ok, user} <- by_id(service_character_id) do
        info(e.constraint, "another request made the service character at the same time, use it")
        user
      else
        _ -> reraise e, __STACKTRACE__
      end
  end

  # The bot belongs to no account (nobody signs in as it), so it never takes the first account or first user slot a real first signup needs, and is never made an admin.
  defp create_service_character(service_character_username, data) do
    attrs =
      Enum.into(data, %{
        name: service_character_username,
        username: free_service_handle(service_character_username)
      })

    params =
      %{
        profile: Map.take(attrs, [:name, :summary, :website, :location]),
        character: Map.take(attrs, [:username])
      }
      |> Map.merge(Map.take(attrs, [:id]))

    with {:ok, user} <-
           make_user(params, :no_account,
             request_before_follow: true,
             undiscoverable: true,
             skip_spam_check: true,
             make_admin?: false
           ) do
      user
    else
      other -> error(other, "Could not create the service character")
    end
  end

  @service_handle_suffixes 2..20

  # The bot's handle, or, when someone already has it (eg. a person called `Instance_Bot`), the first free one of `<handle>_2`, `<handle>_3`…, so the bot is made whatever handles people have. When none is free it gives the handle back unchanged, and creating the bot returns the error.
  defp free_service_handle(handle) do
    base = Characters.clean_username(handle)

    Enum.find(
      [base | Enum.map(@service_handle_suffixes, &handle_with_suffix(base, &1))],
      base,
      &Characters.username_available?/1
    )
  end
end
