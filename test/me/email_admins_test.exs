defmodule Bonfire.Me.Users.EmailAdminsTest do
  @moduledoc """
  Messages meant for whoever runs the instance (a system alert, a failed payment job) reach the admins at their own account's email address, since the instance's sender address (`MAIL_FROM`) is often a mailbox nobody reads. The system monitor falls back to that address only when no admin can be emailed.
  """
  use Bonfire.Me.DataCase, async: true
  @moduletag :backend

  import Swoosh.TestAssertions

  alias Bonfire.Me.Fake
  alias Bonfire.Me.Users
  alias Bonfire.Common.Telemetry.SystemMonitor

  setup do
    Process.put([:bonfire_mailer, Bonfire.Mailer, :mailer_behaviour], Bonfire.Mailer.Swoosh)
    Process.put([:bonfire_mailer, Bonfire.Mailer, :reply_to], "noreply@instance.local")
    :ok
  end

  defp admin! do
    account = Fake.fake_account!()
    {:ok, admin} = Users.make_admin(Fake.fake_user!(account), skip_boundary_check: true)
    {admin, account.email.email_address}
  end

  defp member_address! do
    account = Fake.fake_account!()
    Fake.fake_user!(account)
    account.email.email_address
  end

  test "each admin is emailed at their account's address, and nobody else" do
    {_, admin_address} = admin!()
    member_address!()

    assert [^admin_address] = Users.email_admins("Something needs an admin", "What happened")

    assert_email_sent(fn email ->
      assert email.to == [{"", admin_address}]
      assert email.subject == "Something needs an admin"
      assert email.text_body == "What happened"
    end)

    # the member, the only other account, got nothing
    refute_email_sent()
  end

  test "a system alert reaches the admins, not the instance's sender address" do
    {_, admin_address} = admin!()

    SystemMonitor.send_alert("disk_low : /", "5 GB free of 50 GB")

    assert_email_sent(fn email ->
      assert email.to == [{"", admin_address}]
      assert email.subject =~ "disk_low : /"
      assert email.text_body =~ "5 GB free of 50 GB"
    end)
  end

  test "a system alert goes to the instance's sender address when there is no admin to email" do
    SystemMonitor.send_alert("disk_low : /", "5 GB free of 50 GB")

    assert_email_sent(fn email ->
      assert email.to == [{"", "noreply@instance.local"}]
      assert email.subject =~ "disk_low : /"
    end)
  end
end
