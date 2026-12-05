defmodule Bonfire.Me.InstanceSettingsAdminCheckTest do
  @moduledoc "Only an instance admin, or a user whose role holds `:configure` on the instance permission list, changes instance settings. The check reads the admin flag on the acting user's account: an admin whose flag wasn't loaded with their account is an error in tests (so the caller can preload it), never a silent refusal. Settings in other scopes don't look at the flag."
  # instance-scope settings are mirrored into the global Application env, which the sandbox doesn't roll back
  use Bonfire.Me.DataCase, async: false
  @moduletag :backend

  alias Bonfire.Common.Settings
  alias Bonfire.Data.Identity.Account
  alias Bonfire.Me.Fake

  @key [__MODULE__, :probe]

  defp clear_instance_setting do
    if Bonfire.Common.Config.get(@key, nil) != nil do
      [otp_app | keys] = Bonfire.Common.Config.keys_tree(@key)
      Bonfire.Common.Config.delete(keys, otp_app)
    end
  end

  # the user with their account loaded, as `current_account(opts)` finds it on them, with or without its `instance_admin`
  defp with_account(user, account, preload_flag?) do
    account = repo().get!(Account, account.id)

    Map.put(
      user,
      :account,
      if(preload_flag?, do: repo().preload(account, :instance_admin), else: account)
    )
  end

  setup do
    clear_instance_setting()
    on_exit(&clear_instance_setting/0)

    admin_account = Fake.fake_account!()

    {:ok, admin} =
      Bonfire.Me.Users.make_admin(Fake.fake_user!(admin_account), skip_boundary_check: true)

    user_account = Fake.fake_account!()
    user = Fake.fake_user!(user_account)

    unloaded_admin = with_account(admin, admin_account, false)
    assert %Ecto.Association.NotLoaded{} = unloaded_admin.account.instance_admin

    %{
      loaded_admin: with_account(admin, admin_account, true),
      unloaded_admin: unloaded_admin,
      non_admin: with_account(user, user_account, true),
      unloaded_non_admin: with_account(user, user_account, false)
    }
  end

  test "an instance admin changes an instance setting", %{
    loaded_admin: loaded_admin,
    unloaded_admin: unloaded_admin,
    non_admin: non_admin
  } do
    assert {:ok, _} = Settings.put(@key, true, scope: :instance, current_user: loaded_admin)
    assert Settings.get(@key, nil, :instance) == true, "control: an admin changes it"

    assert_raise RuntimeError, ~r/preload instance_admin/, fn ->
      Settings.put(@key, false, scope: :instance, current_user: unloaded_admin)
    end

    assert_raise Bonfire.Fail, fn ->
      Settings.put(@key, false, scope: :instance, current_user: non_admin)
    end

    assert Settings.get(@key, nil, :instance) == true
  end

  test "`Settings.can_configure_instance?/1`: instance admins only, loading the admin flag when it isn't",
       %{
         loaded_admin: loaded_admin,
         unloaded_admin: unloaded_admin,
         non_admin: non_admin
       } do
    assert Settings.can_configure_instance?(loaded_admin)
    # the reason it exists: an admin reached through the current user arrives without the flag
    assert Settings.can_configure_instance?(unloaded_admin)
    refute Settings.can_configure_instance?(non_admin)
    refute Settings.can_configure_instance?(nil)
  end

  test "a user can be given in place of options, as some callers do", %{
    unloaded_non_admin: unloaded_non_admin
  } do
    # eg. `Bonfire.Files.EmojiUploader.archive_emoji/3` passes the user (or a scope) as the options: this raised when `put/3` read `opts[:replace]` from a struct
    assert {:ok, _} = Settings.put([__MODULE__, :own_probe], true, unloaded_non_admin)
  end

  test "a setting of the user's own doesn't look at the admin flag", %{
    unloaded_non_admin: unloaded_non_admin
  } do
    assert {:ok, _} = Settings.put(@key, true, scope: :user, current_user: unloaded_non_admin)
  end

  # a user in a circle granted `verb` on the instance permission list, as a custom instance role is (`team-docs/plans/instance-settings-access-stage-1.md`)
  defp with_instance_verb(verb) do
    account = Fake.fake_account!()
    user = Fake.instance_role!(Fake.fake_user!(account), verb)

    with_account(user, account, true)
  end

  test "a custom role holding :configure changes an instance setting, another role doesn't", %{
    non_admin: non_admin
  } do
    configurer = with_instance_verb(:configure)
    mediator = with_instance_verb(:mediate)

    assert Settings.can_configure_instance?(configurer)
    refute Settings.can_configure_instance?(mediator)
    refute Settings.can_configure_instance?(non_admin)

    assert {:ok, _} = Settings.put(@key, true, scope: :instance, current_user: configurer)
    assert Settings.get(@key, nil, :instance) == true

    for user <- [mediator, non_admin] do
      assert_raise Bonfire.Fail, fn ->
        Settings.put(@key, false, scope: :instance, current_user: user)
      end
    end

    assert Settings.get(@key, nil, :instance) == true
  end

  # the client may send a scope, but only as a selector: a map (`%{"id" => ...}`) is never a scope (`Settings.resolve_scope/2`), so it can't reach another user's settings
  test "a map scope sent by a client changes nobody's settings", %{
    non_admin: non_admin,
    loaded_admin: other
  } do
    key = [__MODULE__, :map_scope_probe]

    assert_raise Bonfire.Fail, fn ->
      Settings.put(key, "changed", scope: %{"id" => other.id}, current_user: non_admin)
    end

    # read back from the database, not the user struct the test holds
    assert Settings.get(key, nil, current_user: Bonfire.Me.Users.get_current(other.id)) == nil

    assert {:ok, _} = Settings.put(key, "mine", current_user: non_admin, scope: :user),
           "control: my own settings take a change"
  end
end
