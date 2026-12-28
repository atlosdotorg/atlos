defmodule Platform.Workers.ArchiverTest do
  # Not async: we replace the programs that the worker runs through the PATH environment variable.
  use Platform.DataCase, async: false

  import Platform.MaterialFixtures

  alias Platform.Material
  alias Platform.Workers.Archiver

  setup do
    dir = Path.join(System.tmp_dir!(), "archiver-test-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    path = System.get_env("PATH")
    prefix = Application.get_env(:waffle, :storage_dir_prefix)
    System.put_env("PATH", "#{dir}:#{path}")
    Application.put_env(:waffle, :storage_dir_prefix, Path.join(dir, "storage"))

    on_exit(fn ->
      System.put_env("PATH", path)

      if prefix,
        do: Application.put_env(:waffle, :storage_dir_prefix, prefix),
        else: Application.delete_env(:waffle, :storage_dir_prefix)

      File.rm_rf!(dir)
    end)

    fake(dir, "tmpreaper", "exit 0")

    {:ok, version} =
      Material.create_media_version(media_fixture(), %{
        upload_type: :direct,
        status: :pending,
        source_url: "https://example.com"
      })

    {:ok, dir: dir, version: version}
  end

  defp fake(dir, name, script) do
    path = Path.join(dir, name)
    File.write!(path, "#!/bin/sh\n" <> script)
    File.chmod!(path, 0o755)
  end

  # Called as `poetry run python archive.py --out <dir> ...`
  defp fake_archive(dir, file, metadata, status) do
    fake(dir, "poetry", """
    echo contents > "$5/#{file}"
    echo '#{Jason.encode!(metadata)}' > "$5/metadata.json"
    exit #{status}
    """)
  end

  defp artifact(file, kind),
    do: %{kind: kind, file: file, sha256: "abc", perceptual_hashes: []}

  defp archive(version) do
    {:ok, _} = Archiver.perform(%Oban.Job{args: %{"media_version_id" => version.id}})
    Material.get_media_version!(version.id)
  end

  test "keeps what was saved if the script was stopped", %{dir: dir, version: version} do
    fake_archive(dir, "page.pdf", %{artifacts: [artifact("page.pdf", "pdf")]}, 124)

    assert %{status: :complete, artifacts: [%{type: :pdf}]} = archive(version)
  end

  test "is an error if nothing was archived", %{dir: dir, version: version} do
    fake_archive(dir, "unused", %{artifacts: [], crawl_successful: false}, 0)

    assert %{status: :error, artifacts: [], metadata: %{"crawl_successful" => false}} =
             archive(version)
  end

  test "is an error if the script saved nothing", %{dir: dir, version: version} do
    fake(dir, "poetry", "exit 1")

    assert %{status: :error, artifacts: []} = archive(version)
  end

  test "keeps files that we can't make a thumbnail of", %{dir: dir, version: version} do
    fake(dir, "ffmpeg", "echo 'could not decode'; exit 1")
    fake_archive(dir, "short.mp4", %{artifacts: [artifact("short.mp4", "media")]}, 0)

    assert %{status: :complete, artifacts: [%{type: :media, id: id}]} = archive(version)

    assert [_] =
             Path.wildcard(Path.join([dir, "storage", "artifacts", id, "original-short.mp4*"]))
  end
end
