defmodule Bonfire.Me.Repo.Migrations.ProfileImagesWeak do
  @moduledoc false
  use Ecto.Migration

  import Needle.Migration

  # Deleting a profile's avatar or banner media empties `icon_id`/`image_id`. Before, the foreign keys cascaded and deleted the whole profile row.
  def up do
    for field <- [:icon_id, :image_id] do
      drop_if_exists(
        constraint("bonfire_data_social_profile", "bonfire_data_social_profile_#{field}_fkey")
      )

      alter table("bonfire_data_social_profile") do
        modify(field, weak_pointer(Bonfire.Files.Media))
      end
    end
  end

  def down, do: nil
end
