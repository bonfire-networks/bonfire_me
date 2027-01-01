defmodule Bonfire.Me.UsersTest do
  use Bonfire.Me.DataCase, async: true
  import Bonfire.Files.Simulation

  alias Bonfire.Me.Fake
  alias Bonfire.Me.Accounts
  alias Bonfire.Me.Users
  alias Bonfire.Me.Characters
  alias Bonfire.Data.Identity.Account

  defp admin_account?(account_id) do
    Account |> repo().get!(account_id) |> repo().preload(:instance_admin) |> Accounts.is_admin?()
  end

  defp admin_display_user_id(account_id) do
    Account
    |> repo().get!(account_id)
    |> repo().preload(:instance_admin)
    |> e(:instance_admin, :user_id, nil)
  end

  alias Bonfire.Files
  alias Bonfire.Files.IconUploader

  test "creation works" do
    assert {:ok, account} = Accounts.signup(signup_form())
    attrs = create_user_form()
    assert {:ok, user} = Users.create(attrs, account)
    user = repo().preload(user, [:profile, :character])
    assert Characters.clean_username(attrs.character.username) == user.character.username
    assert attrs.profile.name == user.profile.name
    assert attrs.profile.summary == user.profile.summary
  end

  describe "a local user's bio" do
    # a real TLD: the formatter checks it in tests too, and does not link a `.local` host
    @bio_url "https://example.com/notes"

    defp stored_bio(user) do
      {:ok, user} = Users.by_id(user.id)
      e(repo().maybe_preload(user, :profile), :profile, :summary, nil)
    end

    test "has its bare URLs linked when the user is created" do
      assert {:ok, account} = Accounts.signup(signup_form())

      assert {:ok, user} =
               Users.create(create_user_form(%{summary: "Notes at #{@bio_url}"}), account)

      assert stored_bio(user) =~ "](#{@bio_url})"
    end

    test "has its bare URLs linked when the bio is edited, and linked once when edited again" do
      user = Fake.fake_user!()

      assert {:ok, user} = Users.update(user, %{profile: %{summary: "Notes at #{@bio_url}"}})

      linked = stored_bio(user)
      assert linked =~ "](#{@bio_url})"

      # saved again as the edit form shows it, already linked
      assert {:ok, _} = Users.update(user, %{profile: %{summary: linked}})
      assert stored_bio(user) == linked
    end
  end

  test "usernames must be unique" do
    assert {:ok, account} = Accounts.signup(signup_form())
    attrs = create_user_form()
    assert {:ok, _user} = Users.create(attrs, account)
    assert {:error, changeset} = Users.create(attrs, account)
    assert %{character: character, profile: profile} = changeset.changes
    assert profile.valid?
    assert([username: {_, _}] = character.errors)
  end

  test "the username hash is of the username as stored, after cleaning" do
    assert {:ok, account} = Accounts.signup(signup_form())
    assert {:ok, user} = Users.create(create_user_form(%{username: "a b!"}), account)
    character = repo().preload(user, :character).character
    assert character.username == "a_b"
    assert character.username_hash == Bonfire.Data.Identity.Character.hash("a_b")
  end

  describe "non-ASCII usernames" do
    test "are cleaned to ASCII unless enabled" do
      assert {:ok, account} = Accounts.signup(signup_form())
      assert {:ok, user} = Users.create(create_user_form(%{username: "josé"}), account)
      assert repo().preload(user, :character).character.username == "jos"
    end

    # opt-in with the UNICODE_USERNAMES env var
    defp enable_unicode_usernames,
      do: Process.put([:bonfire_me, Bonfire.Me.Characters, :unicode_usernames], true)

    # the profile name is set apart from the username, since names have their own minimum length
    defp create_username(username) do
      {:ok, account} = Accounts.signup(signup_form())
      Users.create(create_user_form(%{username: username, name: "Test #{username}"}), account)
    end

    for username <- ["josé", "你好", "日本語"] do
      test "#{username} is kept when enabled" do
        enable_unicode_usernames()
        assert {:ok, user} = create_username(unquote(username))
        assert repo().preload(user, :character).character.username == unquote(username)
      end
    end

    test "are stored in NFC when enabled" do
      enable_unicode_usernames()

      # nfd is "e" followed by a combining acute accent (U+0301), nfc is the precomposed "é" (U+00E9). They look identical in source, so the refute below proves they differ.
      nfd = "josé"
      nfc = "josé"
      refute nfd == nfc

      assert {:ok, user} = create_username(nfd)
      assert repo().preload(user, :character).character.username == nfc
    end

    test "other characters are still cleaned when enabled" do
      enable_unicode_usernames()
      assert {:ok, user} = create_username("a b!")
      assert repo().preload(user, :character).character.username == "a_b"
    end

    test "a 1-character username (李) is kept when enabled" do
      enable_unicode_usernames()
      assert {:ok, user} = create_username("李")
      assert repo().preload(user, :character).character.username == "李"
    end

    test "a 1-character username is refused unless enabled" do
      assert {:error, changeset} = create_username("a")
      assert Keyword.has_key?(changeset.changes.character.errors, :username)
    end

    # many CJK names are 1 or 2 characters long
    for name <- ["李", "你好"] do
      test "a profile name of #{String.length(name)} character(s) (#{name}) is accepted when enabled" do
        enable_unicode_usernames()
        {:ok, account} = Accounts.signup(signup_form())

        assert {:ok, user} =
                 Users.create(
                   create_user_form(%{username: "test_short_name", name: unquote(name)}),
                   account
                 )

        assert repo().preload(user, :profile).profile.name == unquote(name)
      end
    end

    test "a profile name shorter than 3 characters is refused unless enabled" do
      {:ok, account} = Accounts.signup(signup_form())

      assert {:error, changeset} =
               Users.create(create_user_form(%{username: "test_short_name", name: "李"}), account)

      assert Keyword.has_key?(changeset.changes.profile.errors, :name)
    end

    # a look-alike of an existing username would let someone impersonate its owner
    for {existing, lookalike, why} <- [
          {"alice", "аlice", "Cyrillic а"},
          {"jose", "josé", "an accent"}
        ] do
      test "#{lookalike} is refused when #{existing} exists (#{why})" do
        enable_unicode_usernames()
        assert {:ok, user} = create_username(unquote(existing))
        assert repo().preload(user, :character).character.username == unquote(existing)

        assert {:error, changeset} = create_username(unquote(lookalike))
        assert %{character: character} = changeset.changes
        assert Keyword.has_key?(character.errors, :username_hash)
      end
    end
  end

  test "user creation blocked when max_per_account reached" do
    Process.put(
      [:bonfire_me, Bonfire.Me.Users, :max_per_account],
      1
    )

    assert {:ok, account} = Accounts.signup(signup_form())
    assert {:ok, _user} = Users.create(create_user_form(), account)
    assert catch_throw(Users.create(create_user_form(), account))
    Process.delete([:bonfire_me, Bonfire.Me.Users, :max_per_account])
  end

  describe "max_per_account for admins and those who may :invite" do
    setup do
      Process.put([:bonfire_me, Bonfire.Me.Users, :max_per_account], 1)

      assert {:ok, account} = Accounts.signup(signup_form())
      assert {:ok, user} = Users.create(create_user_form(), account)
      {:ok, account: account, user: user}
    end

    test "an admin account can create past the cap", %{account: account, user: user} do
      assert {:ok, _} = Users.make_admin(user, skip_boundary_check: true)
      account = Account |> repo().get!(account.id) |> repo().preload(:instance_admin)

      assert {:ok, _} = Users.create(create_user_form(), account)
    end

    test "a signed-in moderator can create past the cap", %{account: account, user: user} do
      Fake.instance_moderator!(user)

      assert {:ok, _} =
               Users.create(create_user_form(), %{current_account: account, current_user: user})
    end

    test "a moderator profile on the account lifts the cap when nobody is signed in", %{
      account: account,
      user: user
    } do
      Fake.instance_moderator!(user)

      assert {:ok, _} =
               Users.create(create_user_form(), %{current_account: account, current_user: nil})
    end

    test "a custom instance role with :invite can create past the cap", %{
      account: account,
      user: user
    } do
      Fake.instance_role!(user, :invite)

      assert {:ok, _} =
               Users.create(create_user_form(), %{current_account: account, current_user: user})
    end

    test "a plain profile is still capped when signed in", %{account: account, user: user} do
      assert catch_throw(
               Users.create(create_user_form(), %{current_account: account, current_user: user})
             )
    end
  end

  test "fetching by username" do
    assert {:ok, account} = Accounts.signup(signup_form())
    attrs = create_user_form()
    assert {:ok, _user} = Users.create(attrs, account)
    username = Characters.clean_username(attrs.character.username)
    assert {:ok, user} = Users.by_username(username)
    assert user.character.username == username
    assert user.profile.name == attrs.profile.name
    assert user.profile.summary == attrs.profile.summary
  end

  test "a user with no profile row gets one when they save a profile name" do
    user = Fake.fake_user!()

    import Ecto.Query, only: [from: 2]
    repo().delete_all(from(p in Bonfire.Data.Social.Profile, where: p.id == ^user.id))
    user = repo().preload(user, :profile, force: true)
    refute user.profile

    # the same call the profile edit form makes
    assert {:ok, _} = Users.update(user, %{"profile" => %{"name" => "New Name"}})

    assert %{name: "New Name"} = repo().get(Bonfire.Data.Social.Profile, user.id)
  end

  test "deletion works" do
    Oban.Testing.with_testing_mode(:inline, fn ->
      assert {:ok, account} = Accounts.signup(signup_form())
      attrs = create_user_form()
      username = Characters.clean_username(attrs.character.username)

      assert {:ok, user} = Users.create(attrs, account)
      assert Users.by_username!(username)

      {:ok, _} =
        Users.enqueue_delete(user)
        |> debug("del?")

      refute Users.by_username!(username)
    end)
  end

  test "deletion an account also deletes its users" do
    Oban.Testing.with_testing_mode(:inline, fn ->
      assert {:ok, account} = Accounts.signup(signup_form())

      attrs = create_user_form()
      username = Characters.clean_username(attrs.character.username)

      assert {:ok, user} = Users.create(attrs, account)

      {:ok, _} =
        Accounts.enqueue_delete(account)
        |> debug("del?")

      refute Accounts.get_current(Enums.id(account))
      refute Users.by_username!(username)
    end)
  end

  test "can create a user with avatar, and when user is deleted it also deletes avatar file" do
    %{user: me, upload: upload, path: path, url: url} =
      fake_user_with_avatar!()

    assert path || url,
           "Expected a path or URL for the uploaded file, got neither."

    assert {:ok, _} = Bonfire.Me.DeleteWorker.delete_structs_now(me)

    if path do
      refute File.exists?(path)
    end
  end

  test "first user is automatically promoted to admin" do
    # first user is automatically admin (but not in test env), so we change env for the sake of the test
    Process.put([:bonfire, :env], :prod)

    # a first user marks the instance as new, and instance settings are mirrored in the global Application env, which the sandbox doesn't roll back
    on_exit(fn ->
      [otp_app | keys] = Bonfire.Common.Config.keys_tree([:ui, :instance_setup, :started])

      if Bonfire.Common.Config.get([:ui, :instance_setup, :started]) != nil,
        do: Bonfire.Common.Config.delete(keys, otp_app)
    end)

    # explicitly set is_first_account? to bypass the count check which can be affected by other async tests
    assert {:ok, account} = Accounts.signup(signup_form(), is_first_account?: true)
    assert Accounts.is_admin?(account)
    attrs = create_user_form()
    assert {:ok, user} = Users.create(attrs, account)
    assert Accounts.is_admin?(user)
  end

  describe "login" do
    test "by: :username" do
      attrs = signup_form()
      assert {:ok, %{id: account_id} = account} = Accounts.signup(attrs)
      attrs_u = create_user_form()
      assert {:ok, %{id: user_id} = user} = Users.create(attrs_u, account)

      assert {:ok, %{id: account_id}, %{id: user_id}} =
               Accounts.login(%{
                 email_or_username: user.character.username,
                 password: attrs.credential.password
               })
    end

    test "updates the last_login / last seen date" do
      attrs = signup_form()
      assert {:ok, %{id: account_id} = account} = Accounts.signup(attrs, must_confirm?: false)

      attrs_u = create_user_form()
      assert {:ok, %{id: user_id} = user} = Users.create(attrs_u, account)

      # last-seen is recorded per-profile as subject=account, object=user (see issue #2220)
      refute Bonfire.Social.Seen.last_date(account_id, user_id)
      refute Bonfire.Social.Seen.last_date(user_id, account_id)
      refute Bonfire.Social.Seen.last_date(account_id, account_id)

      assert {:ok, %{id: account_id}, %{id: user_id}} =
               Accounts.login(%{
                 email_or_username: user.character.username,
                 password: attrs.credential.password
               })

      last_datetime = Bonfire.Social.Seen.last_date(account_id, user_id)
      assert DateTime.to_date(last_datetime) == Date.utc_today()

      refute Bonfire.Social.Seen.last_date(user_id, account_id)
      refute Bonfire.Social.Seen.last_date(account_id, account_id)
    end
  end

  describe "transfer_to_account/3" do
    test "moves the profile from one account to another, and it stays a Person (no Organisation conversion)" do
      assert {:ok, account_a} = Accounts.signup(signup_form())
      assert {:ok, account_b} = Accounts.signup(signup_form())
      assert {:ok, user} = Users.create(create_user_form(), account_a)

      # precondition: owned by A, not B
      assert Enum.any?(Users.by_account(account_a), &(&1.id == user.id))
      refute Enum.any?(Users.by_account(account_b), &(&1.id == user.id))
      refute Bonfire.Common.URIs.shared_user?(user)

      assert {:ok, _} = Users.transfer_to_account(user, account_b, skip_boundary_check: true)

      # now owned by B, no longer by A
      refute Enum.any?(Users.by_account(account_a), &(&1.id == user.id))
      assert Enum.any?(Users.by_account(account_b), &(&1.id == user.id))
      # still a Person — transfer never touches the shared_user mixin
      refute Bonfire.Common.URIs.shared_user?(repo().preload(user, :shared_user, force: true))
    end

    test "enforces the target account's max_per_account by default" do
      Process.put([:bonfire_me, Bonfire.Me.Users, :max_per_account], 1)

      assert {:ok, account_a} = Accounts.signup(signup_form())
      assert {:ok, account_b} = Accounts.signup(signup_form())
      # fill B to its cap of 1
      assert {:ok, _b_user} = Users.create(create_user_form(), account_b)
      assert {:ok, user} = Users.create(create_user_form(), account_a)

      assert catch_throw(Users.transfer_to_account(user, account_b, skip_boundary_check: true))
      # unchanged: still owned by A
      assert Enum.any?(Users.by_account(account_a), &(&1.id == user.id))
    end

    test "an admin profile: by default the source keeps admin, the moved profile is no longer admin, and the stale display-user link is cleared" do
      assert {:ok, account_a} = Accounts.signup(signup_form())
      assert {:ok, user} = Users.create(create_user_form(), account_a)
      assert {:ok, user} = Users.make_admin(user, skip_boundary_check: true)
      assert admin_account?(account_a.id)
      assert admin_display_user_id(account_a.id) == user.id

      assert {:ok, account_b} = Accounts.signup(signup_form())
      refute admin_account?(account_b.id)

      assert {:ok, _moved} = Users.transfer_to_account(user, account_b, skip_boundary_check: true)

      # source stays admin, but its now-foreign displayed-admin link is cleared
      assert admin_account?(account_a.id)
      assert admin_display_user_id(account_a.id) == nil
      # destination is not admin → the moved profile is no longer admin
      refute admin_account?(account_b.id)
    end

    test "an admin profile with transfer_admin: demotes the source and grants the destination" do
      assert {:ok, account_a} = Accounts.signup(signup_form())
      assert {:ok, user} = Users.create(create_user_form(), account_a)
      assert {:ok, user} = Users.make_admin(user, skip_boundary_check: true)
      assert {:ok, account_b} = Accounts.signup(signup_form())

      assert {:ok, _moved} =
               Users.transfer_to_account(user, account_b,
                 transfer_admin: true,
                 skip_boundary_check: true
               )

      refute admin_account?(account_a.id)
      assert admin_account?(account_b.id)
    end

    test "bypasses max_per_account when skip_max_per_account is passed (admin override)" do
      Process.put([:bonfire_me, Bonfire.Me.Users, :max_per_account], 1)

      assert {:ok, account_a} = Accounts.signup(signup_form())
      assert {:ok, account_b} = Accounts.signup(signup_form())
      assert {:ok, _b_user} = Users.create(create_user_form(), account_b)
      assert {:ok, user} = Users.create(create_user_form(), account_a)

      assert {:ok, _} =
               Users.transfer_to_account(user, account_b,
                 skip_max_per_account: true,
                 skip_boundary_check: true
               )

      assert Enum.any?(Users.by_account(account_b), &(&1.id == user.id))
    end
  end

  describe "local_by_id_or_username/1" do
    test "resolves a local user by bare username, @username, id, and name@local-domain" do
      assert {:ok, account} = Accounts.signup(signup_form())
      assert {:ok, user} = Users.create(create_user_form(), account)
      username = user.character.username
      local = Bonfire.Common.URIs.base_domain()

      for input <- [username, "@" <> username, user.id, "#{username}@#{local}"] do
        assert %{id: uid} = Users.local_by_id_or_username(input),
               "expected to resolve #{inspect(input)}"

        assert uid == user.id
      end
    end

    test "rejects a remote handle, an email, and an unknown username" do
      refute Users.local_by_id_or_username("nobody_#{System.unique_integer([:positive])}")
      refute Users.local_by_id_or_username("someone@remote.example.social")
      refute Users.local_by_id_or_username("someone@example.com")
    end
  end

  describe "search/2" do
    test "falls back to a DB query when the search index returns no results" do
      name = "searchablefallback#{System.unique_integer([:positive])}"
      user = Fake.fake_user!(%{}, %{name: name})

      results = Users.search(name)

      assert is_list(results)
      assert Enum.any?(results, &(Bonfire.Common.Enums.id(&1) == user.id))
    end

    test "returns results with profile and character preloaded" do
      name = "searchablepreload#{System.unique_integer([:positive])}"
      user = Fake.fake_user!(%{}, %{name: name})

      result = Users.search(name) |> Enum.find(&(Bonfire.Common.Enums.id(&1) == user.id))

      assert result
      assert e(result, :profile, :name, nil) == name
      assert e(result, :character, :username, nil)
    end
  end

  describe "get_in_account/2 membership scoping" do
    test "returns a user belonging to the account" do
      account = Fake.fake_account!()
      me = Fake.fake_user!(account)

      assert %{id: id} = Users.get_in_account(me.id, account.id)
      assert id == me.id
    end

    test "returns nil for a user of a different account" do
      account = Fake.fake_account!()
      other = Fake.fake_user!(Fake.fake_account!())

      assert is_nil(Users.get_in_account(other.id, account.id))
    end

    test "returns a shared user for a caretaker account" do
      account_a = Fake.fake_account!()
      org = Fake.fake_user!(account_a)
      account_b = Fake.fake_account!()
      user_b = Fake.fake_user!(account_b)

      {:ok, _} =
        Bonfire.Me.SharedUsers.add_account(org, "@" <> user_b.character.username, %{},
          current_user: org
        )

      assert %{id: id} = Users.get_in_account(org.id, account_b.id)
      assert id == org.id
    end
  end
end
