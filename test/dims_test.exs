defmodule DimsTest do
  use ExUnit.Case, async: true

  test "fill_missing_with_median backfills failures with sibling medians" do
    probed = [
      %{url: "a", width: 800, height: 1200},
      %{url: "b", width: nil, height: nil},
      %{url: "c", width: 820, height: 1180},
      %{url: "d", width: 810, height: 1210}
    ]

    [_, b, _, _] = Dims.fill_missing_with_median(probed)
    assert b.width in [800, 810, 820]
    assert b.height in [1180, 1200, 1210]
  end

  test "fill_missing_with_median leaves all-nil lists untouched" do
    probed = [%{url: "a", width: nil, height: nil}]
    assert Dims.fill_missing_with_median(probed) == probed
  end

  test "cache stores and returns values" do
    key = {:test, System.unique_integer()}
    assert Dims.Cache.fetch(key, 60_000, fn -> %{width: 1, height: 2} end) == %{width: 1, height: 2}
    # Second fetch must not re-run the fun.
    assert Dims.Cache.fetch(key, 60_000, fn -> flunk("fun re-ran") end) == %{width: 1, height: 2}
  end

  test "cache does not store nil results" do
    key = {:test, System.unique_integer()}
    assert Dims.Cache.fetch(key, 60_000, fn -> nil end) == nil
    assert Dims.Cache.fetch(key, 60_000, fn -> %{width: 3, height: 4} end) == %{width: 3, height: 4}
  end
end
