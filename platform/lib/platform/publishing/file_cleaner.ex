defmodule Platform.Publishing.FileCleaner do
  @moduledoc """
  Makes the copies of media that go on a published site.

  Photos and videos carry hidden details, such as where they were taken, on what
  device, and by whom. A copy is only made by a tool that leaves those behind.
  If it fails, the result is an error and never the original file.
  """

  @max_width 2400
  @thumbnail_width 640

  @doc """
  The extension that a published file of this kind has.
  """
  def extension(:image, "image/gif"), do: ".gif"
  def extension(:image, _), do: ".jpg"
  def extension(:video, "video/webm"), do: ".webm"
  def extension(:video, _), do: ".mp4"
  def extension(:audio, "audio/" <> type) when type in ["ogg", "opus"], do: ".ogg"
  def extension(:audio, "audio/" <> type) when type in ["wav", "x-wav", "wave"], do: ".wav"
  def extension(:audio, "audio/" <> type) when type in ["mp4", "x-m4a", "aac"], do: ".m4a"
  def extension(:audio, _), do: ".mp3"
  def extension(:document, _), do: ".pdf"

  @doc """
  Writes a clean copy of `input` to `output`, whose extension must come from
  `extension/2`. Returns `:ok` or `:error`.
  """
  def clean(:image, input, output) do
    with {:ok, format} <- image_format(input) do
      args =
        if Path.extname(output) == ".gif" and format == :gif do
          ["-strip"]
        else
          ["-auto-orient", "-background", "white", "-flatten"] ++
            ["-resize", "#{@max_width}x>", "-strip", "-quality", "86"]
        end

      frame = if "-flatten" in args, do: "[0]", else: ""
      convert(["#{format}:#{input}#{frame}"] ++ args ++ [output], output)
    end
  end

  def clean(:video, input, output) do
    args = ["-map", "0:v:0", "-map", "0:a:0?"] ++ no_metadata()
    copy = ffmpeg(input, args ++ ["-c", "copy"] ++ faststart(output), output)

    # Not everything fits in the format that browsers play
    if copy == :ok or Path.extname(output) != ".mp4" do
      copy
    else
      codecs = ["-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "22", "-c:a", "aac"]
      even = ["-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2"]
      ffmpeg(input, args ++ codecs ++ even ++ faststart(output), output)
    end
  end

  def clean(:audio, input, output),
    do: ffmpeg(input, ["-map", "0:a:0"] ++ no_metadata() ++ ["-c", "copy"], output)

  # Only pages that Atlos saved, or documents from the public web
  def clean(:document, input, output) do
    case File.open(input, [:read, :binary], &IO.binread(&1, 5)) do
      {:ok, "%PDF-"} -> File.cp(input, output)
      _ -> :error
    end
  end

  @doc """
  Writes a clean copy of a logo or header image into `dir`, and returns
  `{:ok, path}` or `:error`. Unlike photos, it keeps what is see-through.
  """
  def header_image(input, dir, name) do
    with {:ok, format} <- image_format(input) do
      output = Path.join(dir, name <> if(format == :jpeg, do: ".jpg", else: ".png"))

      args =
        ["#{format}:#{input}[0]", "-auto-orient", "-resize", "#{@max_width}x1200>"] ++
          ["-strip", "-quality", "90", output]

      with :ok <- convert(args, output), do: {:ok, output}
    end
  end

  @doc """
  Writes a small JPEG of an image or video to `output`. Returns `:ok` or `:error`.
  """
  def thumbnail(:image, input, output) do
    with {:ok, format} <- image_format(input) do
      convert(
        ["#{format}:#{input}[0]", "-auto-orient", "-background", "white", "-flatten"] ++
          ["-resize", "#{@thumbnail_width}x>"] ++
          ["-gravity", "north", "-crop", "#{@thumbnail_width}x800+0+0", "+repage"] ++
          ["-strip", "-quality", "78", output],
        output
      )
    end
  end

  def thumbnail(:video, input, output) do
    args = ["-frames:v", "1", "-vf", "scale='min(#{@thumbnail_width},iw)':-2"] ++ no_metadata()

    # Videos can be shorter than a second
    with :error <- ffmpeg(input, ["-ss", "1"] ++ args, output),
         do: ffmpeg(input, args, output)
  end

  defp no_metadata(),
    do: ["-map_metadata", "-1", "-map_chapters", "-1", "-fflags", "+bitexact"]

  defp faststart(output),
    do: if(Path.extname(output) == ".mp4", do: ["-movflags", "+faststart"], else: [])

  defp convert(args, output), do: run("convert", args, output)

  defp ffmpeg(input, args, output) do
    # Playlist formats can make ffmpeg read other files, so it isn't left to
    # guess the format either.
    with {:ok, format} <- container_format(input) do
      run(
        "ffmpeg",
        ["-nostdin", "-loglevel", "error", "-y", "-f", format, "-i", input] ++ args ++ [output],
        output
      )
    end
  end

  # `timeout` stops one broken file from holding up the whole export
  defp run(command, args, output) do
    case System.cmd("timeout", ["600", command | args], stderr_to_stdout: true) do
      {_, 0} ->
        if match?({:ok, %{size: size}} when size > 0, File.stat(output)), do: :ok, else: :error

      _ ->
        :error
    end
  end

  # ImageMagick can do far more than read photos, so it is told which format to
  # expect, and only these are allowed. We go by what the file contains, because
  # names and stored types can be wrong.
  defp image_format(path) do
    format =
      case header(path) do
        <<0xFF, 0xD8, 0xFF, _::binary>> ->
          :jpeg

        <<0x89, "PNG", _::binary>> ->
          :png

        <<"GIF8", _::binary>> ->
          :gif

        <<"RIFF", _::binary-size(4), "WEBP", _::binary>> ->
          :webp

        <<"BM", _::binary>> ->
          :bmp

        <<"II*", 0, _::binary>> ->
          :tiff

        <<"MM", 0, "*", _::binary>> ->
          :tiff

        <<_::binary-size(4), "ftypavi", _::binary>> ->
          :avif

        <<_::binary-size(4), "ftyp", brand::binary-size(4), _::binary>>
        when brand in ["heic", "heix", "mif1", "msf1"] ->
          :heic

        _ ->
          nil
      end

    if format, do: {:ok, format}, else: :error
  end

  defp container_format(path) do
    case header(path) do
      <<_::binary-size(4), type::binary-size(4), _::binary>>
      when type in ["ftyp", "moov", "mdat", "wide", "free", "skip"] ->
        {:ok, "mov"}

      <<0x1A, 0x45, 0xDF, 0xA3, _::binary>> ->
        {:ok, "matroska"}

      <<"RIFF", _::binary-size(4), "AVI ", _::binary>> ->
        {:ok, "avi"}

      <<"RIFF", _::binary-size(4), "WAVE", _::binary>> ->
        {:ok, "wav"}

      <<"OggS", _::binary>> ->
        {:ok, "ogg"}

      <<"ID3", _::binary>> ->
        {:ok, "mp3"}

      <<"FLV", _::binary>> ->
        {:ok, "flv"}

      <<0x47, _::binary>> ->
        {:ok, "mpegts"}

      <<0xFF, second, _::binary>> when second in [0xFB, 0xF3, 0xF2, 0xFA] ->
        {:ok, "mp3"}

      <<0xFF, second, _::binary>> when second in [0xF1, 0xF9] ->
        {:ok, "aac"}

      _ ->
        :error
    end
  end

  defp header(path) do
    case File.open(path, [:read, :binary], &IO.binread(&1, 16)) do
      {:ok, header} when is_binary(header) -> header
      _ -> ""
    end
  end
end
