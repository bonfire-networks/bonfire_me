defmodule Bonfire.Me.Mails do
  @moduledoc """
  Transactional emails: signup confirm, password reset, magic-link sign-in.
  Uses `Phoenix.Swoosh` with a shared MJML template.
  """

  use Phoenix.Swoosh,
    view: Bonfire.Me.Mails.EmailView,
    layout: {Bonfire.Me.Mails.EmailView, :email},
    formats: %{"mjml" => :html_body, "text" => :text_body}

  use Bonfire.Common.E
  import Bonfire.Common.URIs
  import Untangle
  use Gettext, backend: Bonfire.Common.Localise.Gettext
  import Bonfire.Common.Localise.Gettext.Helpers

  use Bonfire.Common.Config
  alias Bonfire.Data.Identity.Account

  def mailer, do: Config.get(:mailer_module)

  defp branding_assigns do
    %{
      # the same colours as every other email, defaults included; asked rather than called, since this extension does not depend on the one that draws emails
      theme:
        Bonfire.Common.Utils.maybe_apply(Bonfire.UI.Common.Email.Basic, :theme, [],
          fallback_return: Map.new(Config.get([:ui, :auth, :email_theme], []))
        ),
      paste_hint: l("Or paste this link into your browser:")
    }
  end

  @doc """
  Sends a confirmation email based on the specified action.

  ## Parameters

    - `account`: The `%Account{}` struct for the user.
    - `opts`: Options including `:confirm_action`, which determines the type of email to send.

  ## Examples

      iex> Bonfire.Me.Mails.confirm_email(%Account{})
      # sends signup confirmation

      iex> Bonfire.Me.Mails.confirm_email(%Account{}, confirm_action: :forgot_password)
  """
  def confirm_email(account, opts \\ []) do
    case opts[:confirm_action] do
      :forgot_password -> forgot_password(account, opts)
      :login -> login_link(account, opts)
      _ -> signup_confirm_email(account, opts)
    end
  end

  @doc """
  Sends a confirmation email for user signup.

  ## Parameters

    - `account`: The `%Account{}` struct for the user.
    - `opts`: Options including `:redirect_uri` for deep-linking back to mobile apps after confirmation.
  """
  def signup_confirm_email(%Account{} = account, opts \\ []) do
    confirm_token = e(account, :email, :confirm_token, nil)

    if is_binary(confirm_token) do
      app_name = Bonfire.Mailer.app_name()
      first_name = first_name(account)
      base_url = "#{Bonfire.Common.URIs.base_url()}/signup/email/confirm/#{confirm_token}"

      url =
        append_query(base_url, go: opts[:go], redirect_uri: opts[:redirect_uri])

      if log_link?(), do: warn("Email confirmation link: #{url}")

      copy =
        copy(:confirm_email,
          subject: "#{app_name} - " <> l("Confirm your email"),
          intro: l("thanks for signing up to %{app_name}.", app_name: app_name),
          intro_2: l("Just open the following link to confirm your email and get started:"),
          cta: l("Confirm email"),
          disclaimer: l("If you didn't sign up, you can safely ignore this email."),
          signoff: l("See you soon!"),
          signature: l("Your %{app_name} team", app_name: app_name),
          paste_hint: l("You can also copy this URL and paste it into your browser:")
        )

      new()
      |> subject(copy.subject)
      |> render_body(
        :confirm_action,
        branding_assigns()
        |> Map.merge(copy)
        |> Map.merge(%{
          current_account: account,
          confirm_url: url,
          app_name: app_name,
          heading: greeting(first_name)
        })
      )
      |> mjmlify_html()
    else
      error("No confirmation token")
    end
  end

  @doc """
  Sends a password reset email.
  """
  def forgot_password(%Account{} = account, opts \\ []) do
    confirm_token_email(account,
      log_label: "Reset link",
      heading: heading_for(opts, l("Reset your password")),
      go: opts[:go],
      as_user: opts[:as_user],
      copy: copy(:forgot_password_email, forgot_password_copy(opts))
    )
  end

  defp forgot_password_copy(opts) do
    app_name = Bonfire.Mailer.app_name()

    [
      subject: "#{app_name} - " <> l("Reset your password"),
      intro: l("Click the button below to choose a new password."),
      cta: l("Reset password"),
      disclaimer: l("If you didn't request a password reset, you can safely ignore this email.")
    ]
    |> maybe_sudo_copy(opts, l("Click the button below to choose a new password and continue."))
  end

  # a mail sent as sudo verification keeps a generic inbox-glanceable subject/heading; the intent is named in the body only
  defp maybe_sudo_copy(base, opts, continue_line) do
    case opts[:sudo_intent] do
      nil ->
        base

      intent ->
        Keyword.merge(base,
          subject: "#{Bonfire.Mailer.app_name()} - " <> confirm_its_you(),
          intro:
            l("This link verifies you to: %{action}.", action: intent) <> " " <> continue_line,
          cta: l("Continue"),
          disclaimer: l("If you didn't request this, you can safely ignore this email.")
        )
    end
  end

  defp heading_for(opts, default),
    do: if(opts[:sudo_intent], do: confirm_its_you(), else: default)

  defp confirm_its_you, do: l("Confirm it's you")

  @doc """
  Sends a passwordless magic-link sign-in email.

  Used when an account is provisioned or requests a login via a flow that
  doesn't involve setting a password (e.g. gated mode). Shares the same
  confirm-token plumbing as `forgot_password/1` but with its own subject
  and template that frames the link as a sign-in, not a reset.
  """
  def login_link(%Account{} = account, opts \\ []) do
    confirm_token_email(account,
      log_label: "Login link",
      heading: greeting(first_name(account)),
      # a sign-in link has its own page, apart from the password reset one
      link_base: Bonfire.Common.URIs.base_url() <> "/login/email",
      go: opts[:go],
      as_user: opts[:as_user],
      copy: copy(:login_link_email, login_link_copy(opts))
    )
  end

  defp login_link_copy(opts) do
    app_name = Bonfire.Mailer.app_name()

    [
      subject: "#{app_name} - " <> l("Your login link for %{app_name}", app_name: app_name),
      intro: l("Click the following link to sign in to %{app_name}:", app_name: app_name),
      cta: l("Sign in"),
      disclaimer:
        l(
          "For security reasons, this link expires after 24 hours. If you didn't request this login, you can simply ignore this email."
        ),
      signoff: l("See you soon!"),
      signature: l("Your %{app_name} team", app_name: app_name),
      paste_hint: l("You can also copy this URL and paste it into your browser:")
    ]
    |> maybe_sudo_copy(opts, l("Click the following link to sign in and continue:"))
  end

  # The copy for one email: this extension's translated defaults, with any
  # per-instance overrides merged over them. A flavour can replace as many or
  # as few lines as it likes, e.g. in `config/jacobin.exs`:
  #
  #     config :bonfire, Bonfire.Me.Mails,
  #       confirm_email: [subject: "Dein Abo ist hiermit bestätigt", ...]
  #
  # Overrides are used as written — `mix gettext.extract` can't see strings
  # that live in config, so they never reach translators. Write them in the
  # language the instance sends, and spell out names rather than relying on
  # the `%{app_name}` interpolation the defaults use.
  defp copy(conf_key, defaults) do
    Config.get([:bonfire, __MODULE__], [])
    |> Keyword.get(conf_key, [])
    |> then(&Keyword.merge(defaults, &1))
    |> Map.new()
  end

  # Greeting line, personalised when we know the recipient's first name.
  defp greeting(first_name) when is_binary(first_name),
    do: l("Hello %{first_name},", first_name: first_name)

  defp greeting(_), do: l("Hello,")

  defp first_name(account) do
    account
    |> e(:accounted, [])
    |> List.wrap()
    |> Enum.find_value(&e(&1, :user, :profile, :name, nil))
    |> case do
      name when is_binary(name) -> name |> String.trim() |> String.split() |> List.first()
      _ -> nil
    end
  end

  @doc "Whether the full link of an email is written to the log: only while mail is sent directly (no mail backend), where it may never arrive and the log is the way to get it, and not in tests unless asked (`PHX_SERVER=yes`). With a mail backend, a live link in the logs would let whoever reads them sign in as the person it was sent to."
  def log_link? do
    Bonfire.Mailer.sending_directly?() and
      (Config.env() != :test or System.get_env("PHX_SERVER") == "yes")
  end

  defp confirm_token_email(%Account{} = account, opts) do
    confirm_token = e(account, :email, :confirm_token, nil)

    if is_binary(confirm_token) do
      app_name = Bonfire.Mailer.app_name()
      copy = opts[:copy]

      # the page the link opens: the password reset page unless the caller names another
      link_base = opts[:link_base] || url_path(Bonfire.UI.Me.ForgotPasswordController)

      url =
        (link_base <> "/" <> confirm_token)
        |> append_query(go: opts[:go], as_user: opts[:as_user])

      if log_link?(), do: warn("#{opts[:log_label]}: #{url}")

      new()
      |> subject(copy.subject)
      |> render_body(
        :confirm_action,
        branding_assigns()
        |> Map.merge(copy)
        |> Map.merge(%{
          current_account: account,
          confirm_url: url,
          app_name: app_name,
          heading: opts[:heading]
        })
      )
      |> mjmlify_html()
    else
      error(l("No confirmation token"))
    end
  end

  @doc """
  Builds a "how to get access" email for an unrecognised address in gated-login mode.

  Reuses the standard CTA-button template; `confirm_url` points to the instance's
  `external_signup_url` rather than a confirm token.
  """
  def registration_hint(signup_url) when is_binary(signup_url) and signup_url != "" do
    app_name = Bonfire.Mailer.app_name()

    new()
    |> subject("#{app_name} - #{l("How to get access")}")
    |> render_body(
      :confirm_action,
      Map.merge(branding_assigns(), %{
        app_name: app_name,
        heading: l("Get access to %{app_name}", app_name: app_name),
        intro: l("To get access, sign up via the link below."),
        cta: l("Sign up"),
        confirm_url: signup_url,
        paste_hint: l("Or paste this link into your browser:"),
        disclaimer: l("If you didn't request this, you can safely ignore this email.")
      })
    )
    |> mjmlify_html()
  end

  @doc """
  Builds the email sent to the owner of an account when someone signs up with their address: they already have an account, here is where to log in. `login_url` is the instance's login page.
  """
  def already_registered(login_url) when is_binary(login_url) do
    app_name = Bonfire.Mailer.app_name()

    new()
    |> subject("#{app_name} - #{l("You already have an account")}")
    |> render_body(
      :confirm_action,
      Map.merge(branding_assigns(), %{
        app_name: app_name,
        heading: l("You already have an account"),
        intro:
          l(
            "Someone, hopefully you, tried to sign up to %{app_name} with this email address, but you already have an account.",
            app_name: app_name
          ),
        cta: l("Log in"),
        confirm_url: login_url,
        paste_hint: l("Or paste this link into your browser:"),
        disclaimer: l("If it wasn't you, you can safely ignore this email.")
      })
    )
    |> mjmlify_html()
  end

  @doc """
  Builds the email an admin sends themselves to check that this instance can send email. Uses the template of the confirmation email, as that is the one new people need to receive.
  """
  def test_email do
    app_name = Bonfire.Mailer.app_name()

    new()
    |> subject("#{app_name} - #{l("Test email")}")
    |> render_body(
      :confirm_action,
      Map.merge(branding_assigns(), %{
        app_name: app_name,
        heading: l("Email works"),
        intro:
          l("%{app_name} can send email, so new people can confirm their address and join.",
            app_name: app_name
          ),
        cta: l("Open %{app_name}", app_name: app_name),
        confirm_url: Bonfire.Common.URIs.base_url(),
        disclaimer: l("If you didn't ask for this test, you can safely ignore this email.")
      })
    )
    |> mjmlify_html()
  end

  # Append the given params as a query string, keeping only present binary values
  # and URL-encoding them. `go` (the intended post-auth destination) and
  # `redirect_uri` (mobile deep-link) ride along in the confirm/login link.
  defp append_query(url, params) do
    query =
      params
      |> Enum.filter(fn {_k, v} -> is_binary(v) and v != "" end)
      |> Enum.map_join("&", fn {k, v} -> "#{k}=#{URI.encode_www_form(v)}" end)

    if query == "", do: url, else: url <> "?" <> query
  end

  defp mjmlify_html(%{html_body: mjml} = email) when is_binary(mjml) do
    case Mjml.to_html(mjml) do
      {:ok, html} ->
        Map.put(email, :html_body, html)

      {:error, reason} ->
        error(reason, "MJML conversion failed; keeping raw MJML in html_body")
        email
    end
  end

  defp mjmlify_html(email), do: email
end
