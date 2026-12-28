defmodule Bonfire.Me.Auth.URIAuthToken do
  @moduledoc """
  Tokens for URLs that feed readers and downloads fetch without a session cookie (Atom, RSS and ICS feeds, Markdown exports): a `?token=` on the URL stands for the user who got it.

  A token is signed through `Bonfire.Me.Auth.BearerToken` with its own salt, for one user and one name (a feed name such as `"my"`, or `"markdown"`), and optionally one scope (the subject or object the URL is about), and records when it was issued. It does not expire, and a password change does not end it (a feed reader cannot sign in again). The user ends tokens with `rotate/2` (one name) or `rotate_all/1` (every name): each stores a "revoked before" time in the user's settings, and a token issued before it is refused.

  Limitations: a token is a bearer credential, so anyone with the URL reads what the user may read from it, until it is rotated. It cannot be ended by itself, only together with the other tokens of its name (every scope of it), and it is not recorded anywhere but in the URLs it was given out in.
  """
  use Bonfire.Common.Utils

  alias Bonfire.Me.Auth.BearerToken
  alias Bonfire.Common.Settings
  alias Bonfire.Me.Users

  # Namespaces this token type: security comes from the endpoint's secret key base, not from this value.
  @salt "bonfire_uri_auth_token_v1"

  @doc """
  Signs a token for this user (or user id) and name (a string or an atom). With a `scope` (eg. the username in a feed's URL, or the id of the object a URL is for), the token only reads as valid for that same scope, so one token cannot be used on another subject's or object's URL; rotating still ends the tokens of every scope of the name together, as nothing is stored per scope. A name that is not about one subject leaves it `nil`.
  """
  def sign(user_or_id, feed, scope \\ nil) do
    BearerToken.sign({uid(user_or_id), feed_name(feed), issued_at(), scope_name(scope)},
      salt: @salt
    )
  end

  @doc """
  Reads the token as signed for this name and scope: `{:ok, user_id, issued_at}`, or `:error` for a token that is forged, for another name or scope (a token with no scope is not valid for a scope, nor the reverse), or not a token. Does not check whether it was rotated, nor load anything: see `load_user/3`.
  """
  def verify(token, feed, scope \\ nil)

  def verify(token, feed, scope) when is_binary(token) do
    feed = feed_name(feed)
    scope = scope_name(scope)

    case BearerToken.verify(token, salt: @salt) do
      {:ok, {user_id, ^feed, issued_at, ^scope}}
      when is_binary(user_id) and is_integer(issued_at) ->
        {:ok, user_id, issued_at}

      _ ->
        :error
    end
  end

  def verify(_, _, _), do: :error

  @doc """
  The user a token stands for, or `nil` when it is not valid for this name and scope or was rotated. Loads the user as `Users.get_current/1` does for a session (one query), and reads the "revoked before" times from the settings that load brings, so checking them adds none. Does not check the account's sessions, so a password change leaves the token valid.
  """
  def load_user(token, feed, scope \\ nil) do
    with {:ok, user_id, issued_at} <- verify(token, feed, scope),
         %{} = user <- Users.get_current(user_id),
         false <- revoked?(user, feed, issued_at) do
      user
    else
      _ -> nil
    end
  end

  @doc "Whether a token for this name, issued at `issued_at`, was ended by `rotate/2` or `rotate_all/1`. Reads the user's loaded settings: no query."
  def revoked?(user, feed, issued_at) do
    revoked_before =
      [
        Settings.get([:bonfire_me, :uri_auth_tokens, :all_revoked_before], nil,
          current_user: user
        ),
        Settings.get([:bonfire_me, :uri_auth_tokens, :revoked_before], %{}, current_user: user)
        |> revoked_before_for(feed_name(feed))
      ]
      |> Enum.filter(&is_integer/1)
      |> Enum.max(fn -> nil end)

    is_integer(revoked_before) and issued_at <= revoked_before
  end

  @doc "Ends every token issued so far for this user and name, whatever its scope: `{:ok, revoked_before}` (the time, in microseconds). A token signed after this works."
  def rotate(user, feed) do
    feed = feed_name(feed)
    now = issued_at()

    # by ID, so read from the database: this whole map is stored again, so one from an older copy of the user would undo another feed's reset
    revoked =
      Settings.get([:bonfire_me, :uri_auth_tokens, :revoked_before], %{},
        current_user_id: Bonfire.Common.Types.uid(user),
        one_scope_only: true,
        preload: true
      )
      |> Map.new(fn {k, v} -> {to_string(k), v} end)
      |> Map.put(feed, now)

    with {:ok, _} <-
           Settings.put([:bonfire_me, :uri_auth_tokens, :revoked_before], revoked,
             current_user: user,
             scope: :user,
             replace: true
           ) do
      {:ok, now}
    end
  end

  @doc "Ends every token issued so far for this user, for every name: `{:ok, revoked_before}`. A token signed after this works."
  def rotate_all(user) do
    now = issued_at()

    with {:ok, _} <-
           Settings.put([:bonfire_me, :uri_auth_tokens, :all_revoked_before], now,
             current_user: user,
             scope: :user
           ) do
      {:ok, now}
    end
  end

  # the stored map's keys may come back as strings or atoms
  defp revoked_before_for(revoked, feed) when is_map(revoked),
    do: Enum.find_value(revoked, fn {k, v} -> if to_string(k) == feed, do: v end)

  defp revoked_before_for(_, _), do: nil

  # microseconds, so a token signed right after a rotation is later than it
  defp issued_at, do: System.system_time(:microsecond)

  defp feed_name(feed), do: to_string(feed)

  defp scope_name(nil), do: nil
  defp scope_name(scope), do: to_string(scope)
end
