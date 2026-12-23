defmodule PlatformWeb.HTTPDownload do
  @moduledoc """
  Downloads files without holding all of their contents in memory.
  """

  # How long to wait for (more of) the file
  @timeout 60_000
  @attempts 4

  @doc """
  Downloads a file to the given path. Tries a few times, continuing where we were interrupted.
  """
  def to_file(url, path) do
    File.rm(path)
    download(url, path, 1)
  end

  defp download(url, path, attempt) do
    case request(url, path) do
      :ok ->
        :ok

      {:error, reason} when attempt == @attempts or reason in [{:status, 404}, {:status, 410}] ->
        {:error, reason}

      {:error, _} ->
        Process.sleep(attempt * 500)
        download(url, path, attempt + 1)
    end
  end

  defp request(url, path) do
    offset =
      case File.stat(path) do
        {:ok, %{size: size}} -> size
        {:error, _} -> 0
      end

    headers = if offset > 0, do: [{"Range", "bytes=#{offset}-"}], else: []

    options = [
      stream_to: self(),
      async: :once,
      recv_timeout: @timeout,
      hackney: [pool: :downloads]
    ]

    with {:ok, %{id: id} = ref} <- HTTPoison.get(url, headers, options) do
      try do
        case next(ref) do
          {:status, 206} when offset > 0 ->
            File.open!(path, [:append, :raw], &receive_body(ref, &1))

          {:status, 200} ->
            File.open!(path, [:write, :raw], &receive_body(ref, &1))

          {:status, code} ->
            {:error, {:status, code}}

          {:error, reason} ->
            {:error, reason}
        end
      after
        # Closes the connection, unless we've received everything
        with {:ok, _} <- :hackney.stop_async(id), do: :hackney.close(id)
      end
    end
  end

  defp receive_body(ref, file) do
    {:ok, _} = HTTPoison.stream_next(ref)

    case next(ref) do
      {:chunk, chunk} ->
        :ok = :file.write(file, chunk)
        receive_body(ref, file)

      :headers ->
        receive_body(ref, file)

      :done ->
        :ok

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp next(%{id: id}) do
    receive do
      %HTTPoison.AsyncStatus{code: code, id: ^id} -> {:status, code}
      %HTTPoison.AsyncHeaders{id: ^id} -> :headers
      %HTTPoison.AsyncChunk{chunk: chunk, id: ^id} -> {:chunk, chunk}
      %HTTPoison.AsyncEnd{id: ^id} -> :done
      %HTTPoison.Error{reason: reason, id: ^id} -> {:error, reason}
    after
      # The connection reports timeouts itself, unless its process is gone
      @timeout * 2 -> {:error, :timeout}
    end
  end
end
