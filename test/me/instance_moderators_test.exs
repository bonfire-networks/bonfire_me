defmodule Bonfire.Me.InstanceModeratorsTest do
  @moduledoc """
  The people who moderate the instance: the members of the mod circle. `make_admin` adds the admin circle only, so an admin is not a moderator, but an instance with no moderator (every one, until someone is added) falls back to its admins, so that what is sent to its moderators reaches someone. `list_admins_and_moderators/1` is for the callers that want all of them.
  """
  use Bonfire.Me.DataCase, async: true
  @moduletag :backend

  alias Bonfire.Me.Accounts
  alias Bonfire.Me.Fake
  alias Bonfire.Me.SharedUsers
  alias Bonfire.Me.Users

  defp user_ids(users), do: Enum.map(users, & &1.id)

  defp admin! do
    {:ok, admin} = Users.make_admin(Fake.fake_user!(), skip_boundary_check: true)
    admin
  end

  test "with no moderator, the moderators are the admins" do
    admin = admin!()

    assert admin.id in user_ids(Users.list_moderators())
  end

  test "the moderators are the members of the mod circle, and not the admins" do
    admin = admin!()
    moderator = Fake.instance_moderator!(Fake.fake_user!())

    moderators = user_ids(Users.list_moderators())

    assert moderator.id in moderators
    refute admin.id in moderators
  end

  test "make_moderator puts a user in the moderators, and revoke_moderator takes them out" do
    admin = admin!()
    user = Fake.fake_user!()

    assert {:ok, _} = Users.make_moderator(user, skip_boundary_check: true)
    assert user.id in user_ids(Users.list_moderators())
    refute admin.id in user_ids(Users.list_moderators())

    assert {:ok, _} = Users.revoke_moderator(user, skip_boundary_check: true)
    refute user.id in user_ids(Users.list_moderators())
    # no moderator left: the admins stand in again
    assert admin.id in user_ids(Users.list_moderators())
  end

  test "make_moderator refuses a shared profile" do
    assert {:ok, account} = Accounts.signup(signup_form())
    assert {:ok, team} = Users.create(create_user_form(), account)
    SharedUsers.init_shared_user(team, %{}, current_account: account)

    assert {:error, _} = Users.make_moderator(team, skip_boundary_check: true)
    refute team.id in user_ids(Users.list_admins_and_moderators())
  end

  test "make_admin makes a moderator too when asked to, and not otherwise" do
    plain = admin!()

    assert {:ok, also_moderator} =
             Users.make_admin(Fake.fake_user!(), moderator: true, skip_boundary_check: true)

    Fake.instance_moderator!(Fake.fake_user!())

    moderators = user_ids(Users.list_moderators())
    assert also_moderator.id in moderators
    refute plain.id in moderators
  end

  describe "who may see them: list_visible_moderators/1, by the instance's `show_moderators_to`" do
    # Config.get reads these per test process; the list is cached, so start from the current DB
    setup do
      Users.list_declared_moderators(cache: :reset)
      admin = admin!()
      Users.list_declared_moderators(cache: :reset)
      {:ok, admin: admin, viewer: Fake.fake_user!()}
    end

    test "everyone, by default", %{admin: admin, viewer: viewer} do
      assert admin.id in user_ids(Users.list_visible_moderators(nil))
      assert admin.id in user_ids(Users.list_visible_moderators(viewer))
    end

    test "signed-in people only", %{admin: admin, viewer: viewer} do
      Process.put([:bonfire_me, Users, :show_moderators_to], :users)

      assert Users.list_visible_moderators(nil) == []
      assert admin.id in user_ids(Users.list_visible_moderators(viewer))
    end

    test "nobody", %{viewer: viewer, admin: admin} do
      Process.put([:bonfire_me, Users, :show_moderators_to], :nobody)

      assert Users.list_visible_moderators(nil) == []
      assert Users.list_visible_moderators(viewer) == []
      assert Users.list_visible_moderators(admin) == []
    end

    test "an instance that hid them from guests with the older setting still does", %{
      admin: admin,
      viewer: viewer
    } do
      Process.put([:bonfire_ui_me, Bonfire.UI.Me.WidgetUsersLive, :show_guests], false)

      assert Users.list_visible_moderators(nil) == []
      assert admin.id in user_ids(Users.list_visible_moderators(viewer))
    end
  end

  describe "list_instance_wide/2: who holds a verb for the whole instance" do
    alias Bonfire.Boundaries.Circles
    alias Bonfire.Boundaries.Grants
    alias Bonfire.Boundaries.Scaffold.Instance

    defp circle_with!(members, name) do
      assert {:ok, circle} = Circles.create(Fake.fake_user!(), name)

      for member <- members,
          do: assert({:ok, _} = Circles.add_to_circles(member, circle, skip_boundary_check: true))

      circle
    end

    defp grant_instance_wide!(circle, verb, value),
      do: Grants.grant(circle.id, Instance.instance_acl(), verb, value, skip_boundary_check: true)

    test "lists the admins and the members of the mod circle, who hold it by default" do
      admin = admin!()
      moderator = Fake.instance_moderator!(Fake.fake_user!())
      someone = Fake.fake_user!()

      holders = user_ids(Users.list_instance_wide(:mediate))

      assert admin.id in holders
      assert moderator.id in holders
      refute someone.id in holders
    end

    test "lists the members of any circle the instance gave it to, and nobody else" do
      member = Fake.fake_user!()
      outsider = Fake.fake_user!()
      circle = circle_with!([member], "reviewers")
      grant_instance_wide!(circle, :mediate, true)

      holders = user_ids(Users.list_instance_wide(:mediate))

      assert member.id in holders
      refute outsider.id in holders
    end

    test "leaves out whoever is denied it, though they hold it through another circle" do
      member = Fake.instance_moderator!(Fake.fake_user!())
      denied = circle_with!([member], "not reviewers")
      grant_instance_wide!(denied, :mediate, false)

      refute member.id in user_ids(Users.list_instance_wide(:mediate))
    end

    test "an admin holds it whatever the grants say" do
      admin = admin!()
      denied = circle_with!([admin], "not reviewers")
      grant_instance_wide!(denied, :mediate, false)

      assert admin.id in user_ids(Users.list_instance_wide(:mediate))
    end
  end

  test "the admins and the moderators are both listed, an admin who is also a moderator once" do
    admin = admin!()
    moderator = Fake.instance_moderator!(Fake.fake_user!())
    both = Fake.instance_moderator!(admin!())

    all = user_ids(Users.list_admins_and_moderators())

    assert admin.id in all
    assert moderator.id in all
    assert Enum.count(all, &(&1 == both.id)) == 1
  end

  test "the instance is a shared responsibility once two people look after it, not one with two profiles" do
    account = Fake.fake_account!()
    for _ <- 1..2, do: Fake.instance_moderator!(Fake.fake_user!(account))
    refute Users.shared_responsibility?()

    Fake.instance_moderator!(Fake.fake_user!())
    assert Users.shared_responsibility?()
  end
end
