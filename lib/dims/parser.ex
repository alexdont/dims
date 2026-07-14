defmodule Dims.Parser do
  @moduledoc """
  Parses image dimensions out of raw leading bytes. Pure functions —
  no I/O — so they're directly testable and usable on bytes you
  already have (an upload's first chunk, a cached header, …).

  Supported: JPEG (all SOFn markers), PNG, WebP (VP8 / VP8L / VP8X),
  GIF (87a/89a).
  """

  import Bitwise

  @doc """
  Parse dimensions from the leading bytes of an image file.

  Returns `%{width: w, height: h}` or `nil` when the format is
  unrecognized or the size fields lie beyond the provided bytes.
  """
  @spec parse(binary) :: %{width: pos_integer, height: pos_integer} | nil
  def parse(<<0xFF, 0xD8, _::binary>> = data), do: parse_jpeg(data)
  def parse(<<0x89, "PNG\r\n", 0x1A, 0x0A, _::binary>> = data), do: parse_png(data)
  def parse(<<"RIFF", _::binary-size(4), "WEBP", _::binary>> = data), do: parse_webp(data)
  def parse(<<"GIF87a", _::binary>> = data), do: parse_gif(data)
  def parse(<<"GIF89a", _::binary>> = data), do: parse_gif(data)
  def parse(_), do: nil

  # ── PNG: IHDR chunk at byte 16, 4-byte BE width + 4-byte BE height ──

  defp parse_png(<<_::binary-size(16), width::big-unsigned-32, height::big-unsigned-32, _::binary>>)
       when width > 0 and height > 0 do
    %{width: width, height: height}
  end

  defp parse_png(_), do: nil

  # ── GIF: logical screen descriptor right after the signature ──

  defp parse_gif(<<_::binary-size(6), width::little-unsigned-16, height::little-unsigned-16, _::binary>>)
       when width > 0 and height > 0 do
    %{width: width, height: height}
  end

  defp parse_gif(_), do: nil

  # ── JPEG: scan for SOFn markers, read 16-bit height / 16-bit width ──

  @sof_markers [
    0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7,
    0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF
  ]

  defp parse_jpeg(<<0xFF, 0xD8, rest::binary>>), do: scan_jpeg(rest)

  defp scan_jpeg(<<0xFF, marker, _len::16, _precision, h::16, w::16, _::binary>>)
       when marker in @sof_markers and w > 0 and h > 0 do
    %{width: w, height: h}
  end

  # Skip segment: marker byte + 16-bit length (length includes itself)
  defp scan_jpeg(<<0xFF, marker, length::16, rest::binary>>)
       when marker != 0x00 and marker != 0xFF do
    skip = length - 2

    case rest do
      <<_::binary-size(skip), tail::binary>> -> scan_jpeg(tail)
      _ -> nil
    end
  end

  # Skip 0xFF padding or stuffing bytes
  defp scan_jpeg(<<0xFF, rest::binary>>), do: scan_jpeg(rest)
  defp scan_jpeg(_), do: nil

  # ── WebP: RIFF container, dispatch on chunk type ──

  defp parse_webp(<<"RIFF", _::binary-size(4), "WEBP", rest::binary>>), do: parse_webp_chunks(rest)

  # VP8 (lossy): frame tag, then width and height (14 bits each, little-endian)
  defp parse_webp_chunks(<<"VP8 ", _size::little-unsigned-32, _tag::binary-size(3),
                           0x9D, 0x01, 0x2A, w::little-unsigned-16, h::little-unsigned-16, _::binary>>) do
    %{width: band(w, 0x3FFF), height: band(h, 0x3FFF)}
  end

  # VP8L (lossless): signature 0x2F, then 14-bit w-1 / h-1 bit-packed
  defp parse_webp_chunks(<<"VP8L", _size::little-unsigned-32, 0x2F, b1, b2, b3, b4, _::binary>>) do
    w = bor(b1, bsl(band(b2, 0x3F), 8)) + 1

    h =
      (b2 |> bsr(6) |> bor(bsl(b3, 2)) |> bor(bsl(band(b4, 0x0F), 10))) + 1

    %{width: w, height: h}
  end

  # VP8X (extended): flags, then 24-bit LE canvas w-1 / h-1
  defp parse_webp_chunks(<<"VP8X", _size::little-unsigned-32, _flags::binary-size(4),
                           w_minus_one::little-unsigned-24, h_minus_one::little-unsigned-24, _::binary>>) do
    %{width: w_minus_one + 1, height: h_minus_one + 1}
  end

  defp parse_webp_chunks(_), do: nil
end
