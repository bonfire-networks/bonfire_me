defmodule Bonfire.Me.Fake do
  use Arrows
  import Untangle
  alias Bonfire.Data.Identity.Account
  # alias Bonfire.Me.Accounts
  alias Bonfire.Me.Users
  alias Bonfire.Me.Characters

  # import Bonfire.Common.Simulation
  import Bonfire.Me.Fake.Helpers

  def fake_account!(attrs \\ %{}, opts \\ []) do
    opts =
      opts
      |> Keyword.put_new(:must_confirm?, false)
      |> Keyword.put_new(:skip_invite_check, true)

    {:ok, account} = Bonfire.Me.Accounts.make_account(signup_form(attrs), opts)
    account
  end

  # def fake_account!(attrs \\ %{}) do
  #   cs = Accounts.signup_changeset(Fake.account(attrs))
  #   assert {:ok, account} = repo().insert(cs)
  #   account
  # end

  def fake_user!(account \\ %{}, attrs \\ %{}, opts_or_extra \\ [])

  def fake_user!(%Account{} = account, attrs, opts_or_extra) do
    custom_username = attrs[:username]

    # Use regular insert for tests to avoid lock contention, fall back to insert_or_ignore for retries
    insert_fun =
      if opts_or_extra[:i] && opts_or_extra[:i] > 1, do: :insert_or_ignore, else: :insert

    with {:ok, user} <-
           Users.make_user(
             create_user_form(attrs),
             account,
             opts_or_extra ++ [repo_insert_fun: insert_fun]
           ) do
      # already marked local by `Users.after_creation` during make_user
      user
      |> Map.put(:account, account)
    else
      {:error, %Ecto.Changeset{} = e} when is_binary(custom_username) ->
        debug(e)

        custom_username =
          custom_username
          |> Bonfire.Me.Characters.clean_username()

        case Users.by_username!(custom_username) do
          %{} = user ->
            # with its settings, as a newly made user has them (`Users.after_creation`)
            user
            |> Bonfire.Common.Repo.maybe_preload(:settings)
            |> Characters.mark_as(:local)
            |> Map.put(:account, account)

          _ ->
            error(e, "User #{custom_username} could not be created or found")
        end

      {:error, %Ecto.Changeset{valid?: false}} = e ->
        debug(e)
        i = opts_or_extra[:i] || 1
        if i < 3, do: fake_user!(account, attrs, opts_or_extra ++ [i: i + 1]), else: e
    end
  end

  def fake_user!(name, user_attrs, opts_or_extra) when is_binary(name) do
    fake_user!(
      fake_account!(),
      Enum.into(user_attrs, %{
        name: name,
        username: name
      }),
      opts_or_extra
    )
  end

  def fake_user!(account_attrs, user_attrs, opts_or_extra) do
    fake_account!(account_attrs)
    |> fake_user!(user_attrs, opts_or_extra)
  end

  @doc "Makes `user` an instance moderator (the Instance Moderators circle, which moderates the instance), short of an admin."
  def instance_moderator!(user) do
    Bonfire.Boundaries.Circles.add_to_circles(
      user,
      Bonfire.Boundaries.Scaffold.Instance.mod_circle(),
      skip_boundary_check: true
    )

    user
  end

  @doc "Gives `user` a custom instance role: a new circle granted only `verbs` (one or a list) on the instance permission list, as an admin creates one. Returns `user`."
  def instance_role!(user, verbs) do
    verbs = List.wrap(verbs)

    {:ok, circle} =
      Bonfire.Boundaries.Circles.create(fake_user!(), "role #{Enum.join(verbs, " ")}")

    {:ok, _} =
      Bonfire.Boundaries.Circles.add_to_circles(user, circle, skip_boundary_check: true)

    for verb <- verbs do
      {:ok, _} =
        Bonfire.Boundaries.Grants.grant(
          circle.id,
          Bonfire.Boundaries.Scaffold.Instance.instance_acl(),
          verb,
          true,
          skip_boundary_check: true
        )
    end

    user
  end

  @doc """
  Clears all cached values that can cause issues in tests.
  Call this in your test setup or teardown.
  """
  def clear_caches do
    Bonfire.Me.Users.clear_cache()
    Bonfire.Me.Accounts.clear_cache()
    :ok
  end
end
