import Config

config :bonfire_common,
  localisation_path: "priv/localisation"

config :bonfire_me,
  templates_path: "lib"

alias Bonfire.Me.Accounts

config :bonfire_me, Accounts.Emails,
  confirm_email: [subject: "Confirm your email - Bonfire"],
  forgot_password: [subject: "Reset your password - Bonfire"]

# how long the confirm link for deleting some of one's data stays valid after the selection is made
config :bonfire_me, Bonfire.Me.SensitiveActions.DeleteData, max_age: to_timeout(hour: 1)
