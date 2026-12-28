defmodule PlatformWeb.MountHelperLive do
  import Phoenix.LiveView
  import Phoenix.Component
  alias Platform.Accounts

  def on_mount(:default, _params, session, socket) do
    {:cont,
     socket
     |> attach_page_params_hook()
     |> attach_metadata(session)
     |> ignore_memoize_messages()}
  end

  def on_mount(:authenticated, _params, %{"user_token" => user_token} = session, socket) do
    socket =
      socket
      |> attach_page_params_hook()
      |> attach_metadata(session)
      |> ignore_memoize_messages()
      |> assign_new(:current_user, fn ->
        Accounts.get_user_by_session_token(user_token)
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

  # If a process is killed while it computes a memoized value, Memoize (as of 1.4.5) leaves stray
  # messages in the mailboxes of the processes that were waiting for it. When one of those is a page,
  # it would crash, as it doesn't expect the message.
  defp ignore_memoize_messages(socket) do
    attach_hook(socket, :ignore_memoize_messages, :handle_info, fn
      {pid, status}, socket when is_pid(pid) and status in [:completed, :failed] ->
        {:halt, socket}

      _message, socket ->
        {:cont, socket}
    end)
  end

  defp attach_metadata(socket, session) do
    socket |> assign(:remote_ip, Map.get(session, :remote_ip))
  end
end
