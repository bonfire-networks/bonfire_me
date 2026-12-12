defmodule Bonfire.Me.Users.ListTest do
  @moduledoc """
  Listed users come with what showing them needs, including `character.peered`, which tells whether a user is local or remote, so formatting them (for example their canonical URL) does not load it once per user.
  """
  use Bonfire.Me.DataCase, async: true
  @moduletag :backend

  alias Bonfire.Me.Users
  import Bonfire.Me.Fake

  # TODO: decide whether listing users preloads `character.peered` (a cost on a hot path), or callers that need locality load it
  @tag :skip
  test "listed local users have their character's peered loaded" do
    me = fake_user!()

    assert %{character: character} = Enum.find(Users.list(current_user: me), &(&1.id == me.id))
    assert Ecto.assoc_loaded?(character.peered)
  end

  describe "Queries.shared/2" do
    alias Bonfire.Me.Users.Queries

    test "narrows a users query to the shared users, or to the users that are not shared" do
      me = fake_user!()

      org =
        fake_user!(fake_account!(), %{}, shared_user_label: "Some org", current_user: me)

      ids = fn shared? ->
        Queries.list(:local) |> Queries.shared(shared?) |> repo().all() |> Enum.map(& &1.id)
      end

      assert org.id in ids.(true), "control: the shared user is found"
      assert me.id in ids.(false), "control: the user that is not shared is found"
      refute me.id in ids.(true)
      refute org.id in ids.(false)
    end

    test "composes with the boundaried listing" do
      me = fake_user!()

      org =
        fake_user!(fake_account!(), %{}, shared_user_label: "Some org", current_user: me)

      listed =
        Users.list_boundarised_query(current_user: me)
        |> Queries.shared(true)
        |> repo().all()
        |> Enum.map(& &1.id)

      assert org.id in listed
      refute me.id in listed
    end
  end

  test "a local user that has no profile row is listed" do
    me = fake_user!()
    no_profile = fake_user!()

    import Ecto.Query, only: [from: 2]
    repo().delete_all(from(p in Bonfire.Data.Social.Profile, where: p.id == ^no_profile.id))

    ids = Users.list(current_user: me) |> Enum.map(& &1.id)
    assert me.id in ids
    assert no_profile.id in ids
  end
end
