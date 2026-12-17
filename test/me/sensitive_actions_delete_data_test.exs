defmodule Bonfire.Me.SensitiveActionsDeleteDataTest do
  @moduledoc "Deleting a selection of one's own data through the sudo action: only for a profile of the signed-in account, and only the data its filters select."
  use Bonfire.Me.DataCase, async: false
  use Oban.Testing, repo: Bonfire.Common.Repo

  @moduletag :backend
  import Bonfire.Me.Fake

  alias Bonfire.Me.SensitiveActions.DeleteData
  alias Bonfire.Social.BulkDeleteWorker

  setup do
    account = fake_account!()
    {:ok, account: account, me: fake_user!(account)}
  end

  test "queues a bulk delete for a profile of the account, with the filters and the federate choice",
       %{account: account, me: me} do
    target =
      DeleteData.target(me, %{object_types: [:Event], time_limit_before: 30}, federate: false)

    assert {:ok, _job} = DeleteData.execute(%{account: account, target_id: target})

    assert [job] = all_enqueued(worker: BulkDeleteWorker)
    assert job.args["user_id"] == me.id
    assert job.args["federate"] == false
    assert job.args["filters"]["object_types"] == ["Event"]
    assert job.args["filters"]["time_limit_before"] == 30
  end

  test "federates by default", %{account: account, me: me} do
    assert {:ok, _} =
             DeleteData.execute(%{account: account, target_id: DeleteData.target(me, %{})})

    assert [%{args: %{"federate" => true}}] = all_enqueued(worker: BulkDeleteWorker)
  end

  test "refuses a profile of another account, and queues nothing", %{account: account} do
    other = fake_user!(fake_account!())

    assert {:error, _} =
             DeleteData.execute(%{account: account, target_id: DeleteData.target(other, %{})})

    assert [] = all_enqueued(worker: BulkDeleteWorker)
  end

  test "refuses filters that cannot select anything to delete, and queues nothing", %{
    account: account,
    me: me
  } do
    target = DeleteData.target(me, %{activity_types: [:like]})

    assert {:error, _} = DeleteData.execute(%{account: account, target_id: target})
    assert [] = all_enqueued(worker: BulkDeleteWorker)
  end

  test "refuses a target that is missing or made up", %{account: account} do
    for target <- [nil, "", "not-a-target", Base.url_encode64("[1]", padding: false)] do
      assert {:error, _} = DeleteData.execute(%{account: account, target_id: target})
    end

    assert [] = all_enqueued(worker: BulkDeleteWorker)
  end

  # the target is "<payload>~<token>"; these rebuild one the way `DeleteData.target/3` does, to forge or age it
  defp split(target), do: String.split(target, "~", parts: 2)

  defp payload(user_id, filters),
    do:
      Jason.encode!(%{"user_id" => user_id, "filters" => filters, "federate" => true})
      |> Base.url_encode64(padding: false)

  # the salt and tuple are URIAuthToken's own: this is how its token reads when issued at another time
  defp token_issued_at(user_id, scope, issued_at),
    do:
      Bonfire.Me.Auth.BearerToken.sign({user_id, "delete_data", issued_at, scope},
        salt: "bonfire_uri_auth_token_v1"
      )

  test "refuses a target whose filters were edited after signing, and queues nothing", %{
    account: account,
    me: me
  } do
    [_payload, token] = split(DeleteData.target(me, %{object_types: [:Event]}))
    edited = payload(me.id, %{"object_types" => ["post"]})

    assert {:error, _} =
             DeleteData.execute(%{account: account, target_id: edited <> "~" <> token})

    assert [] = all_enqueued(worker: BulkDeleteWorker)
  end

  test "refuses a target without a token, and queues nothing", %{account: account, me: me} do
    [payload, _token] = split(DeleteData.target(me, %{}))

    for target <- [payload, payload <> "~", payload <> "~forged"] do
      assert {:error, _} = DeleteData.execute(%{account: account, target_id: target})
    end

    assert [] = all_enqueued(worker: BulkDeleteWorker)
  end

  test "refuses a token signed for another user, and queues nothing", %{account: account, me: me} do
    # a second profile of the same account, so only the signature tells them apart
    other = fake_user!(account)
    [payload, _token] = split(DeleteData.target(me, %{}))
    [_, other_token] = split(DeleteData.target(other, %{}))
    foreign = token_issued_at(other.id, payload, System.system_time(:microsecond))

    assert {:error, _} =
             DeleteData.execute(%{account: account, target_id: payload <> "~" <> other_token})

    assert {:error, _} =
             DeleteData.execute(%{account: account, target_id: payload <> "~" <> foreign})

    assert [] = all_enqueued(worker: BulkDeleteWorker)
  end

  test "refuses a token older than an hour, but takes one just under it", %{
    account: account,
    me: me
  } do
    [payload, _token] = split(DeleteData.target(me, %{}))
    now = System.system_time(:microsecond)
    hour = :timer.hours(1) * 1000

    stale = token_issued_at(me.id, payload, now - hour - 60_000_000)

    assert {:error, _} =
             DeleteData.execute(%{account: account, target_id: payload <> "~" <> stale})

    assert [] = all_enqueued(worker: BulkDeleteWorker)

    fresh = token_issued_at(me.id, payload, now - hour + 60_000_000)
    assert {:ok, _} = DeleteData.execute(%{account: account, target_id: payload <> "~" <> fresh})
    assert [_] = all_enqueued(worker: BulkDeleteWorker)
  end

  test "refuses a token that was rotated, and queues nothing", %{account: account, me: me} do
    target = DeleteData.target(me, %{})
    assert {:ok, _} = Bonfire.Me.Auth.URIAuthToken.rotate_all(me)

    assert {:error, _} = DeleteData.execute(%{account: account, target_id: target})
    assert [] = all_enqueued(worker: BulkDeleteWorker)
  end

  test "describes how many items and which filters, from the signed target", %{
    account: account,
    me: me
  } do
    assert {:ok, _} =
             Bonfire.Posts.publish(
               current_user: me,
               post_attrs: %{post_content: %{html_body: "one"}},
               boundary: "public"
             )

    target = DeleteData.target(me, %{object_types: [:post]})

    assert %{description: description} =
             DeleteData.describe(%{account: account, target_id: target})

    assert description =~ "1 item will be deleted"
    assert description =~ "post"

    [_payload, token] = split(target)
    forged = payload(me.id, %{"object_types" => ["event"]}) <> "~" <> token

    assert %{description: "There is nothing selected to delete."} =
             DeleteData.describe(%{account: account, target_id: forged})
  end

  defp admin!(account) do
    {:ok, admin} =
      Bonfire.Me.Users.make_admin(fake_user!(account), skip_boundary_check: true)

    admin
  end

  describe "scope" do
    test "an own target queues an own bulk delete, by default and when asked", %{
      account: account,
      me: me
    } do
      for target <- [DeleteData.target(me, %{}), DeleteData.target(me, %{}, scope: :own)] do
        assert {:ok, _} = DeleteData.execute(%{account: account, target_id: target})
      end

      assert [%{args: %{"scope" => "own"}}, %{args: %{"scope" => "own"}}] =
               all_enqueued(worker: BulkDeleteWorker)
    end

    test "a remote target round-trips: an admin queues a remote bulk delete", %{account: account} do
      admin = admin!(account)
      target = DeleteData.target(admin, %{object_types: [:post]}, scope: :remote)

      assert {:ok, _} = DeleteData.execute(%{account: account, target_id: target})

      assert [job] = all_enqueued(worker: BulkDeleteWorker)
      assert job.args["scope"] == "remote"
      assert job.args["user_id"] == admin.id
    end

    test "a keep rule switched off survives the signed target into the job", %{account: account} do
      admin = admin!(account)

      target =
        DeleteData.target(admin, %{exclude_interacted: [], exclude_threads: [], object_types: []},
          scope: :remote
        )

      assert {:ok, _} = DeleteData.execute(%{account: account, target_id: target})

      assert [job] = all_enqueued(worker: BulkDeleteWorker)
      assert job.args["filters"]["exclude_interacted"] == []
      assert job.args["filters"]["exclude_threads"] == []
      # other empty lists are still dropped
      refute Map.has_key?(job.args["filters"], "object_types")
    end

    test "a remote target is described in its own words, not as keeping your profile", %{
      account: account
    } do
      admin = admin!(account)
      target = DeleteData.target(admin, %{}, scope: :remote)

      assert %{description: description} =
               DeleteData.describe(%{account: account, target_id: target})

      assert description =~ "copies of other instances' posts"
      refute description =~ "keeps your profile"
    end

    test "refuses a scope that is neither own nor remote, and queues nothing", %{
      account: account,
      me: me
    } do
      assert_raise ArgumentError, fn -> DeleteData.target(me, %{}, scope: :everything) end

      # a payload signed with another scope (not made by `target/3`) is refused too
      payload =
        Jason.encode!(%{
          "user_id" => me.id,
          "filters" => %{},
          "federate" => true,
          "scope" => "all"
        })
        |> Base.url_encode64(padding: false)

      token = token_issued_at(me.id, payload, System.system_time(:microsecond))

      assert {:error, _} =
               DeleteData.execute(%{account: account, target_id: payload <> "~" <> token})

      assert [] = all_enqueued(worker: BulkDeleteWorker)
    end

    test "refuses a target whose scope was changed after signing, and queues nothing", %{
      account: account,
      me: me
    } do
      [_payload, token] = split(DeleteData.target(me, %{}))

      tampered =
        Jason.encode!(%{
          "user_id" => me.id,
          "filters" => %{},
          "federate" => true,
          "scope" => "remote"
        })
        |> Base.url_encode64(padding: false)

      assert {:error, _} =
               DeleteData.execute(%{account: account, target_id: tampered <> "~" <> token})

      assert [] = all_enqueued(worker: BulkDeleteWorker)
    end

    test "a target made before there was a scope is an own one", %{account: account, me: me} do
      old_payload = payload(me.id, %{"object_types" => ["Event"]})
      token = token_issued_at(me.id, old_payload, System.system_time(:microsecond))

      assert {:ok, _} =
               DeleteData.execute(%{account: account, target_id: old_payload <> "~" <> token})

      assert [%{args: %{"scope" => "own"}}] = all_enqueued(worker: BulkDeleteWorker)
    end

    test "someone who may not prune is refused a remote target at enqueue, and nothing is queued",
         %{account: account, me: me} do
      assert {:error, _} =
               DeleteData.execute(%{
                 account: account,
                 target_id: DeleteData.target(me, %{}, scope: :remote)
               })

      assert [] = all_enqueued(worker: BulkDeleteWorker)
    end
  end

  test "describes what it does, and that nothing is selected for a made-up target", %{me: me} do
    assert %{description: description} =
             DeleteData.describe(%{target_id: DeleteData.target(me, %{})})

    assert description =~ "keeps your profile"

    assert %{description: "There is nothing selected to delete."} =
             DeleteData.describe(%{target_id: "nope"})
  end
end
