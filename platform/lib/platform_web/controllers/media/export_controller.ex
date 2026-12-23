defmodule PlatformWeb.ExportController do
  use PlatformWeb, :controller

  alias Platform.Exports
  alias Platform.Utils

  def download(conn, %{"id" => id}) do
    export = Exports.get_export(id)

    # Whether an export exists is only the business of whoever requested it
    if export == nil or export.user_id != conn.assigns.current_user.id do
      raise PlatformWeb.Errors.NotFound, "Export not found"
    end

    if Exports.can_download?(conn.assigns.current_user, export) do
      Platform.Auditor.log(
        :export_downloaded,
        %{export_id: export.id, type: export.type, project_id: export.project_id},
        conn
      )

      case Exports.location(export) do
        {:url, url} -> redirect(conn, external: url)
        {:file, path} -> send_download(conn, {:file, path}, filename: Exports.filename(export))
      end
    else
      conn
      |> put_flash(:error, "This export is no longer available. Please export your data again.")
      |> redirect(to: "/home")
    end
  end

  def create_backup_codes_export(conn, %{"token" => tok}) do
    with {:ok, %{:uid => uid}} <-
           Phoenix.Token.verify(PlatformWeb.Endpoint, "backup_codes_export", tok, max_age: 3600),
         true <- uid == conn.assigns.current_user.id do
      user = conn.assigns.current_user

      codes =
        user.recovery_codes
        |> Enum.map(&Utils.format_recovery_code(&1))

      path = Temp.path!(suffix: "atlos-backup-codes.txt")
      file = File.open!(path, [:write, :utf8])

      file
      |> IO.write("""
      Atlos Backup Codes

      #{1..length(codes) |> Enum.zip(codes) |> Enum.map(fn {idx, code} -> "#{idx}. #{code}" end) |> Enum.join("\n")}

      (#{user.email})

      - You can only use each code once.
      - Generate more at Account > Manage Account > Multi-factor auth
      - Generated at #{DateTime.utc_now()}
      """)

      :ok = File.close(file)
      send_download(conn, {:file, path}, filename: "atlos-backup-codes.txt")
    else
      _ -> raise PlatformWeb.Errors.Unauthorized, "Token Invalid or Not Found"
    end
  end
end
