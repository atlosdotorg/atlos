defmodule Platform.UtilsTest do
  use ExUnit.Case, async: true

  alias Platform.Utils

  # Fragments chosen to provoke Markdown syntax, typographic replacements, links, tags and escaping
  @plain String.split("a Word 12 é Привет हिन्दी العربية 東京 . , ; : - / % + ( ) e.g. www http a.co") ++
           [" ", " ", " ", "  "]

  @fragments @plain ++
               String.split("3. 4) .. ... -- --- // :// # * _ ` ~ > < & ' = | [ ] ! { } {:") ++
               String.split("www. www.a.co http:// https://a.co mailto:a [[ABC123]] [[@user]]") ++
               String.split("<b> &amp; TM (c)") ++
               ["\"", "\\", "\n", "\n\n", "\t", "\u00A0", "\u200B", "    "]

  test "render_markdown/1 renders plain text exactly as the full Markdown pipeline would" do
    :rand.seed(:exsss, {1, 2, 3})

    for _ <- 1..4000 do
      # Shorter and more plain strings are more likely to take the fast path
      text = for(_ <- 1..:rand.uniform(6), do: Enum.random(@fragments)) |> Enum.join()
      assert Utils.render_markdown(text) == Utils._render_markdown(text), inspect(text)
    end

    for _ <- 1..4000 do
      text = "x" <> (for(_ <- 1..:rand.uniform(12), do: Enum.random(@plain)) |> Enum.join())
      assert Utils.render_markdown(text) == Utils._render_markdown(text), inspect(text)
    end
  end

  test "render_markdown/1 sanitizes HTML" do
    refute Utils.render_markdown("hi <script>alert(1)</script>") =~ "<script"
  end

  test "truncate/2" do
    assert Utils.truncate("hello", 5) == "hello"
    assert Utils.truncate("hello!", 5) == "he..."
    assert Utils.truncate("", 5) == ""
    assert Utils.truncate("ééééé", 5) == "ééééé"
    assert Utils.truncate("éééééé", 5) == "éé..."
  end
end
