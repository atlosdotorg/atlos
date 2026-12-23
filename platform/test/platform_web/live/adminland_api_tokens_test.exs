defmodule PlatformWeb.AdminlandAPITokensTest do
  use PlatformWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Platform.APIFixtures
  import Platform.AccountsFixtures

  alias Platform.API

  setup %{conn: conn} do
    admin = admin_user_fixture()
    %{conn: log_in_user(conn, admin), admin: admin}
  end

  test "admins can create an instance-wide v2 token", %{conn: conn, admin: admin} do
    {:ok, view, _html} = live(conn, "/adminland/api/new")

    html =
      view
      |> element("#api-token-create")
      |> render_submit(%{
        "api_token" => %{
          "name" => "Archiver",
          "description" => "Archives everything",
          "permissions" => ["read", "edit"]
        }
      })

    assert [token] = Enum.filter(API.list_api_tokens(), &(&1.name == "Archiver"))
    assert html =~ token.value
    assert token.permissions == [:read, :edit]
    assert token.creator_id == admin.id
    assert is_nil(token.project_id)
    refute token.is_legacy
  end

  test "creating a token with invalid params shows an error", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/adminland/api/new")

    html =
      view
      |> element("#api-token-create")
      |> render_submit(%{"api_token" => %{"name" => "", "permissions" => ["read"]}})

    assert html =~ "can&#39;t be blank"
    assert API.list_api_tokens() == []
  end

  test "admins can deactivate instance-wide and legacy tokens", %{conn: conn} do
    tokens = [
      api_token_fixture_instance_wide_v2(),
      api_token_fixture_legacy(),
      creatorless_legacy_token_fixture()
    ]

    {:ok, view, _html} = live(conn, "/adminland/api")

    for token <- tokens do
      button = "button[phx-value-token='#{token.id}']"
      view |> element(button) |> render_click()

      refute API.get_api_token!(token.id).is_active
      refute has_element?(view, button)
    end
  end

  test "project-scoped tokens are listed but cannot be deactivated", %{conn: conn} do
    project_token = api_token_fixture()
    instance_token = api_token_fixture_instance_wide_v2()

    {:ok, view, _html} = live(conn, "/adminland/api")

    assert has_element?(view, "tr[id='#{project_token.id}']")
    refute has_element?(view, "button[phx-value-token='#{project_token.id}']")

    # Even a forged event must not deactivate a project's token.
    view
    |> element("button[phx-value-token='#{instance_token.id}']")
    |> render_click(%{"token" => project_token.id})

    assert API.get_api_token!(project_token.id).is_active
  end

  test "non-admins cannot access the page" do
    conn = log_in_user(build_conn(), user_fixture())
    assert {:error, {:redirect, _}} = live(conn, "/adminland/api")
  end
end
