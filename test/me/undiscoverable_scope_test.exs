defmodule Bonfire.Me.Users.UndiscoverableScopeTest do
  @moduledoc """
  The ACLs and search index of a profile follow a stored `undiscoverable` value only for the profiles the write's scope covers, and only once the write is stored: a user-scope value for that profile, an account-scope value for the account's own profiles that have no value of their own, and an instance-scope value (the default for new users) for none. A refused write changes nothing.

  Who is listed for guests is the observable side effect: the hook swaps a profile's ACLs between `everyone_may_see_read` and `everyone_may_read`, which is what `Users.list/1` filters guests by (as `UndiscoverableToggleTest` checks).
  """
  # instance-scope settings are mirrored into the global Application env, which the sandbox doesn't roll back
  use Bonfire.Me.DataCase, async: false
  @moduletag :backend

  alias Bonfire.Common.Config
  alias Bonfire.Common.Settings
  alias Bonfire.Data.Identity.Account
  alias Bonfire.Me.Fake
  alias Bonfire.Me.Users

  @key [Users, :undiscoverable]

  # put back what the instance had, so users created by later tests get the usual default
  defp restore_instance_setting(original) do
    case original do
      nil ->
        if Config.get(@key, nil) != nil do
          [otp_app | keys] = Config.keys_tree(@key)
          Config.delete(keys, otp_app)
        end

      value ->
        Config.put(@key, value)
    end
  end

  # the user with their account and its admin flag loaded, as `current_account(opts)` finds it on them (see `InstanceSettingsAdminCheckTest`)
  defp with_account(user, account) do
    account = Account |> repo().get!(account.id) |> repo().preload(:instance_admin)
    Map.put(user, :account, account)
  end

  defp listed?(user, viewer_opts),
    do: user.id in Enum.map(Users.list(viewer_opts), & &1.id)

  defp own_value(user) do
    user = repo().maybe_preload(user, :settings, force: true)
    Settings.get(@key, nil, current_user: user, one_scope_only: true)
  end

  setup do
    original = Config.get(@key, nil)
    restore_instance_setting(nil)
    on_exit(fn -> restore_instance_setting(original) end)

    admin_account = Fake.fake_account!()
    {:ok, admin} = Users.make_admin(Fake.fake_user!(admin_account), skip_boundary_check: true)

    member_account = Fake.fake_account!()
    member = Fake.fake_user!(member_account)

    %{admin: with_account(admin, admin_account), member: with_account(member, member_account)}
  end

  # the undiscoverable hooks act only within the write's scope, and only once it is authorised
  describe "undiscoverable at instance scope" do
    test "an admin making new users undiscoverable at instance scope leaves their own profile as it was",
         %{admin: admin} do
      # the positive first
      assert listed?(admin, current_user: nil)
      assert own_value(admin) == nil

      assert {:ok, _} =
               Settings.set(%{Users => %{undiscoverable: true}},
                 scope: :instance,
                 current_user: admin
               )

      assert Settings.get(@key, nil, :instance) == true, "control: the instance value is stored"

      # the admin's own setting and ACLs are untouched: still listed for guests
      assert own_value(admin) == nil
      assert listed?(admin, current_user: nil)
    end

    test "a member refused at instance scope keeps their own profile as it was", %{member: member} do
      # the positive first
      assert listed?(member, current_user: nil)

      # an instance write by a member is refused, as an error or as `Bonfire.Fail` (`check_scope/2`), whichever check refuses it first
      refused =
        try do
          Settings.set(%{Users => %{undiscoverable: true}},
            scope: :instance,
            current_user: member
          )
        rescue
          e in Bonfire.Fail -> {:error, e}
        end

      assert {:error, _} = refused
      assert Settings.get(@key, nil, :instance) == nil

      # no side effect before authorisation: still listed for guests
      assert own_value(member) == nil
      assert listed?(member, current_user: nil)
    end
  end

  # an account-scope value covers the account's own profiles, and a profile's own value still wins for it
  describe "undiscoverable at account scope" do
    setup do
      account = Fake.fake_account!()
      first = Fake.fake_user!(account)
      second = Fake.fake_user!(account)

      %{
        account: account,
        first: with_account(first, account),
        second: with_account(second, account)
      }
    end

    defp put_account_scope(value, user),
      do:
        Settings.set(%{Users => %{undiscoverable: value}},
          scope: :account,
          current_user: user,
          current_account: user.account
        )

    test "makes each of the account's own profiles undiscoverable", %{
      first: first,
      second: second
    } do
      # the positive first
      assert listed?(first, current_user: nil)
      assert listed?(second, current_user: nil)

      assert {:ok, _} = put_account_scope(true, first)

      refute listed?(first, current_user: nil)
      refute listed?(second, current_user: nil)
      # the value is the account's, not copied onto the profiles
      assert own_value(first) == nil
      assert own_value(second) == nil
    end

    test "makes them discoverable again", %{first: first, second: second} do
      assert {:ok, _} = put_account_scope(true, first)
      # the positive first
      refute listed?(first, current_user: nil)
      refute listed?(second, current_user: nil)

      assert {:ok, _} = put_account_scope(false, first)

      assert listed?(first, current_user: nil)
      assert listed?(second, current_user: nil)
    end

    test "leaves a profile shared with the account as it was", %{account: account, first: first} do
      org = Fake.fake_user!(Fake.fake_account!())

      assert {:ok, _} =
               Bonfire.Me.SharedUsers.add_account(org, "@" <> first.character.username, %{},
                 current_user: org
               )

      # control: the account reaches the shared profile, so `Users.by_account/2` would have acted on it
      assert org.id in Enum.map(Users.by_account(account), & &1.id)
      assert listed?(org, current_user: nil)

      assert {:ok, _} = put_account_scope(true, first)

      refute listed?(first, current_user: nil), "control: the account's own profile changed"
      assert listed?(org, current_user: nil)
    end

    test "leaves a profile with its own value as it was", %{first: first, second: second} do
      assert {:ok, _} =
               Settings.set(%{Users => %{undiscoverable: false}}, current_user: second)

      assert own_value(second) == false
      assert listed?(second, current_user: nil)

      assert {:ok, _} = put_account_scope(true, first)

      refute listed?(first, current_user: nil), "control: a profile without its own value changed"
      assert listed?(second, current_user: nil)
    end
  end
end
