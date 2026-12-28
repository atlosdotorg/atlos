defmodule PlatformWeb.MountHelperLive do
  import Phoenix.LiveView
  import Phoenix.Component
  alias Platform.Accounts

  def on_mount(:default, _params, session, socket) do
    {:cont, socket |> attach_page_params_hook() |> attach_metadata(session)}
  end

  def on_mount(:authenticated, _params, %{"user_token" => user_token} = session, socket) do
    socket =
      socket
      |> attach_page_params_hook()
      |> attach_metadata(session)
      |> assign_new(:current_user, fn ->
        # Moving between live views doesn't make a request, so this is the only
        # place where we see that activity
        Accounts.get_user_by_session_token(user_token) |> Accounts.touch_last_seen()
      end)

    if is_nil(socket.assigns.current_user) do
      {:halt, redirect(socket, to: "/users/log_in")}
    else
      {:cont,
       socket
       |> assign(:current_user, socket.assigns.current_user)
       |> assign(:current_plan, Platform.Billing.get_user_plan(socket.assigns.current_user))}
    end
  end

  def on_mount(:admin, params, session, socket) do
    with {:cont, new_socket} <- on_mount(:authenticated, params, session, socket) do
      if Accounts.is_admin(new_socket.assigns.current_user) do
        {:cont, new_socket}
      else
        {:halt,
         redirect(socket, to: "/")
         |> put_flash(:error, "You do not have permission to access this page.")}
      end
    else
      other -> other
    end
  end

  defp attach_page_params_hook(socket) do
    attach_hook(socket, :set_page_params, :handle_params, fn
      _params, url, socket ->
        {:cont, assign(socket, path: URI.parse(url).path) |> assign(:full_width, false)}
    end)
  end

  defp attach_metadata(socket, session) do
    socket |> assign(:remote_ip, Map.get(session, :remote_ip))
  end
end
