defmodule Dims.ParserTest do
  use ExUnit.Case, async: true

  alias Dims.Parser

  test "png" do
    png =
      <<0x89, "PNG\r\n", 0x1A, 0x0A>> <>
        <<13::big-32>> <> "IHDR" <> <<800::big-32, 1200::big-32>> <> <<0, 0, 0, 0, 0>>

    assert Parser.parse(png) == %{width: 800, height: 1200}
  end

  test "gif" do
    assert Parser.parse("GIF89a" <> <<800::little-16, 600::little-16, 0>>) ==
             %{width: 800, height: 600}

    assert Parser.parse("GIF87a" <> <<64::little-16, 64::little-16, 0>>) ==
             %{width: 64, height: 64}
  end

  test "jpeg skips segments to the SOF marker" do
    jpeg =
      <<0xFF, 0xD8>> <>
        <<0xFF, 0xE0, 0x00, 0x04, 0x00, 0x00>> <>
        <<0xFF, 0xC0, 0x00, 0x11, 8, 1200::big-16, 800::big-16>>

    assert Parser.parse(jpeg) == %{width: 800, height: 1200}
  end

  test "jpeg progressive (SOF2)" do
    jpeg = <<0xFF, 0xD8, 0xFF, 0xC2, 0x00, 0x11, 8, 20::big-16, 10::big-16>>
    assert Parser.parse(jpeg) == %{width: 10, height: 20}
  end

  test "webp vp8 lossy" do
    webp =
      "RIFF" <> <<100::little-32>> <> "WEBP" <>
        "VP8 " <> <<50::little-32>> <> <<0, 0, 0>> <>
        <<0x9D, 0x01, 0x2A, 800::little-16, 600::little-16>>

    assert Parser.parse(webp) == %{width: 800, height: 600}
  end

  test "webp vp8l lossless" do
    # w-1 = 799, h-1 = 599, bit-packed across 4 bytes
    webp =
      "RIFF" <> <<100::little-32>> <> "WEBP" <>
        "VP8L" <> <<50::little-32>> <> <<0x2F, 0x1F, 0xC3, 0x95, 0x00>>

    assert Parser.parse(webp) == %{width: 800, height: 600}
  end

  test "webp vp8x extended" do
    webp =
      "RIFF" <> <<100::little-32>> <> "WEBP" <>
        "VP8X" <> <<10::little-32>> <> <<0, 0, 0, 0>> <>
        <<799::little-24, 1199::little-24>>

    assert Parser.parse(webp) == %{width: 800, height: 1200}
  end

  test "unknown bytes" do
    assert Parser.parse("not an image") == nil
    assert Parser.parse(<<>>) == nil
  end
end
