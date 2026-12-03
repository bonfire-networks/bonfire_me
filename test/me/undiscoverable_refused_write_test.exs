defmodule Bonfire.Me.Users.UndiscoverableRefusedWriteTest do
  @moduledoc """
  A settings write that `Settings` refuses (a declared key with a value its type refuses) changes nothing, not even the side effects of the write hooks: turning "undiscoverable" on swaps the user's ACLs before the write is stored, so a refused write must be refused before that hook runs.

  The declaration is planted in the registry's cached data (and the original put back), as `Bonfire.Common.SettingsDeclaredWriteTest` does, since a test can't add a read site to app code.
  """
  use Bonfire.Me.DataCase, async: false
  @moduletag :backend

  alias Bonfire.Me.Users
  alias Bonfire.Common.Settings
  alias Bonfire.Common.ConfigSettingsRegistry
  import Bonfire.Me.Fake

  @mode [:bonfire_common, :refused_write_probe, :mode]

  setup do
    original = ConfigSettingsRegistry.cached_data()

    :persistent_term.put(
      ConfigSettingsRegistry,
      Map.put(original, :declared, %{
        exact: %{@mode => [name: "Probe mode", type: {:enum, ~w(calm busy)}]},
        wildcards: []
      })
    )

    on_exit(fn -> :persistent_term.put(ConfigSettingsRegistry, original) end)
    :ok
  end

  defp listed?(user, viewer_opts),
    do: user.id in Enum.map(Users.list(viewer_opts), & &1.id)

  test "turning undiscoverable on in a refused write leaves the user listed for guests" do
    user = fake_user!()
    assert listed?(user, current_user: nil)

    assert {:error, message} =
             Settings.set(
               %{
                 Users => %{undiscoverable: true},
                 bonfire_common: %{refused_write_probe: %{mode: "loud"}}
               },
               current_user: user
             )

    assert message =~ "Probe mode"
    # the hook's ACL swap didn't run
    assert listed?(user, current_user: nil)
  end
end
