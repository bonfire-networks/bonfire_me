if Application.compile_env(:bonfire_api_graphql, :modularity) != :disabled do
  defmodule Bonfire.Me.API.GraphQL.TeamMemberTest do
    use Bonfire.Me.DataCase, async: false

    import Bonfire.Me.Fake

    alias Bonfire.API.GraphQL.Schema
    alias Bonfire.Me.SharedUsers

    @moduletag :graphql

    @mutation ~S|mutation($username: String!, $label: String!) {
      addTeamMember(username: $username, label: $label)
    }|

    setup do
      account = fake_account!()
      me = fake_user!(account)
      other_account = fake_account!()
      other = fake_user!(other_account)

      {:ok, me: me, account: account, other: other, other_account: other_account}
    end

    defp run_mutation(current_user, username) do
      context =
        if current_user, do: %{current_user: current_user}, else: %{}

      Absinthe.run(@mutation, Schema,
        variables: %{"username" => username, "label" => "Team"},
        context: Schema.context(context)
      )
    end

    test "a signed-in user shares their identity with another local user's account", %{
      me: me,
      account: account,
      other: other,
      other_account: other_account
    } do
      assert {:ok, result} = run_mutation(me, other.character.username)

      refute result[:errors]
      assert get_in(result, [:data, "addTeamMember"]) == "ok"

      account_ids = me |> SharedUsers.list_accounts() |> Enum.map(& &1.id)
      assert other_account.id in account_ids
      assert account.id in account_ids
    end

    test "a team member can be removed again", %{
      me: me,
      account: account,
      other: other,
      other_account: other_account
    } do
      assert {:ok, %{data: %{"addTeamMember" => "ok"}}} =
               run_mutation(me, other.character.username)

      assert {:ok, result} =
               Absinthe.run(
                 ~S|mutation($username: String!) { removeTeamMember(username: $username) }|,
                 Schema,
                 variables: %{"username" => other.character.username},
                 context: Schema.context(%{current_user: me})
               )

      refute result[:errors]
      assert get_in(result, [:data, "removeTeamMember"]) == "ok"

      account_ids = me |> SharedUsers.list_accounts() |> Enum.map(& &1.id)
      refute other_account.id in account_ids
      assert account.id in account_ids
    end

    test "signed out, it returns an error and shares nothing", %{me: me, other: other} do
      assert {:ok, result} = run_mutation(nil, other.character.username)

      assert result[:errors]
      assert SharedUsers.list_accounts(me) == []
    end

    test "an unknown username returns an error and does not turn the caller into a shared user",
         %{me: me} do
      assert {:ok, result} = run_mutation(me, "no_such_user_anywhere")

      assert result[:errors]

      me = repo().maybe_preload(me, :shared_user, force: true)
      assert is_nil(me.shared_user)
      assert SharedUsers.list_accounts(me) == []
    end
  end
end
