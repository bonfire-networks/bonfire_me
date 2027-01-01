defmodule Bonfire.Me.Accounts do
  @moduledoc """
  An account represents a private identity within the system, and can have many User identities (see `Bonfire.Me.Accounts`). An account usually has an `Bonfire.Data.Identity.Email` and a `Bonfire.Data.Identity.Credential` user for login.
  """

  use Arrows
  use Bonfire.Common.Utils
  import Bonfire.Me.Integration
  import Untangle

  alias Bonfire.Data.Identity.Account
  alias Bonfire.Data.Identity.Credential
  alias Bonfire.Data.Identity.Email
  alias Bonfire.Data.Identity.User

  use Bonfire.Common.Config
  alias Bonfire.Me.Mails

  alias Bonfire.Me.Accounts.ConfirmEmailFields
  alias Bonfire.Me.Accounts.ForgotPasswordFields
  alias Bonfire.Me.Accounts.ChangePasswordFields
  alias Bonfire.Me.Accounts.ChangeEmailFields
  alias Bonfire.Me.Accounts.LoginFields
  alias Bonfire.Me.Accounts.Queries

  alias Bonfire.Me.Users
  alias Ecto.Changeset
  alias Needle.Changesets

  Settings.declare_settings_category(:registration,
    name: l("Registration & members"),
    description: l("Who can sign up, and what others can see about this instance's members."),
    parent: :members_section,
    order: 1
  )

  @doc """
  Returns the current account by its ID or nil if the ID is nil.

  ## Examples

      iex> get_current(nil)
      nil

      > get_current("some_id")
      %Account{id: "some_id"}

  """
  def get_current(nil), do: nil
  # |> debug
  def get_current(id) when is_binary(id), do: repo().maybe_one(Queries.current(id))

  @doc """
  Fetches the current account by its ID, returns `{:error, :not_found}` if the ID is nil.

  ## Examples

      iex> fetch_current(nil)
      {:error, :not_found}

      > fetch_current("some_id")
      {:ok, %Account{id: "some_id"}}

  """
  def fetch_current(nil), do: {:error, :not_found}

  def fetch_current(id) when is_binary(id),
    do: repo().single(Queries.current(id))

  @doc """
  Returns the account by its email.

  ## Examples

      > get_by_email("test@example.com")
      %Account{email: "test@example.com"}

  """
  def get_by_email(email) when is_binary(email),
    do: repo().one(Queries.by_email(email))

  @doc """
  Returns the account associated with a given username, or nil if not found.
  """
  def get_by_username(username) when is_binary(username),
    do: repo().maybe_one(Queries.login_by_username(username))

  @doc "Preloads a user's (or list of users') `accounted: :account` association. Account preloading lives in `Accounts`; user-resolution lives in `Users`."
  def preload_account(user_or_users), do: repo().maybe_preload(user_or_users, accounted: :account)

  @doc """
  Resolves a user id or a (`@`-optional) local username to `{account, user}`, or `nil` — the account being the owning account of that specific persona. Local only (remote/email rejected). User-resolution is delegated to `Bonfire.Me.Users.local_by_id_or_username/1`; the account is preloaded here.
  """
  def by_id_or_username(input) when is_binary(input) do
    case Bonfire.Me.Users.local_by_id_or_username(input) do
      %{} = user ->
        user = preload_account(user)
        {e(user, :accounted, :account, nil), user}

      _ ->
        nil
    end
  end

  @doc """
  Like `by_id_or_username/1` but also accepts an **email** (→ `{account, nil}`, account-level with no specific persona). Resolves to `{account, user_or_nil}` or `nil`. Local only (a remote `name@domain` handle, or an email with no local account, is rejected).
  """
  def by_id_email_or_username(input) when is_binary(input) do
    case String.trim(input) do
      "" ->
        nil

      trimmed ->
        # an email address has an "@" that isn't the leading char (a leading "@" is a username handle)
        if String.contains?(trimmed, "@") and not String.starts_with?(trimmed, "@") do
          case get_by_email(trimmed) do
            %{} = account -> {account, nil}
            _ -> nil
          end
        else
          by_id_or_username(trimmed)
        end
    end
  end

  @doc "The email address of an account, loaded if it isn't yet, or `nil` if there is none."
  def email_address(account),
    do: account |> repo().maybe_preload(:email) |> e(:email, :email_address, nil)

  @doc """
  Where a sign-in link for what someone typed in the login field goes: an email (or blank) input is returned as typed, whether or not it has an account, so the link request still answers the same for everyone and the email format check still applies; a (`@`-optional) local username resolves to its account's email, or `nil` if there is none. Never show the result to the person who typed a username, since it would reveal that account's email.
  """
  def email_for_sign_in_link(input) when is_binary(input) do
    trimmed = String.trim(input)

    # same email-vs-handle rule as `by_id_email_or_username/1`: a leading "@" is a username handle
    if trimmed == "" or (String.contains?(trimmed, "@") and not String.starts_with?(trimmed, "@")) do
      trimmed
    else
      case by_id_or_username(trimmed) do
        {%{} = account, _user} -> email_address(account)
        _ -> nil
      end
    end
  end

  @type changeset_name :: :change_password | :confirm_email | :login | :signup

  @doc """
  Returns a changeset for the given changeset name and parameters.

  ## Examples

      > changeset(:forgot_password, %{})
      %Changeset{}

      > changeset(:login, %{email: "test@example.com", password: "secret"})
      %Changeset{}

  """
  @spec changeset(changeset_name, params :: map) :: Changeset.t()
  @spec changeset(changeset_name, params :: map, opts :: Keyword.t()) ::
          Changeset.t()
  def changeset(changeset_name, params, opts \\ [])

  def changeset(:forgot_password, params, _opts) when not is_struct(params),
    do: ForgotPasswordFields.changeset(params)

  def changeset(:change_password, params, opts) when not is_struct(params),
    do:
      ChangePasswordFields.changeset(
        %ChangePasswordFields{},
        params,
        opts[:resetting_password]
      )

  def changeset(:change_email, params, _opts) when not is_struct(params),
    do:
      ChangeEmailFields.changeset(
        %ChangeEmailFields{},
        params
      )

  def changeset(:confirm_email, params, _opts) when not is_struct(params),
    do: ConfirmEmailFields.changeset(params)

  def changeset(:login, %{openid_email: _} = params, _opts) when not is_struct(params),
    do: struct(Ecto.Changeset, params)

  def changeset(:login, params, _opts) when not is_struct(params),
    do: LoginFields.changeset(params)

  def changeset(:signup, %{openid_email: email} = _params, opts) do
    if allow_signup?(opts) do
      signup_changeset_base(%{email: %{email_address: email}}, opts)
    else
      invite_error_changeset()
    end
  end

  def changeset(:signup, params, opts) do
    opts = prepare_signup_opts(opts)

    if allow_signup?(opts) do
      input_to_atoms(params)
      |> signup_changeset(opts)
    else
      invite_error_changeset()
    end
  end

  defp signup_changeset_base(params, opts) do
    %Account{}
    |> Account.changeset(params)
    |> Changeset.cast_assoc(:email,
      required: true,
      with: &Email.changeset(&1, &2, opts)
    )
    |> validate_signup_credentials(params, opts)
  end

  # With allowed domains or trusted SSO providers configured, a new account must satisfy one of them (see `satisfies_signup_credential?/2`). Invites, the first account, and internal provisioning (`skip_invite_check`) are exempt.
  defp validate_signup_credentials(changeset, params, opts) do
    if signup_credentials_active?() and not signup_credentials_exempt?(opts) and
         not satisfies_signup_credential?(
           e(params, :email, :email_address, nil),
           opts[:open_id_provider]
         ) do
      Changeset.add_error(changeset, :form, "signup_not_allowed")
    else
      changeset
    end
  end

  defp signup_credentials_exempt?(opts) do
    invite = opts[:invite]

    opts[:is_first_account?] == true or opts[:skip_invite_check] == true or
      (not is_nil(invite) and invite == System.get_env("INVITE_KEY_EMAIL_CONFIRMATION_BYPASS")) or
      (Types.is_uid?(invite) and redeemable_invite?(invite))
  end

  defp signup_changeset(params, opts) do
    # debug(opts)

    signup_changeset_base(params, opts)
    |> maybe_cast_credential(params, opts)
    |> Bonfire.Me.Accounts.SecondFactors.maybe_cast_totp_changeset(params, opts)
  end

  @doc "Whether a new account may be created without a password: one coming from a sign-in service (`open_id_provider`), one provisioned for email-link sign-in (`passwordless: true`), or any signup on an instance that signs people in by email link. The signup form folds its password fields away by the same rule, and a password given anyway is still set."
  def password_optional?(opts) do
    is_tuple(opts[:open_id_provider]) or opts[:passwordless] == true or passwordless_only?()
  end

  defp maybe_cast_credential(cs, params, opts) do
    if password_optional?(opts) and not password_given?(params) do
      # credential-less account. Keyed on the opts and the instance, not the params, because the classic form leaving the password blank posts identical params.
      cs
    else
      cs
      |> Changeset.cast_assoc(
        :credential,
        required: true,
        with: &Credential.confirmation_changeset(&1, &2)
      )
    end
  end

  # the form posts the password under `credential`, with string keys, and posts the folded optional fields empty
  defp password_given?(params) do
    (e(params, :credential, :password, nil) || e(params, "credential", "password", nil))
    |> is_binary_and_present()
  end

  defp is_binary_and_present(value), do: is_binary(value) and String.trim(value) != ""

  ### signup

  @doc """
  Signs up a new account with the given parameters.

  ## Examples

      > signup(%{email: "test@example.com", password: "secret"})
      {:ok, %Account{}}

      > signup(%Changeset{valid?: false})
      {:error, %Changeset{}}

  """
  def signup(params_or_changeset, opts \\ [])

  def signup(params, opts) when not is_struct(params) do
    opts = opts |> to_options() |> drop_dead_invite()

    signup_email =
      case params do
        %{email: %{email_address: email}} when is_binary(email) -> email
        %{"email" => %{"email_address" => email}} when is_binary(email) -> email
        %{openid_email: email} when is_binary(email) -> email
        %{"openid_email" => email} when is_binary(email) -> email
        _ -> nil
      end

    signup(
      changeset(:signup, params, opts) |> info("changeset"),
      opts
      |> to_options()
      |> Keyword.put(:params, params)
      |> Keyword.put(:signup_email, signup_email)
    )
  end

  def signup(%Changeset{data: %Account{}} = cs, opts) do
    if cs.valid? do
      do_signup(cs, opts)
    else
      # avoid checking out txn
      cs
      |> error()
      |> resolve_existing_signup(opts)
    end
  end

  def signup(%Changeset{} = _cs, opts) do
    case e(opts, :params, :openid_email, nil) do
      nil ->
        error("Did not find a valid signup changeset or OpenID email")

      email ->
        do_signup(%{email: email}, opts)
    end
  end

  def prepare_signup_opts(opts) do
    opts =
      opts
      |> Keyword.put_new_lazy(
        :is_first_account?,
        &is_first_account?/0
      )

    opts
    |> Keyword.put_new(
      :must_confirm?,
      !opts[:is_first_account?] and
        !opts[:open_id_provider] and
        if invite = opts[:invite] do
          invite != System.get_env("INVITE_KEY_EMAIL_CONFIRMATION_BYPASS")
        else
          true
        end
      # Config.env() != :test
    )
    |> Keyword.drop([:params])
    |> debug("signup opts")
  end

  def do_signup(%{} = cs_or_params, opts) do
    opts = prepare_signup_opts(opts)

    make_admin? = Config.env() != :test and opts[:is_first_account?]

    repo().transact_with(fn ->
      cs_or_params
      |> Changesets.put_assoc(:instance_admin, %{
        is_instance_admin: make_admin?
      })
      # |> debug("changeset")
      |> repo().insert()
      # in the same transaction, so that no account is left behind when the invite's last use has just gone
      ~> maybe_redeem_invite(opts)
    end)
    |> debug("attempted to insert account")
    |> resolve_existing_signup(opts)
    ~> maybe_send_confirm_email(opts)
  end

  defp resolve_existing_signup({:error, _reason} = fallback, opts) do
    case opts[:signup_email] do
      email when is_binary(email) ->
        case get_by_email(email) do
          %{email: %{confirmed_at: nil}} -> {:error, :email_confirmation_required}
          %Account{} -> {:error, :taken}
          _ -> fallback
        end

      _ ->
        fallback
    end
  end

  defp resolve_existing_signup(result, _opts), do: result

  ### login

  @doc """
  Attempts to log in by password and either username or email.

  Accepts a map of parameters or a `LoginFields` changeset.

  On success, returns `{:ok, account, user}` if a username was
  provided and `{:ok, account, nil}` otherwise.
  On error, returns `{:error, changeset}`

  ## Examples

      > login(%{email: "test@example.com", password: "secret"})
      {:ok, %Account{}, nil}

      > login(%{username: "test", password: "secret"})
      {:ok, %Account{}, %User{}}

      > login(%Changeset{valid?: false})
      {:error, %Changeset{}}

  """
  def login(params_or_changeset, opts \\ [])

  def login(params, opts) when not is_struct(params),
    do: login(changeset(:login, params, opts), opts ++ [params: params])

  def login(%Changeset{data: %LoginFields{}} = cs, opts) do
    with {:ok, form} <- Changeset.apply_action(cs, :insert) do
      repo().find(login_query(form), cs)
      ~> login_check_password(form, cs)
      ~> login_extras(cs, opts)
    end
  end

  def login(%Changeset{} = cs, opts) do
    debug(Keyword.drop(opts, [:params]), "login opts")

    case opts[:params][:openid_email] do
      nil ->
        error("Did not find a valid login changeset or OpenID email")

      email ->
        # TODO: should check that this user has previously authenticated with this provider

        Queries.by_email(email)
        |> repo().find(cs)
        # ~> login_check_password(form, cs) # skip for oauth
        ~> login_extras(cs, opts)
    end
  end

  defp login_extras(account, cs, opts) do
    account
    |> login_maybe_check_second_factor(cs, opts)
    ~> login_check_confirmed(cs, opts)
    ~> login_response()
  end

  def login_valid?(%{id: _user_id, accounted: %{account_id: account}} = _user, password) do
    login_valid?(account, password)
  end

  def login_valid?(account, password) do
    params = %{account_id: account, password: password}
    cs = changeset(:login, params, [])
    # ^ FIXME: should not need a changeset here
    with {:ok, _} <-
           repo().find(login_query(params), cs)
           ~> login_check_password(params, cs) do
      # ~> login_maybe_check_second_factor(cs, opts)
      # ~> login_check_confirmed(cs, opts) do
      true
    else
      e ->
        error(e)
        false
    end
  end

  @doc "Whether the account has a password set (passwordless / magic-link accounts have no credential row, so this is false for them)."
  def account_has_password?(nil), do: false

  def account_has_password?(account) do
    not is_nil(e(repo().preload(account, :credential), :credential, :password_hash, nil))
  end

  @doc "Whether this instance only offers passwordless (magic-link) login. Kept under the historical :bonfire_ui_me config key for compatibility."
  def passwordless_only? do
    Bonfire.Common.Config.get(
      [:bonfire_ui_me, :login, :passwordless_only],
      false
    ) in [true, "true", "1", "yes"] or
      signup_credentials_active?()
  end

  @doc "Whether the login page should lead with the sign-in services and fold the email login behind \"Use email instead\": when trusted SSO providers are the only way to create an account (no allowed email domains, since those make the email link a main signup path)."
  def sso_first_login?,
    do: trusted_signup_providers() != [] and not signup_domain_gate_active?()

  defp login_query(%{email: email}) when is_binary(email),
    do: Queries.login_by_email(email)

  defp login_query(%{username: "@" <> username}),
    do: login_query(%{username: username})

  defp login_query(%{username: username}) when is_binary(username),
    do: Queries.login_by_username(username)

  defp login_query(%{account_id: account}) when is_binary(account),
    do: Queries.login_by_account_id(account)

  defp login_check_password(nil, _form, changeset) do
    # don't leak whether the user exists
    Credential.dummy_check()
    {:error, Changeset.add_error(changeset, :form, "no_match")}
  end

  defp login_check_password(%Account{} = account, form, changeset) do
    case e(account, :credential, :password_hash, nil) do
      hash when is_binary(hash) ->
        if Credential.check_password(form.password, hash),
          do: {:ok, account},
          else: {:error, Changeset.add_error(changeset, :form, "no_match")}

      _ ->
        Credential.dummy_check()
        {:error, Changeset.add_error(changeset, :form, "no_match")}
    end
  end

  defp login_maybe_check_second_factor(%Account{} = account, changeset, opts) do
    with {:ok, _} <-
           Bonfire.Me.Accounts.SecondFactors.maybe_authenticate(
             account,
             opts[:params]
           ) do
      {:ok, account}
    else
      {:error, e} ->
        {:error, Changeset.add_error(changeset, :form, to_string(e))}
    end
  end

  defp login_check_confirmed(%Account{} = account, cs, opts) do
    if is_nil(e(account, :email, :confirmed_at, nil)) and
         Email.must_confirm?(opts),
       do: {:error, Changeset.add_error(cs, :form, "email_not_confirmed")},
       else: {:ok, account}
  end

  defp login_response(%Account{accounted: %{user: %User{} = user}} = account),
    do: validate_and_record_login_if_not_blocked(account, user)

  defp login_response(%Account{accounted: [%{user: %User{} = user}]} = account),
    do: validate_and_record_login_if_not_blocked(account, user)

  # defp login_response(%Account{accounted: users} = account) when is_list(users) and users != [] do
  #   # if none of the users are disabled we can show the user picker
  #   validate_and_record_login_if_not_blocked(account, users)
  # end

  defp login_response(%Account{} = account) do
    # if there's only one user in the account, we can log them directly into it
    case Users.get_only_in_account(account) do
      {:ok, user} ->
        validate_and_record_login_if_not_blocked(account, user)

      _ ->
        validate_and_record_login_if_not_blocked(account, nil)
    end
  end

  defp validate_and_record_login_if_not_blocked(account, user) do
    if user, do: Users.check_active!(user)

    # check if any other user on this account is blocked (TODO: optimise, eg by only fetching user ids)
    Users.by_account!(account)

    # Record the 'last seen' date/time. Seen normalizes the subject to the account, so put the target in the object: the USER when logging into a specific profile (per-profile last-seen), else the account itself (account-level last-seen when there's no specific user).
    maybe_apply(Bonfire.Social.Seen, :mark_seen, [account, user || account, [upsert: true]])
    |> debug("recorded last_login")

    {:ok, account, user}
  end

  ###  request_confirm_email

  @doc """
  Requests an email confirmation for the account.

  ## Examples

      > request_confirm_email(%{email: "test@example.com"})
      {:ok, :resent, %Account{}}

      > request_confirm_email(%Changeset{valid?: false})
      {:error, %Changeset{}}

  """
  def request_confirm_email(params_or_changeset_or_form_or_account, opts \\ [])

  def request_confirm_email(%Changeset{data: %ConfirmEmailFields{}} = cs, opts),
    do: Changeset.apply_action(cs, :insert) ~> rce_check_valid(cs, opts)

  def request_confirm_email(
        %Changeset{data: %ForgotPasswordFields{}} = cs,
        opts
      ),
      do: Changeset.apply_action(cs, :insert) ~> rce_check_valid(cs, opts)

  def request_confirm_email(params, opts),
    do: request_confirm_email(changeset(:confirm_email, params, opts), opts)

  defp rce_check_valid(form, %Changeset{} = changeset, opts),
    do: rce_check_confirm(Email.must_confirm?(opts), form, changeset, opts)

  defp rce_check_confirm(false, _form, changeset, _opts),
    do: {:error, Changeset.add_error(changeset, :form, "confirmation_disabled")}

  defp rce_check_confirm(true, form, changeset, opts) do
    repo().one(Queries.by_email(form.email))
    |> rce_check_account(form, changeset, opts)
  end

  defp rce_check_account(nil, _form, changeset, _opts),
    do: {:error, Changeset.add_error(changeset, :form, "not_found")}

  defp rce_check_account(%Account{} = account, _form, changeset, opts) do
    if within_email_cap?(e(account, :email, :email_address, nil)) do
      rce_check_what_to_do(account, changeset, opts)
    else
      # over the cap: a form error like "not_found", so the answer is the same neutral one
      {:error, Changeset.add_error(changeset, :form, "rate_limited")}
    end
  end

  @doc """
  Whether another reset, sign-in or confirmation email may go to this address now. Each recipient address gets a limited number per hour (10 by default, `:bonfire, :rate_limit, :email_address`), whoever asks for them and from wherever: the per-IP throttle can't stop many IPs flooding one inbox. Counts the call, so call it once per email to send.
  """
  def within_email_cap?(address) when is_binary(address) do
    maybe_apply(
      Bonfire.UI.Common.RateLimit,
      :check,
      [:email_address, String.downcase(address), to_timeout(hour: 1), 10],
      fallback_return: :ok
    ) == :ok
  end

  def within_email_cap?(_), do: true

  @doc """
  Emails the owner of a confirmed account that someone tried to sign up with their address, and that they already have an account (with the login link). A signup page answers the same whether or not an address has an account, so this is how the owner finds out. Sends nothing if there is no such account, or if the address is over its email cap.
  """
  def notify_already_registered(address) when is_binary(address) do
    with %Account{} <- get_by_email(address),
         true <- within_email_cap?(address),
         true <- not is_nil(mailer()) do
      mailer().send_now(
        Mails.already_registered(Bonfire.Common.URIs.base_url() <> "/login"),
        address
      )
    else
      _ -> :ok
    end
  end

  def notify_already_registered(_), do: :ok

  @doc """
  Emails a fresh confirmation link to an address that signed up but never confirmed, in the background, so a second signup with that address is answered like a first one. Sends nothing if there is no such account, or if the address is over its email cap (`request_confirm_email/2` counts it).
  """
  def resend_signup_confirmation(address) when is_binary(address) do
    apply_task(:start, fn ->
      request_confirm_email(%{email: address}, confirm_action: :confirm_again)
    end)

    :ok
  end

  def resend_signup_confirmation(_), do: :ok

  defp rce_check_what_to_do(account, changeset, opts) do
    # reset and sign-in links deliberately get a fresh token whatever the email's state. Asking again for the SIGNUP confirmation must not: it would mail, and set back to unconfirmed, an address that is already confirmed.
    what_to_do =
      if opts[:confirm_action] && opts[:confirm_action] != :confirm_again do
        Email.should_request_or_refresh?(account.email, opts)
      else
        Email.may_request_confirm_email?(account.email, opts)
      end

    # |> debug()

    case what_to_do do
      {:ok, :resend} -> resend_confirm_email(account, opts)
      {:ok, :refresh} -> refresh_confirm_email(account, opts)
      # {:error, :already_confirmed} -> {:error, Changeset.add_error(changeset, :form, "Your email address was already confirmed. Please try to login instead.")}
      # {:error, :confirmation_disabled} -> {:error, Changeset.add_error(changeset, :form, "Email confirmation is disabled. Please try to login instead.")}
      # {:error, :no_expiry} -> {:error, Changeset.add_error(changeset, :form, "Email confirmation was invalid, please request a new one.")}
      {:error, error} -> {:error, Changeset.add_error(changeset, :form, to_string(error))}
    end
  end

  # the stored token is hashed, so the mail already sent can't be repeated: the new mail carries a fresh token
  defp resend_confirm_email(%Account{} = account, opts) do
    with {:ok, :refreshed, account} <- refresh_confirm_email(account, opts),
         do: {:ok, :resent, account}
  end

  defp refresh_confirm_email(%Account{} = account, opts) do
    email = e(account, :email, nil)

    # put a new token
    if email,
      do:
        repo().update(Email.put_token(email))
        # if that succeeds, send an email
        ~> do_refresh_confirm_email(account, opts)
  end

  defp do_refresh_confirm_email(email, account, opts) do
    account = %{account | email: email}
    opts = Keyword.put(opts, :must_confirm?, true)

    if async_mail?(opts) do
      # the request doesn't wait for the mailer, so a known address takes as long as an unknown one and the answer doesn't tell them apart; a failure is logged by `send_confirm_email/2`
      apply_task(:start, fn -> send_confirm_email(account, opts) end)
      {:ok, :refreshed, account}
    else
      with {:ok, _} <- send_confirm_email(account, opts),
           do: {:ok, :refreshed, account}
    end
  end

  # reset and sign-in links are answered the same whether or not the address has an account; the signup confirmation (`:confirm_again`) is asked for by someone who is shown the result
  defp async_mail?(opts), do: opts[:confirm_action] not in [nil, :confirm_again]

  ### confirm_email

  @doc """
  Whether an emailed token could be redeemed right now. Read-only, so a page can call it on a GET without using the token up.

  Returns `:ok`, or `{:error, reason}` where reason is `:not_found`, `:expired`, `:already_confirmed`, `:no_expiry` or `:confirmation_disabled`.
  """
  def check_confirm_token(token, opts \\ []) when is_binary(token) do
    case repo().single(Queries.by_confirm_token(token)) do
      {:ok, %{email: %{id: _} = email}} -> Email.may_confirm?(email, opts)
      _ -> {:error, :not_found}
    end
  end

  @doc """
  Confirms an account's email address as valid, usually by providing a confirmation token, or directly by providing an Account.

  ## Examples

      > confirm_email("some_token")
      {:ok, %Account{}}

      > confirm_email(%Account{})
      {:ok, %Account{}}

  """
  def confirm_email(account_or_token, opts \\ [])

  def confirm_email(%Account{} = account, _opts) do
    with {:ok, email} <- repo().update(Email.confirm(e(account, :email, nil))),
         do: {:ok, %{account | email: email}}
  end

  def confirm_email(token, opts) when is_binary(token) do
    repo().transact_with(fn ->
      repo().single(Queries.by_confirm_token(token))
      |> debug()
      ~> ce(opts)
      |> debug()
    end)
  end

  @doc """
  Confirms an account's email manually, by providing the email address. Only for internal or CLI use.

  ## Examples

      > confirm_email_manually("test@example.com")
      {:ok, %Account{}}

  """
  def confirm_email_manually(email) do
    with %Account{} = account <- get_by_email(email) do
      confirm_email(account)
    end
  end

  defp ce(%{email: %{id: _} = email} = account, opts) do
    case Email.token_state(email, opts) |> debug() do
      :fresh ->
        redeem_email(account)

      # used already, within its grace period: same result again, without extending the grace period
      :redeemed ->
        {:ok, account}

      error ->
        error
    end
  end

  defp ce(account, opts) do
    if opts[:confirm_action] do
      confirm_email(account)
    else
      error(account, "Could not find an email address to confirm")
    end
  end

  # unlike `confirm_email(%Account{})`, this keeps the token for its grace period (see `Email.redeem/1`)
  defp redeem_email(%Account{} = account) do
    with {:ok, email} <- repo().update(Email.redeem(e(account, :email, nil))),
         do: {:ok, %{account | email: email}}
  end

  defp maybe_send_confirm_email(%Account{} = account, opts) do
    if Email.must_confirm?(opts) do
      send_confirm_email(account, opts)
    else
      debug("Skipping email confirmation")
      {:ok, account}
    end
  end

  defp send_confirm_email(account, opts) do
    mailer = mailer()
    mail = Mails.confirm_email(account, opts)

    if mailer do
      case account do
        %{email: %{email_address: email}} ->
          mailer().send_now(mail, email)
          |> mailer_response(account)

        _ ->
          case repo().preload(account, :email) do
            %{email: %{email_address: email}} ->
              mailer().send_now(mail, email)
              |> mailer_response(account)

            _ ->
              error(account, "Could not load the signup email address")
              {:error, :confirmation_email_failed}
          end
      end
    else
      error(
        mail,
        "No mailer module available. Missing configuration value: [:bonfire, :mailer_module]. Could not send the signup confirmation email"
      )

      {:error, :confirmation_email_failed}
    end
  end

  ### forgot/change password

  @doc """
  Requests a password reset to be sent for the account.

  ## Examples

      > request_forgot_password(%{email: "test@example.com"})
      {:ok, :resent, %Account{}}

  """
  def request_forgot_password(params) do
    request_confirm_email(params, confirm_action: :forgot_password)
  end

  @doc """
  Changes the password for the current account, and signs its users out of all their connected apps.

  ## Examples

      > change_password(%Account{}, %{old_password: "old", password: "new"})
      {:ok, %Account{}}

      > change_password(%Account{}, %Changeset{valid?: false})
      {:error, %Changeset{}}

  """
  def change_password(current_account, params_or_changeset, opts \\ [])

  def change_password(current_account, params, opts) when not is_struct(params),
    do:
      change_password(
        current_account,
        changeset(:change_password, params, opts),
        params,
        opts
      )

  def change_password(
        %{id: _id} = current_account,
        %Changeset{} = cs,
        %{"old_password" => old_password, "password" => new_password} = _params,
        _opts
      ) do
    current_account = repo().preload(current_account, :credential)

    with {:ok, _} <-
           login_check_password(current_account, %{password: old_password}, cs) do
      change_password(current_account, cs, %{"password" => new_password},
        resetting_password: true
      )
    end
  end

  def change_password(
        %{id: id} = current_account,
        %Changeset{} = cs,
        params,
        opts
      ) do
    if cs.valid? and opts[:resetting_password] do
      with {:ok, account} <-
             current_account
             |> repo().preload(:credential)
             |> Account.changeset(%{credential: Map.merge(params, %{"id" => id})})
             |> Changeset.cast_assoc(:credential, required: true)
             |> repo().update() do
        maybe_apply(Bonfire.OpenID.Provider.Tokens, :revoke_all_for_users, [
          Bonfire.Me.Users.ids_by_account(id)
        ])

        {:ok, account}
      end
    else
      # avoid checking out tx
      {:error, cs}
    end
  end

  @doc """
  Changes the email for the current account.

  ## Examples

      > change_email(%Account{}, %{old_email: "old@example.com", email: "new@example.com"})
      {:ok, %Account{}}

      > change_email(%Account{}, %Changeset{valid?: false})
      {:error, %Changeset{}}

  """
  def change_email(current_account, params_or_changeset, opts \\ [])

  def change_email(current_account, params, opts) when not is_struct(params),
    do:
      maybe_change_email(
        current_account,
        changeset(:change_email, params, opts),
        params,
        opts
      )

  @doc """
  Checks, without changing anything, that `params` (`"old_email"` and `"email"`) would be accepted by `change_email/3` for this account. Returns `{:ok, new_email}`, `{:error, :not_found}` when the old email is not this account's, or `{:error, changeset}`.
  """
  def validate_change_email(%{id: account_id}, %{"old_email" => old, "email" => new} = params) do
    cs = changeset(:change_email, params, [])

    case get_by_email(old) do
      %Account{id: ^account_id} -> if cs.valid?, do: {:ok, new}, else: {:error, cs}
      _ -> {:error, :not_found}
    end
  end

  def validate_change_email(_, _), do: {:error, :not_found}

  defp maybe_change_email(
         %{id: account_id} = current_account,
         %Changeset{} = cs,
         %{"old_email" => old, "email" => new} = _params,
         opts
       ) do
    with %Account{id: id} when id == account_id <- get_by_email(old) do
      do_change_email(current_account, cs, new, opts)
    else
      _ ->
        {:error, :not_found}
    end
  end

  defp do_change_email(
         %{id: id} = current_account,
         %Changeset{} = cs,
         new,
         opts
       ) do
    if cs.valid? do
      with {:ok, %{email: %{email_address: new_saved}} = account} when new == new_saved <-
             current_account
             |> repo().preload(:email)
             |> Account.changeset(%{email: Map.merge(%{"email_address" => new}, %{"id" => id})})
             |> Changeset.cast_assoc(:email, required: true)
             |> repo().update()
             ~> maybe_send_confirm_email(opts) do
        {:ok, account}
      end
    else
      # avoid checking out tx
      {:error, cs}
    end
  end

  @doc """
  Ends every session opened up to now for this account, by recording the moment in the account's settings (which are loaded with the account on every request, so checking it costs no extra query). Returns `{:ok, unix_ms}`: the caller stores that moment as its own session's start, so the session that asked for it stays signed in.
  """
  def revoke_other_sessions(%{id: _} = account) do
    now = System.system_time(:millisecond)

    case Bonfire.Common.Settings.put([:bonfire_me, :sessions_valid_after], now,
           current_account: account,
           scope: :account
         ) do
      {:ok, _} -> {:ok, now}
      other -> {:error, other}
    end
  end

  @doc """
  Whether a session that started at `started_at` (unix ms from its cookie, nil for a session without one) was ended by `revoke_other_sessions/1`. Reads the account's already loaded settings: no query.
  """
  def session_revoked?(%{} = account, started_at) do
    case e(account, :settings, :json, :bonfire_me, :sessions_valid_after, nil) do
      valid_after when is_integer(valid_after) ->
        not is_integer(started_at) or started_at < valid_after

      _ ->
        false
    end
  end

  def session_revoked?(_, _), do: false

  ### invites

  @doc """
  Checks if the instance is invite-only.

  ## Examples

      > instance_is_invite_only?()
      true

  """
  def instance_is_invite_only? do
    # allowed domains or trusted sign-in services also close open signups (hiding the sign-up buttons): passwordless only hides the signup form, but the classic /signup endpoint stays open unless invite-only gates it. `allow_signup?/1` checks those credentials first, so qualifying signups still go through.
    signup_credentials_active?() or
      (Config.env() != :test and
         Config.declare_and_get(
           [
             category: :registration,
             name: l("Invite-only instance"),
             description: l("Only people with a valid invite link can sign up to this instance."),
             scopes: [:instance],
             # moderators see the configuration rows they can't change
             access: [read: :edit],
             type: :boolean
           ],
           [:invite_only],
           true
         ))
  end

  @doc "The instance's allowed email domains for signup (an instance setting). Empty means no restriction. Normalised on write by the declared type `{:list, :domain}` (downcased, no leading `@`), so `email_on_allowed_domain?/1` matches however a domain was typed."
  def allowed_email_domains do
    Config.declare_and_get(
      [
        category: :registration,
        name: l("Restrict signups to email domains"),
        description:
          l(
            "Only people whose email address is on one of these domains can create an account. Leave empty to allow any email."
          ),
        scopes: [:instance],
        # moderators see the configuration rows they can't change
        access: [read: :edit],
        type: {:list, :domain}
      ],
      [Bonfire.Me.Accounts, :allowed_email_domains],
      []
    )
    |> List.wrap()
  end

  @doc "Whether the email-domain signup gate is on (any allowed domains are configured)."
  def signup_domain_gate_active?, do: allowed_email_domains() != []

  @doc "Whether the email address is on an allowed domain (exact, case-insensitive)."
  def email_on_allowed_domain?(email) when is_binary(email) do
    case Bonfire.Common.Text.email_domain(email) do
      nil -> false
      domain -> domain in allowed_email_domains()
    end
  end

  def email_on_allowed_domain?(_), do: false

  @doc "SSO providers trusted for signup: they may create accounts without an allowed email domain. Empty means none is trusted. Accepts a list, or a map of provider => enabled (as saved by per-provider checkboxes)."
  def trusted_signup_providers do
    (Config.get([__MODULE__, :trusted_signup_providers], []) || [])
    |> Enum.flat_map(fn
      # a map or keyword list of provider => enabled, as saved by the per-provider toggles
      {provider, enabled} ->
        if enabled in [true, "true", "1", "on"], do: [to_string(provider)], else: []

      provider ->
        [to_string(provider)]
    end)
  end

  @doc "Whether any signup credential is configured (allowed domains or trusted SSO providers). When one is, a new account must satisfy one of them (see `satisfies_signup_credential?/2`), unless invited."
  def signup_credentials_active?,
    do: signup_domain_gate_active?() or trusted_signup_providers() != []

  @doc "Whether a signup satisfies an active credential: the email is on an allowed domain, or it came through a trusted SSO provider. `open_id_provider` is the `{provider, cache_key}` the OAuth flow puts in opts, or nil."
  def satisfies_signup_credential?(email, open_id_provider) do
    (signup_domain_gate_active?() and email_on_allowed_domain?(email)) or
      trusted_signup_provider?(open_id_provider)
  end

  defp trusted_signup_provider?(nil), do: false
  defp trusted_signup_provider?({provider, _cache_key}), do: trusted_signup_provider?(provider)

  defp trusted_signup_provider?(provider) when is_atom(provider) or is_binary(provider),
    do: to_string(provider) in trusted_signup_providers()

  defp trusted_signup_provider?(_), do: false

  @doc """
  Provisions a passwordless account for `email` (no credential; the person signs in by magic link and can set a password later)..

  Sends no confirmation email because they get a magic link email instead; and bypasses invite links since joining using a allowed domain or Ghost integration means they're welcome.
  """
  def provision_passwordless_account(email) when is_binary(email) and email != "" do
    signup(%{email: %{email_address: email}},
      passwordless: true,
      must_confirm?: false,
      skip_invite_check: true
    )
  end

  @doc "The account for `email`, as `{:ok, new?, account}`: the existing one, or a passwordless one provisioned for it (see `provision_passwordless_account/1`, which sends nothing)."
  def get_or_provision_by_email(email) do
    case get_by_email(email) do
      nil ->
        with {:ok, account} <- provision_passwordless_account(email) do
          {:ok, true, account}
        end

      account ->
        {:ok, false, account}
    end
  end

  @doc """
  Checks if signup is allowed based on instance config and provided options.

  ## Examples

      iex> allow_signup?(%{invite: "invite_code"})
      true

  """
  def allow_signup?(opts) do
    special_invite = System.get_env("INVITE_KEY_EMAIL_CONFIRMATION_BYPASS")

    invite = opts[:invite]

    cond do
      not is_nil(invite) and invite == special_invite ->
        true

      opts[:is_first_account?] == true ->
        true

      opts[:skip_invite_check] == true ->
        true

      # with allowed domains or trusted SSO providers configured, a qualifying signup doesn't need an invite; `validate_signup_credentials/3` refuses the rest
      signup_credentials_active?() ->
        true

      !instance_is_invite_only?() ->
        true

      Types.is_uid?(invite) and redeemable_invite?(invite) ->
        true

      is_nil(invite) ->
        warn(
          Keyword.drop(opts, [:params]),
          "Signup denied: instance is invite-only and no invite was provided, with opts"
        )

        false

      true ->
        warn(
          invite,
          "Signup denied: instance is invite-only and the provided invite is not valid"
        )

        false
    end
  end

  @doc "Whether an invite (or its id) lets someone sign up to an invite-only instance. A link to a group or event does only if it also invites to the instance."
  def redeemable_invite?(nil), do: false

  def redeemable_invite?(invite) do
    module = maybe_module(Bonfire.Invite.Links)

    if not is_nil(module) and invite do
      module.allows_signup?(invite)
    else
      false
    end
  end

  @doc "Takes a use of the invite link signed up with, if there is one: `{:ok, data}`, or an error changeset if it doesn't work any more."
  def maybe_redeem_invite(data, opts) do
    module = maybe_module(Bonfire.Invite.Links, opts)

    if not is_nil(module) and invite_link?(opts[:invite]) do
      case module.take_use(opts[:invite]) do
        {:ok, _} -> {:ok, data}
        _ -> {:error, invite_error_changeset()}
      end
    else
      {:ok, data}
    end
  end

  # not the special key, which is no link
  defp invite_link?(invite), do: is_struct(invite) or Types.is_uid?(invite)

  # signing up with a link that doesn't work is signing up without one, which an open instance allows
  defp drop_dead_invite(opts) do
    invite = opts[:invite]

    if invite_link?(invite) and
         maybe_apply(Bonfire.Invite.Links, :redeemable?, [invite], fallback_return: false) != true,
       do: Keyword.delete(opts, :invite),
       else: opts
  end

  defp invite_error_changeset do
    %Account{}
    |> Account.changeset(%{})
    |> Changeset.add_error(:form, "invite_only")
  end

  @doc """
  Enqueues the deletion of the given account.

  ## Examples

      > enqueue_delete(%Account{})
      :ok

      > enqueue_delete("some_account_id")
      :ok

  """
  def enqueue_delete(%{} = account) when is_struct(account) do
    account =
      account
      |> repo().maybe_preload(:users)

    # every device of the account is logged out at once, rather than once the job has run: the revocation ends the sessions (with or without a profile chosen) on their next request, and the broadcast disconnects their open pages. It is recorded before enqueueing, because a job that runs inline has already deleted the account (and its settings) by the time the enqueue returns.
    revoke_other_sessions(account)

    with {:ok, _} = queued <-
           Bonfire.Me.DeleteWorker.enqueue_delete([account] ++ e(account, :users, [])) do
      maybe_apply(Bonfire.Me.Users.LiveHandler, :force_logout_account, [id(account)])
      queued
    end
  end

  def enqueue_delete(account) when is_binary(account) do
    account =
      get_current(account) ||
        Bonfire.Boundaries.load_pointer(account, include_deleted: true, skip_boundary_check: true)

    enqueue_delete(account)
  end

  @doc "How many profiles the account of the given user holds (the set `enqueue_delete/1` deletes with the account), in one COUNT query that loads no rows. 0 when the user has no account, as a remote user."
  def count_profiles_of_account_of(user_or_id) do
    require Ecto.Query

    case id(user_or_id) do
      nil ->
        0

      user_id ->
        Ecto.Query.from(a in Bonfire.Data.Identity.Accounted,
          join: sibling in Bonfire.Data.Identity.Accounted,
          on: sibling.account_id == a.account_id,
          where: a.id == ^user_id,
          select: count(sibling.id)
        )
        |> repo().one()
    end
  end

  @doc "Whether the account of the given user is an instance admin, as `is_admin?/1` says of the user (the flag belongs to the account, so every profile of it has the powers), in one EXISTS query that loads nothing. False when the user has no account, as a remote user."
  def admin_account_of?(user_or_id) do
    require Ecto.Query

    case id(user_or_id) do
      nil ->
        false

      user_id ->
        Ecto.Query.from(a in Bonfire.Data.Identity.Accounted,
          join: ia in Bonfire.Data.AccessControl.InstanceAdmin,
          on: ia.id == a.account_id,
          where: a.id == ^user_id and ia.is_instance_admin == true
        )
        |> repo().exists?()
    end
  end

  @doc """
  Deletes the given account - use `enqueue_delete/1` instead.

  ## Examples

      iex> delete(%Account{})
      :ok

      iex> delete("some_account_id")
      :ok

  """
  def delete(account, opts \\ [])

  def delete(%Account{} = account, opts) do
    # delete_users(account)
    # the account is kept if any of its users could not be deleted, so the failure is reported and the deletion can be retried
    with {:ok, _} <- delete_users(account, opts) do
      assocs = [
        :credential,
        :email,
        :accounted,
        # :users, # handled by `delete_users/2`
        :shared_users,
        :auth_second_factor,
        :settings
      ]

      # account = repo().maybe_preload(account, assocs)
      Bonfire.Common.Utils.maybe_apply(
        Bonfire.Social.Objects,
        :maybe_generic_delete,
        [
          Account,
          account,
          # [current_account: account, delete_associations: assocs, delete_caretaken: true]
          Keyword.merge(opts,
            current_account: account,
            delete_associations: assocs,
            delete_caretaken: true
          )
        ]
      )

      # repo().delete(account) # handled by Epic
    end
  end

  def delete(account, opts) do
    with {:ok, account} <- fetch_current(account) do
      # delete(account)
      delete(account, opts)
    else
      _ ->
        # re-delete already deleted pointable (eg. to catch any missing assocs)
        Bonfire.Common.Needles.get(account,
          deleted: true,
          skip_boundary_check: true
        )
        # ~> delete()
        ~> delete(opts)
    end
  end

  # defp delete_users(account) do
  #   Users.by_account(account)
  #   |> Users.delete()
  # end
  defp delete_users(account, opts) do
    Users.by_account(account)
    |> Users.delete(opts)
  end

  ## misc

  defp mailer_response({:ok, _}, account), do: {:ok, account}

  defp mailer_response({:error, :mailer_timeout}, account),
    #  we ignore mailer timeouts to avoid blocking the signup
    do: {:ok, account}

  defp mailer_response({:error, reason}, _) do
    error(reason, "Could not send signup confirmation email")
    {:error, :confirmation_email_failed}
  end

  defp mailer_response(response, _) do
    error(response, "Unexpected signup confirmation email response")
    {:error, :confirmation_email_failed}
  end

  @doc """
  Counts the number of accounts.

  ## Examples

      iex> count()
      42

  """
  def count(), do: repo().one(Queries.count())

  def is_first_account? do
    # Cache the result to avoid repeated COUNT queries during tests
    case ProcessTree.get(:is_first_account_cached) do
      false ->
        debug("is_first_account_cached was cached as false")
        false

      _nil_or_true ->
        result = count() |> debug("number of accounts") < 1
        Process.put(:is_first_account_cached, result)
        result
    end
  end

  @doc """
  Clears cached values for testing. Call this in test setup/teardown.
  """
  def clear_cache do
    Process.delete(:is_first_account_cached)
  end

  def update_is_admin(user_or_account, make_admin_or_revoke, user \\ nil)

  def update_is_admin(%User{} = user, make_admin_or_revoke, _) do
    # admin powers belong to the account, so a user without one (such as the instance's federation bot) cannot have them
    case user |> repo().preload(:account) |> Map.get(:account) do
      nil -> {:error, :no_account}
      account -> update_is_admin(account, make_admin_or_revoke, user)
    end
  end

  def update_is_admin(%Account{} = account, true, user) do
    instance_admin = %{
      is_instance_admin: true,
      user_id: uid(user)
    }

    # settings: callers keep the returned account as the user's, and settings reads need them loaded
    account
    |> repo().preload([:instance_admin, :settings])
    |> Changesets.put_assoc(:instance_admin, instance_admin)
    |> repo().update()
  end

  def update_is_admin(%Account{} = account, _, _user) do
    # delete mixin
    account
    |> repo().preload([:instance_admin])
    |> Map.get(:instance_admin)
    |> repo().delete()
  end

  @doc """
  Checks if the given user or account is an admin.

  ## Examples

      > is_admin?(user)
      true

      > is_admin?(account)
      true

  """
  def is_admin?(subject) do
    case admin_flag(subject) do
      {:not_loaded, %Account{} = account} ->
        warn(
          account,
          "You should make sure instance_admin assoc is loaded before using this function... returning false to avoid n+1 preloads and infinite loop"
        )

        false

      # eg. a user whose account isn't loaded, or who has none (a remote user)
      {:not_loaded, _} ->
        false

      flag ->
        flag
    end
  end

  @doc """
  Like `is_admin?/1`, reading the same shapes (a user, an account, a context or assigns with either), but one whose admin flag isn't loaded is not answered `false`: it is an error (which raises in tests, so the caller can preload it), then the flag is loaded and answered. For checks where a wrong `false` would lock an admin out, and one query is acceptable when the caller didn't preload.

  ## Examples

      > is_admin!(user_with_account_loaded)
      true
  """
  def is_admin!(subject) do
    case admin_flag(subject) do
      {:not_loaded, unloaded} ->
        err(uid(unloaded), "Please preload instance_admin at source to avoid n+1 queries")
        unloaded |> preload_admin_flag() |> admin_flag() == true

      flag ->
        flag == true
    end
  end

  # The admin flag as loaded on any shape `is_admin?/1` reads (`instance_admin` with no row means not an admin), or `{:not_loaded, subject}` with the account or user to preload it on
  defp admin_flag(%{instance_admin: %{is_instance_admin: val}}), do: val
  defp admin_flag(%{current_account: %{instance_admin: %{is_instance_admin: val}}}), do: val
  defp admin_flag(%{current_account: %{instance_admin: nil}}), do: false
  defp admin_flag(%{current_user: %{instance_admin: %{is_instance_admin: val}}}), do: val
  defp admin_flag(%{current_user: %{instance_admin: nil}}), do: false
  defp admin_flag(%User{account: %{instance_admin: %{is_instance_admin: val}}}), do: val
  defp admin_flag(%User{account: %{instance_admin: nil}}), do: false
  defp admin_flag(%{account: %{instance_admin: %{is_instance_admin: val}}}), do: val
  defp admin_flag(%{account: %{instance_admin: nil}}), do: false
  defp admin_flag(%{instance_admin: nil}), do: false

  defp admin_flag(%Account{instance_admin: %Ecto.Association.NotLoaded{}} = account),
    do: {:not_loaded, account}

  defp admin_flag(%User{account: %Account{} = account}), do: admin_flag(account)

  defp admin_flag(%User{account: %Ecto.Association.NotLoaded{}} = user),
    do: {:not_loaded, user}

  defp admin_flag(assigns) when is_list(assigns) or is_map(assigns) do
    user_flag =
      case current_user(assigns) do
        nil -> false
        current_user when current_user == assigns -> false
        current_user -> admin_flag(current_user)
      end

    account_flag =
      case current_account(assigns) do
        nil -> false
        current_account when current_account == assigns -> false
        current_account -> admin_flag(current_account)
      end

    cond do
      user_flag not in [false, nil] and not match?({:not_loaded, _}, user_flag) ->
        user_flag

      account_flag not in [false, nil] and not match?({:not_loaded, _}, account_flag) ->
        account_flag

      match?({:not_loaded, _}, account_flag) ->
        account_flag

      match?({:not_loaded, _}, user_flag) ->
        user_flag

      true ->
        false
    end
  end

  defp admin_flag(_), do: false

  defp preload_admin_flag(%Account{} = account),
    do: repo().preload(account, :instance_admin, force: true)

  defp preload_admin_flag(%User{} = user) do
    user = repo().preload(user, [accounted: [account: :instance_admin]], force: true)
    Map.put(user, :account, e(user, :accounted, :account, nil))
  end

  defp preload_admin_flag(other), do: other

  def make_account(attrs \\ %{}, opts \\ []) do
    with {:ok, account} <- signup(attrs, opts) do
      {:ok, Map.put(account, :settings, nil)}
    end
  end

  @doc """
  Lists all email addresses in the database along with associated user details.
  Returns a list of maps containing account and user information.

  ## Options
  - `:format` - Set to `:csv` to return a CSV string instead of list of maps

  ## Examples

      > list_all_emails()
      [%{account_id: "...", email: "user@example.com", username: "user", ...}]

      > list_all_emails(format: :csv)
      "account_id,email,email_confirmed,username,name,summary,account_created_at,canonical_uri\\n..."
  """
  def list_all_emails(opts \\ []) do
    results =
      repo().all(Queries.list_with_emails())
      |> Enum.map(&enrich_email_data/1)

    if opts[:format] == :csv do
      format_as_csv(results)
    else
      results
    end
  end

  defp enrich_email_data(
         %{account_id: account_id, username: username, email_confirmed_at: confirmed_at} = row
       ) do
    row
    |> Map.put(:account_created_at, Bonfire.Common.DatesTimes.date_from_pointer(account_id))
    |> Map.put(:email_confirmed, confirmed_at != nil)
    |> Map.put(
      :canonical_uri,
      if username do
        Bonfire.Common.URIs.canonical_url(%{username: username}, preload_if_needed: false)
      end
    )
    |> Map.drop([:email_confirmed_at])
  end

  defp format_as_csv([]), do: ""

  defp format_as_csv([first | _rest] = results) do
    # Get headers from first map
    headers = Map.keys(first)
    header_row = Enum.join(headers, ",")

    # Format data rows
    data_rows =
      Enum.map(results, fn row ->
        headers
        |> Enum.map(fn key ->
          value = Map.get(row, key)
          format_csv_value(value)
        end)
        |> Enum.join(",")
      end)

    [header_row | data_rows]
    |> Enum.join("\n")
  end

  defp format_csv_value(nil), do: ""
  defp format_csv_value(%DateTime{} = dt), do: DateTime.to_iso8601(dt)

  defp format_csv_value(value) when is_binary(value) do
    # Always quote and escape strings that contain newlines, tabs, commas, or quotes
    if String.contains?(value, [",", "\"", "\n", "\r", "\t"]) do
      # Replace newlines with spaces and escape quotes
      cleaned =
        value
        |> String.replace("\r\n", " ")
        |> String.replace("\n", " ")
        |> String.replace("\r", " ")
        |> String.replace("\t", " ")
        |> String.replace("\"", "\"\"")

      "\"#{cleaned}\""
    else
      value
    end
  end

  defp format_csv_value(value), do: to_string(value)
end
