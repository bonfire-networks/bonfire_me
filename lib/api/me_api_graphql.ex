if Application.compile_env(:bonfire_api_graphql, :modularity) != :disabled and
     Code.ensure_loaded?(Absinthe.Schema.Notation) do
  defmodule Bonfire.Me.API.GraphQL do
    @moduledoc "Account/User related API fields/endpoints for GraphQL"
    import Untangle
    use Absinthe.Schema.Notation
    use Absinthe.Relay.Schema.Notation, :modern
    use Bonfire.Common.Utils
    alias Absinthe.Resolution.Helpers

    alias Bonfire.API.GraphQL
    alias Bonfire.Data.Identity.User
    alias Bonfire.Me.Users
    alias Bonfire.Me.Accounts

    import_types(Absinthe.Plug.Types)

    # Relay connection type for paginated user lists (followers / following / requests).
    connection(node_type: :user)

    object :user do
      field(:id, :id)

      field(:profile, :profile) do
        resolve(&resolve_profile/3)
      end

      field(:character, :character) do
        resolve(&resolve_character/3)
      end

      field(:date_created, :datetime) do
        resolve(fn %{id: id}, _, _ ->
          {:ok, Bonfire.Common.DatesTimes.date_from_pointer(id)}
        end)
      end

      # field(:is_instance_admin, :boolean) do
      #   resolve(fn user, _, _ -> {:ok, Bonfire.Me.Accounts.is_admin?(user)} end)
      # end

      field :posts, list_of(:post) do
        # TODO
        arg(:paginate, :paginate)

        resolve(Absinthe.Resolution.Helpers.dataloader(Needle.Pointer))
        # resolve(&Bonfire.Common.Needles.maybe_resolve(:posts, &1, &2, &2))
      end

      field :user_activities, list_of(:activity) do
        arg(:paginate, :paginate)

        resolve(&user_activities/3)
      end

      field :boost_activities, list_of(:activity) do
        # TODO
        arg(:paginate, :paginate)

        resolve(Absinthe.Resolution.Helpers.dataloader(Needle.Pointer))
      end

      # User stats for Mastodon API compatibility
      field :followers_count, :integer do
        resolve(fn parent, args, info ->
          maybe_apply(Bonfire.Social.Graph.API.GraphQL, :followers_count, [parent, args, info])
        end)
      end

      field :following_count, :integer do
        resolve(fn parent, args, info ->
          maybe_apply(Bonfire.Social.Graph.API.GraphQL, :following_count, [parent, args, info])
        end)
      end

      @desc "How many posts the user created"
      field :statuses_count, :integer do
        resolve(fn parent, args, info ->
          maybe_apply(Bonfire.Posts.API.StatusCountsDataloader, :statuses_count, [
            parent,
            args,
            info
          ])
        end)
      end

      @desc "When the user last posted, nil if never (the date of their newest post)"
      field :last_post_at, :datetime do
        resolve(fn parent, args, info ->
          maybe_apply(Bonfire.Posts.API.StatusCountsDataloader, :last_post_at, [
            parent,
            args,
            info
          ])
        end)
      end

      @desc "False when the user opted out of discovery (the `undiscoverable` setting), readable by anyone who can see the user, as in Mastodon"
      field :discoverable, :boolean do
        resolve(&resolve_discoverable/3)
      end

      @desc "False when search indexing is switched off for the user (the Search indexer's `modularity` setting), as Mastodon's `indexable`"
      field :indexable, :boolean do
        resolve(&resolve_indexable/3)
      end

      field :relationship, :relationship do
        arg(:with, non_null(:id))

        resolve(fn parent, args, info ->
          maybe_apply(Bonfire.Social.Graph.API.GraphQL, :relationship, [parent, args, info])
        end)
      end

      field :groups, :categories_page do
        arg(:type, :string)
        arg(:limit, :integer)
        arg(:after, :string)

        resolve(fn parent, args, info ->
          maybe_apply(Bonfire.Classify.GraphQL.CategoryResolver, :user_groups, [
            parent,
            args,
            info
          ])
        end)
      end

      connection field :followers, node_type: :user do
        resolve(fn parent, args, info ->
          maybe_apply(Bonfire.Social.Graph.API.GraphQL, :followers, [parent, args, info])
        end)
      end

      connection field :following, node_type: :user do
        resolve(fn parent, args, info ->
          maybe_apply(Bonfire.Social.Graph.API.GraphQL, :following, [parent, args, info])
        end)
      end
    end

    object :me do
      # field(:current_account, :json)
      field(:user, :user) do
        resolve(fn
          %Bonfire.Data.Identity.User{} = user, _, _ ->
            {:ok, user}

          other, _, _ ->
            e =
              l(
                "No user profile found, you may need to first authenticate with a username instead of an email address, or select a user profile to indicate which one to use."
              )

            error(other, e <> " NOTE: You can use the selectUser API mutation.")
            raise e
        end)
      end

      field(:account_id, :id) do
        resolve(&account_id/3)
      end

      @desc "For each id: up to 10 people the current user follows who follow that account (Mastodon's familiar followers)"
      field :familiar_followers, list_of(:familiar_followers) do
        arg(:ids, non_null(list_of(non_null(:id))))

        resolve(fn parent, args, info ->
          maybe_apply(Bonfire.Social.Graph.API.GraphQL, :familiar_followers, [parent, args, info])
        end)
      end

      @desc "Profiles the instance suggests following (the curated circle), without the current user and the profiles they already follow"
      field :suggestions, list_of(:any_character) do
        arg(:limit, :integer)
        resolve(&suggestions/3)
      end

      @desc "Follow requests waiting for the current user, for Mastodon's `source.follow_requests_count`"
      field :follow_requests_count, :integer do
        resolve(fn parent, args, info ->
          maybe_apply(Bonfire.Social.Graph.API.GraphQL, :follow_requests_count, [
            parent,
            args,
            info
          ])
        end)
      end

      field(:users, list_of(:user)) do
        resolve(&account_users/3)
      end

      connection field :my_feed, node_type: :activity do
        # field :my_feed, list_of(:activity) do
        # resolve(&Bonfire.Social.API.GraphQL.my_feed/3)
        resolve(fn _parent, args, info ->
          maybe_apply(Bonfire.Social.API.GraphQL, :feed, [:activities, :my, args, info])
        end)
      end

      connection field :notifications, node_type: :activity do
        arg(:filter, :feed_filters)

        # field :user_notifications, list_of(:activity) do
        # resolve(&Bonfire.Social.API.GraphQL.my_notifications/3)
        resolve(fn _parent, args, info ->
          maybe_apply(Bonfire.Social.API.GraphQL, :feed, [:activities, :notifications, args, info])
        end)
      end

      connection field :flags, node_type: :activity do
        # field :flags_for_moderation, list_of(:activity) do
        # resolve(&Bonfire.Social.API.GraphQL.all_flags/3)
        resolve(fn _parent, args, info ->
          maybe_apply(Bonfire.Social.API.GraphQL, :feed, [:activities, :my_flags, args, info])
        end)
      end

      connection field :follow_requests, node_type: :user do
        resolve(fn parent, args, info ->
          maybe_apply(Bonfire.Social.Graph.API.GraphQL, :follow_requests, [parent, args, info])
        end)
      end

      connection field :follow_requests_outgoing, node_type: :user do
        resolve(fn parent, args, info ->
          maybe_apply(Bonfire.Social.Graph.API.GraphQL, :follow_requests_outgoing, [
            parent,
            args,
            info
          ])
        end)
      end

      field :like_activities, list_of(:activity) do
        # TODO
        arg(:paginate, :paginate)

        resolve(Absinthe.Resolution.Helpers.dataloader(Needle.Pointer))
      end

      field :followers, list_of(:activity) do
        # TODO
        arg(:paginate, :paginate)

        resolve(Absinthe.Resolution.Helpers.dataloader(Needle.Pointer))
      end

      field :followed, list_of(:activity) do
        # TODO
        arg(:paginate, :paginate)

        resolve(Absinthe.Resolution.Helpers.dataloader(Needle.Pointer))
      end
    end

    defp user_activities(%{id: user_id} = user, args, info) do
      outbox_id =
        maybe_apply(Bonfire.Social.Feeds, :feed_id, [:outbox, user]) ||
          maybe_apply(Bonfire.Social.Feeds, :feed_id, [:outbox, user_id])

      feed_name_or_ids =
        case outbox_id do
          id when is_binary(id) -> [id]
          _ -> :user_activities
        end

      feed_args =
        args
        |> relay_args_from_legacy_paginate()
        |> maybe_put_subject_filter(user_id, feed_name_or_ids)

      case maybe_apply(Bonfire.Social.API.GraphQL, :feed, [
             :activities,
             feed_name_or_ids,
             feed_args,
             info
           ]) do
        {:ok, %{edges: edges}} when is_list(edges) ->
          {:ok, edges |> Enum.map(&Map.get(&1, :node)) |> Enum.reject(&is_nil/1)}

        nil ->
          {:ok, []}

        other ->
          other
      end
    end

    defp relay_args_from_legacy_paginate(%{paginate: paginate} = args) when is_map(paginate) do
      args
      |> Map.delete(:paginate)
      |> maybe_put_relay_limit(paginate[:limit])
    end

    defp relay_args_from_legacy_paginate(args), do: args

    defp maybe_put_relay_limit(args, limit) when is_integer(limit) and limit > 0,
      do: Map.put_new(args, :first, limit)

    defp maybe_put_relay_limit(args, _limit), do: args

    defp maybe_put_subject_filter(args, user_id, :user_activities) do
      filter =
        args
        |> Map.get(:filter, %{})
        |> Map.put_new(:subjects, [user_id])

      Map.put(args, :filter, filter)
    end

    defp maybe_put_subject_filter(args, _user_id, _feed_ids), do: args

    object :profile do
      field(:name, :string)
      field(:summary, :string)
      field(:website, :string)
      field(:location, :string)

      field(:icon, :string) do
        resolve(&icon/3)
      end

      field(:image, :string) do
        resolve(&image/3)
      end
    end

    input_object :profile_input do
      field(:name, :string)
      field(:summary, :string)
      field(:website, :string)
      field(:location, :string)
    end

    input_object :images_upload do
      field(:icon, :upload)
      field(:image, :upload)
    end

    object :peered do
      field(:id, :id)
      field(:canonical_uri, :string)
      field(:peer_id, :id)
    end

    object :created do
      field(:id, :id)
      field(:creator_id, :id)

      field :creator, :any_character do
        resolve(Absinthe.Resolution.Helpers.dataloader(Needle.Pointer, :creator))
      end
    end

    object :character do
      field(:username, :string)

      field(:peered, :peered) do
        resolve(Absinthe.Resolution.Helpers.dataloader(Needle.Pointer))
      end

      field(:canonical_uri, :string) do
        # Batch-load `:peered` via Dataloader (only when the parent query didn't already
        # bring it) so locality can be classified without an on-demand (raising) preload.
        resolve(fn
          # struct match: Dataloader assoc-loading needs an Ecto schema; plain
          # maps fall through to the direct call below
          %{__struct__: _, peered: %Ecto.Association.NotLoaded{}} = character, args, resolution ->
            Absinthe.Resolution.Helpers.dataloader(
              Needle.Pointer,
              :peered,
              callback: fn peered, character, _args ->
                character_canonical_uri(Map.put(character, :peered, peered))
              end
            ).(character, args, resolution)

          character, _args, _resolution ->
            character_canonical_uri(character)
        end)
      end
    end

    input_object :character_input do
      field(:username, :string)
    end

    input_object :character_filters do
      field(:id, :id)
      field(:username, :string)
      field(:autocomplete, :string)
    end

    object :me_queries do
      @desc "Get or lookup a user"
      field :user, :user do
        meta(public: true)
        arg(:filter, :character_filters)

        resolve(&get_user/3)
      end

      @desc "List or lookup users"
      field :users, list_of(:user) do
        meta(public: true)
        # TODO: lookup by filters
        # arg(:filter, :character_filters)

        resolve(&list_users/3)
      end

      @desc "Users or groups by id, in the order given, that the current user may see"
      field :characters, list_of(:any_character) do
        arg(:ids, non_null(list_of(non_null(:id))))
        resolve(&list_characters/3)
      end

      @desc "Search users by username or name (`Bonfire.Me.Users.search/2`), for Mastodon's account search"
      field :search_accounts, list_of(:user) do
        arg(:query, non_null(:string))
        arg(:limit, :integer)
        resolve(&search_accounts/3)
      end

      @desc "Get information about and for the current account and/or user"
      field :me, :me do
        resolve(&get_me/3)
      end
    end

    # input_object :an_input do
    #     arg(:email_or_username, non_null(:string))
    #     arg(:password, non_null(:string))
    # end

    object :me_mutations do
      @desc "Register a new account. Returns the created `account_id`"
      field :signup, :string do
        meta(public: true, rate_limit: :forms)
        arg(:email, non_null(:string))
        arg(:password, non_null(:string))

        arg(:invite_code, :string)

        resolve(&signup/2)
      end

      @desc "Request a new user identity for the authenticated account"
      field :create_user, :me do
        arg(:profile, non_null(:profile_input))
        arg(:character, non_null(:character_input))
        arg(:images, :images_upload)

        resolve(&create_user/2)
      end

      @desc "Request a new confirmation email"
      field :request_confirm_email, :string do
        meta(public: true, rate_limit: :forms)
        arg(:email, non_null(:string))

        resolve(&request_confirm_email/2)
      end

      @desc "Confirm email address using a token generated upon `signup` or with `request_confirm_email` and emailed to the user."
      field :confirm_email, :me do
        meta(public: true, rate_limit: :forms)
        arg(:token, non_null(:string))

        resolve(&confirm_email/2)
        # FIXME: this should auto-login
        middleware(&Bonfire.API.GraphQL.Auth.set_context_from_resolution/2)
      end

      @desc "Request an email to be sent to reset a forgotten password"
      field :request_reset_password, :string do
        meta(public: true)
        arg(:email, non_null(:string))

        resolve(&request_forgot_password/2)
      end

      @desc "Change account password"
      field :change_password, :me do
        arg(:old_password, non_null(:string))
        arg(:password, non_null(:string))
        arg(:password_confirmation, non_null(:string))

        resolve(&change_password/2)
      end

      @desc "Edit user profile"
      field :update_user, :me do
        arg(:profile, :profile_input)
        # arg(:character, non_null(:character_input))
        arg(:images, :images_upload)

        resolve(&update_user/2)
      end

      @desc "Share the current user identity with a team member. This will give them full access to the currently authenticated user identity. Warning: anyone you add will have full access over this user identity, meaning they can post as this user, read private messages, etc."
      field :add_team_member, :string do
        @desc "Who to add (by their username; they need to be an existing user on this instance)"
        arg(:username, non_null(:string))

        @desc "What to call this team (eg. Organisation, Team, etc)"
        arg(:label, non_null(:string))

        resolve(&add_team_member/2)
      end

      @desc "Remove a team member's access to the current shared user identity. Only an account already linked to the shared user may do this."
      field :remove_team_member, :string do
        @desc "Who to remove (by their username or ID on this instance)"
        arg(:username, non_null(:string))

        resolve(&remove_team_member/2)
      end
    end

    defp character_canonical_uri(character) do
      {:ok, Bonfire.Common.URIs.canonical_url(character, preload_if_needed: false)}
    end

    defp list_users(_, _filters, info) do
      # TODO: pagination
      # Bonfire.Me.Users.list_paginated(
      #    current_user: current_user,
      #    paginate: paginate
      #  )
      # TODO: check if viewing directory is allowed
      {:ok, Bonfire.Me.Users.list(current_user: GraphQL.current_user(info))}
    end

    # a local username, or `user@domain`, fetched over webfinger when remote (`Users.by_acct/1`)
    defp get_user(_parent, %{filter: %{username: username}}, _info) do
      Users.by_acct(username)
    end

    defp get_user(_parent, %{filter: %{id: id}}, _info) do
      Users.by_id(id)
    end

    defp get_user(%User{} = parent, _args, _info) do
      {:ok, parent}
    end

    defp get_user(_parent, _args, info) do
      {:ok, GraphQL.current_user(info)}
    end

    defp list_characters(_parent, %{ids: ids}, info),
      do: {:ok, characters_by_ids(ids, GraphQL.current_user(info))}

    @doc "The characters with these ids that `current_user` may see, in the order given, as the `:any_character` union types them. Used by `characters(ids:)` and a conversation's participants."
    def characters_by_ids(ids, current_user) do
      by_id =
        ids
        |> Bonfire.Common.Needles.list!(current_user: current_user)
        # only what the `:any_character` union can type: anything else has no type there
        |> Enum.filter(&Bonfire.API.MastoCompat.Accounts.account?/1)
        |> Bonfire.Common.Repo.maybe_preload([:character, :profile])
        |> Map.new(&{Bonfire.Common.Types.uid(&1), &1})

      ids |> Enum.map(&Map.get(by_id, &1)) |> Enum.reject(&is_nil/1)
    end

    # the user's own settings: preloaded when the caller had them, else batched by the `:settings` source
    defp resolve_discoverable(
           %{settings: %Bonfire.Data.Identity.Settings{}} = user,
           _args,
           _info
         ),
         do: {:ok, discoverable?(user)}

    defp resolve_discoverable(user, _args, %{context: %{loader: loader}}) do
      case Bonfire.Common.Types.uid(user) do
        nil ->
          {:ok, true}

        id ->
          loader
          |> Dataloader.load(:settings, :settings, id)
          |> Helpers.on_load(fn loader ->
            settings = Dataloader.get(loader, :settings, :settings, id)

            {:ok,
             discoverable?(
               Map.put(user, :settings, settings || %Bonfire.Data.Identity.Settings{})
             )}
          end)
      end
    end

    # the same `:settings` batch as `resolve_discoverable/3`, so selecting both costs one query
    defp resolve_indexable(%{settings: %Bonfire.Data.Identity.Settings{}} = user, _args, _info),
      do: {:ok, indexable?(user)}

    defp resolve_indexable(user, _args, %{context: %{loader: loader}}) do
      case Bonfire.Common.Types.uid(user) do
        nil ->
          {:ok, true}

        id ->
          loader
          |> Dataloader.load(:settings, :settings, id)
          |> Helpers.on_load(fn loader ->
            settings = Dataloader.get(loader, :settings, :settings, id)

            {:ok,
             indexable?(Map.put(user, :settings, settings || %Bonfire.Data.Identity.Settings{}))}
          end)
      end
    end

    defp indexable?(user),
      do: Bonfire.Common.Extend.module_enabled?(Bonfire.Search.Indexer, user)

    # the same read as `Users.search_index_for/1`, on a user whose settings are loaded
    defp discoverable?(user),
      do:
        Bonfire.Common.Settings.get([Bonfire.Me.Users, :undiscoverable], nil, current_user: user) !=
          true

    defp search_accounts(_parent, %{query: query} = args, info) do
      users =
        case Users.search(query,
               # a public query: at most 80, Mastodon's maximum for a list of accounts
               limit: min(args[:limit] || 10, 80),
               current_user: GraphQL.current_user(info)
             ) do
          users when is_list(users) ->
            users

          %{edges: edges} when is_list(edges) ->
            edges |> Enum.map(&e(&1, :edge, nil)) |> Enum.reject(&is_nil/1)

          _ ->
            []
        end

      {:ok, Bonfire.Common.Repo.maybe_preload(users, [:profile, :character])}
    end

    # the curated circle is cached for everyone, so the reader and whom they follow are dropped here
    defp suggestions(_me, args, info) do
      current_user = GraphQL.current_user(info)
      user_id = Bonfire.Common.Types.uid(current_user)

      candidates =
        Bonfire.Boundaries.Circles.list_suggested_profiles()
        |> Enum.map(&Bonfire.Common.Needles.follow!(&1, []))
        |> Enum.filter(
          &(Bonfire.API.MastoCompat.Accounts.account?(&1) and
              Bonfire.Common.Types.uid(&1) != user_id)
        )

      followed_ids =
        with true <- not is_nil(current_user),
             follows when not is_nil(follows) <- maybe_module(Bonfire.Social.Graph.Follows) do
          follows.followed_ids(current_user, candidates)
        else
          _ -> []
        end

      {:ok,
       candidates
       |> Enum.reject(&(Bonfire.Common.Types.uid(&1) in followed_ids))
       |> Enum.take(args[:limit] || 40)}
    end

    defp get_me(_parent, _args, info) do
      # dump(info)
      case GraphQL.current_user(info) || GraphQL.current_account(info) do
        nil ->
          # return an error tuple (Absinthe resolvers must not raise) — the
          # collapse_errors middleware turns this into a "log in" GraphQL error
          GraphQL.not_logged_in()

        me ->
          {:ok, me}
      end
    end

    defp account_id(%{accounted: %{account_id: account_id}}, _, _) do
      {:ok, account_id}
    end

    defp account_id(_, _, %{
           context: %{current_account_id: current_account_id} = _context
         })
         when is_binary(current_account_id) do
      {:ok, current_account_id}
    end

    defp account_id(_, _, _context) do
      {:ok, nil}
    end

    def account_users(_, _, info) do
      account = GraphQL.current_account(info)

      if account do
        with users when is_list(users) <-
               Utils.maybe_apply(Users, :by_account, account) do
          {:ok, users}
        end
      else
        {:error, "Not authenticated"}
      end
    end

    defp signup(args, _resolution) do
      params = %{
        email: %{email_address: args[:email]},
        credential: %{password: args[:password]}
      }

      with {:ok, account} <- Accounts.signup(params, invite: args[:invite_code]) do
        {:ok, Map.get(account, :id)}
      end
    end

    defp create_user(args, info) do
      account = GraphQL.current_account(info)
      # || Accounts.get_by_email("test@me.space") # only for testing
      if account do
        with {:ok, user} <- Users.create(args, account),
             {:ok, uploaded} <- maybe_upload(user, args[:images], info) do
          Bonfire.Me.Users.update(user, %{"profile" => uploaded})
        end
      else
        {:error, "Account not authenticated"}
      end
    end

    defp confirm_email(%{token: token} = _args, _info) do
      with {:ok, account} <- Accounts.confirm_email(token) do
        {:ok,
         %{
           current_account: account,
           current_account_id: Map.get(account, :id)
         }}
      end
    end

    defp request_confirm_email(args, _info) do
      with {:ok, status, _} <- Accounts.request_confirm_email(args) do
        {:ok, status}
      end
    end

    defp request_forgot_password(args, _info) do
      with {:ok, status, _} <- Accounts.request_forgot_password(args) do
        {:ok, status}
      end
    end

    defp change_password(args, info) do
      account = GraphQL.current_account(info)

      if account do
        Accounts.change_password(account, Enums.stringify_keys(args, true))
      else
        {:error, "Not authenticated"}
      end
    end

    def update_user(args, info) do
      # || (Users.by_username("test") |> from_ok)
      user = GraphQL.current_user(info)

      if user do
        with {:ok, uploaded} <- maybe_upload(user, args[:images], info) do
          args =
            Map.put(
              args,
              :profile,
              Map.merge(Map.get(args, :profile, %{}), uploaded)
            )

          Bonfire.Me.Users.update(user, args, GraphQL.current_account(info))
        end
      else
        {:error, "Not authenticated"}
      end
    end

    defp add_team_member(%{username: username} = args, info) do
      user = GraphQL.current_user(info)

      if module = maybe_module(Bonfire.Me.SharedUsers, user) do
        if user do
          # the field is a `:string`, so the shared user itself isn't returned
          with {:ok, _shared_user} <-
                 module.add_account(
                   user,
                   username,
                   Enums.stringify_keys(args, true),
                   current_user: user
                 ) do
            {:ok, "ok"}
          end
        else
          {:error, "Not authenticated"}
        end
      else
        {:error, "Feature not available (no SharedUsers module found)"}
      end
    end

    defp remove_team_member(%{username: username}, info) do
      user = GraphQL.current_user(info)

      if module = maybe_module(Bonfire.Me.SharedUsers, user) do
        if user do
          with {:ok, _shared_user} <-
                 module.remove_user(user, username, current_user: user) do
            {:ok, "ok"}
          end
        else
          {:error, "Not authenticated"}
        end
      else
        {:error, "Feature not available (no SharedUsers module found)"}
      end
    end

    # Resolve profile - handles preloaded data or falls back to Dataloader
    defp resolve_profile(%{profile: %Ecto.Association.NotLoaded{}} = parent, _args, %{
           context: %{loader: loader}
         }) do
      loader
      |> Dataloader.load(Needle.Pointer, :profile, parent)
      |> Helpers.on_load(fn loader ->
        {:ok, Dataloader.get(loader, Needle.Pointer, :profile, parent)}
      end)
    end

    defp resolve_profile(%{profile: profile}, _args, _info)
         when not is_struct(profile, Ecto.Association.NotLoaded) do
      {:ok, profile}
    end

    defp resolve_profile(parent, _args, %{context: %{loader: loader}}) do
      loader
      |> Dataloader.load(Needle.Pointer, :profile, parent)
      |> Helpers.on_load(fn loader ->
        {:ok, Dataloader.get(loader, Needle.Pointer, :profile, parent)}
      end)
    end

    defp resolve_profile(%{id: id}, _args, _info) do
      case Bonfire.Me.Users.by_id(id) do
        {:ok, user} -> {:ok, Map.get(user, :profile)}
        _ -> {:ok, nil}
      end
    end

    defp resolve_profile(_, _, _), do: {:ok, nil}

    # Resolve character - handles preloaded data or falls back to Dataloader
    defp resolve_character(%{character: %Ecto.Association.NotLoaded{}} = parent, _args, %{
           context: %{loader: loader}
         }) do
      loader
      |> Dataloader.load(Needle.Pointer, :character, parent)
      |> Helpers.on_load(fn loader ->
        {:ok, Dataloader.get(loader, Needle.Pointer, :character, parent)}
      end)
    end

    defp resolve_character(%{character: character}, _args, _info)
         when not is_struct(character, Ecto.Association.NotLoaded) do
      {:ok, character}
    end

    defp resolve_character(parent, _args, %{context: %{loader: loader}}) do
      loader
      |> Dataloader.load(Needle.Pointer, :character, parent)
      |> Helpers.on_load(fn loader ->
        {:ok, Dataloader.get(loader, Needle.Pointer, :character, parent)}
      end)
    end

    defp resolve_character(%{id: id}, _args, _info) do
      case Bonfire.Me.Users.by_id(id) do
        {:ok, user} -> {:ok, Map.get(user, :character)}
        _ -> {:ok, nil}
      end
    end

    defp resolve_character(_, _, _), do: {:ok, nil}

    def icon(%{icon: icon}, _args, _info)
        when not is_nil(icon) and not is_struct(icon, Ecto.Association.NotLoaded) do
      {:ok, Bonfire.Common.Media.avatar_url(icon) |> URIs.based_url()}
    end

    def icon(parent, _args, %{context: %{loader: loader}}) do
      loader
      |> Dataloader.load(Needle.Pointer, :icon, parent)
      |> Helpers.on_load(fn loader ->
        case Dataloader.get(loader, Needle.Pointer, :icon, parent) do
          nil ->
            # Fallback: generate URL from icon_id when boundary checks filter out Media
            {:ok, Bonfire.Common.Media.avatar_url(parent) |> URIs.based_url()}

          %Ecto.Association.NotLoaded{} ->
            {:ok, Bonfire.Common.Media.avatar_url(parent) |> URIs.based_url()}

          media ->
            {:ok, Bonfire.Common.Media.avatar_url(media) |> URIs.based_url()}
        end
      end)
    end

    def icon(thing, _, _info) do
      {:ok, Bonfire.Common.Media.avatar_url(thing) |> URIs.based_url()}
    end

    def image(%{image: image}, _args, _info)
        when not is_nil(image) and not is_struct(image, Ecto.Association.NotLoaded) do
      {:ok, Bonfire.Common.Media.banner_url(image) |> URIs.based_url()}
    end

    def image(parent, _args, %{context: %{loader: loader}}) do
      loader
      |> Dataloader.load(Needle.Pointer, :image, parent)
      |> Helpers.on_load(fn loader ->
        case Dataloader.get(loader, Needle.Pointer, :image, parent) do
          nil ->
            {:ok, Bonfire.Common.Media.banner_url(parent) |> URIs.based_url()}

          %Ecto.Association.NotLoaded{} ->
            {:ok, Bonfire.Common.Media.banner_url(parent) |> URIs.based_url()}

          media ->
            {:ok, Bonfire.Common.Media.banner_url(media) |> URIs.based_url()}
        end
      end)
    end

    # Fallback for non-GraphQL contexts
    def image(thing, _, _info) do
      {:ok, Bonfire.Common.Media.banner_url(thing) |> URIs.based_url()}
    end

    def maybe_upload(user, changes, info) do
      if module = maybe_module(Bonfire.Files.GraphQL, user) do
        module.upload(user, changes, info)
      else
        error("API upload via GraphQL is not implemented")
        {:ok, %{}}
      end
    end
  end
end
