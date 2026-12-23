defmodule Platform.Exports.Storage do
  @moduledoc """
  Stores exports, which can be much larger than what fits in memory or on disk: they are uploaded while
  they're being created, a part at a time.

  Uses the same bucket as other uploads or, if there isn't one (e.g., in development), the local disk.
  """

  alias ExAws.S3

  # S3 allows up to 10,000 parts, so this allows for exports of up to 625 GB
  @part_size 64 * 1024 * 1024

  @doc """
  Stores the contents (a stream of iodata), and returns their size in bytes. If anything goes wrong,
  including while creating the contents, nothing is stored.

  If we're interrupted, the parts that we've uploaded so far are kept (and cost money) until someone calls
  `abort_upload/2`. `opts[:on_start]` is called with the ID that's needed for that.
  """
  def store!(key, contents, opts) do
    case s3_bucket() do
      nil -> store_locally!(key, contents)
      bucket -> store_in_s3!(bucket, key, contents, opts)
    end
  end

  def delete(key) do
    case s3_bucket() do
      nil ->
        with {:error, :enoent} <- File.rm(local_path(key)), do: :ok

      bucket ->
        with {:ok, _} <- S3.delete_object(bucket, key) |> ExAws.request(), do: :ok
    end
  end

  def abort_upload(key, upload_id) do
    # It might have been completed or aborted already
    if bucket = s3_bucket(),
      do: S3.abort_multipart_upload(bucket, key, upload_id) |> ExAws.request()
  end

  @doc """
  How the user can download the file: either by visiting a URL, or from a path on the local disk.
  """
  def location(key) do
    case s3_bucket() do
      nil ->
        {:file, local_path(key)}

      bucket ->
        # The user is redirected here right after we've checked that they may download the file. This is
        # valid for longer than that takes, so that they can resume the download if it's interrupted.
        {:ok, url} =
          :s3 |> ExAws.Config.new() |> S3.presigned_url(:get, bucket, key, expires_in: 3600)

        {:url, url}
    end
  end

  defp store_locally!(key, contents) do
    path = local_path(key)
    File.mkdir_p!(Path.dirname(path))
    file = File.open!(path, [:write, :raw, :delayed_write])

    try do
      size =
        Enum.reduce(contents, 0, fn chunk, size ->
          :ok = :file.write(file, chunk)
          size + IO.iodata_length(chunk)
        end)

      :ok = File.close(file)
      size
    catch
      kind, reason ->
        File.close(file)
        File.rm(path)
        :erlang.raise(kind, reason, __STACKTRACE__)
    end
  end

  # `ExAws.S3.upload` doesn't clean up after itself if creating the contents fails halfway, in which case
  # we'd be charged for the incomplete file forever.
  defp store_in_s3!(bucket, key, contents, opts) do
    options = Keyword.take(opts, [:content_type, :content_disposition])

    %{body: %{upload_id: upload_id}} =
      S3.initiate_multipart_upload(bucket, key, options) |> ExAws.request!()

    try do
      opts[:on_start].(upload_id)

      {parts, size} =
        contents
        |> in_parts()
        |> Stream.with_index(1)
        |> Enum.map_reduce(0, fn {part, number}, size ->
          %{headers: headers} =
            S3.upload_part(bucket, key, upload_id, number, part) |> ExAws.request!()

          {_, etag} = Enum.find(headers, fn {name, _} -> String.downcase(name) == "etag" end)
          {{number, etag}, size + byte_size(part)}
        end)

      # This can fail even if the status is 200, in which case there's no ETag in the response
      %{body: %{etag: <<_, _::binary>>}} =
        S3.complete_multipart_upload(bucket, key, upload_id, parts) |> ExAws.request!()

      size
    catch
      kind, reason ->
        S3.abort_multipart_upload(bucket, key, upload_id) |> ExAws.request()
        :erlang.raise(kind, reason, __STACKTRACE__)
    end
  end

  defp in_parts(contents) do
    contents
    |> Stream.chunk_while(
      {[], 0},
      fn chunk, {part, size} ->
        size = size + IO.iodata_length(chunk)
        part = [part, chunk]

        if size >= @part_size,
          do: {:cont, IO.iodata_to_binary(part), {[], 0}},
          else: {:cont, {part, size}}
      end,
      # There has to be at least one part, even if it's empty
      fn {part, _size} -> {:cont, IO.iodata_to_binary(part), nil} end
    )
  end

  defp s3_bucket() do
    if Application.get_env(:waffle, :storage) == Waffle.Storage.S3 do
      case Application.get_env(:waffle, :bucket) do
        {:system, name} -> System.fetch_env!(name)
        name -> name
      end
    end
  end

  # Not one of the directories that are publicly accessible (see `PlatformWeb.Endpoint`)
  defp local_path(key), do: Path.join([System.tmp_dir!(), "atlos-exports", key])
end
