defmodule ExAIS.Decoder.CorePruneGroupsTest do
  @moduledoc """
  `prune_groups/1` drops pending groups that are 30 seconds old or older. With nothing pending it
  returns the map it was given.
  """
  use ExUnit.Case, async: true

  alias ExAIS.Decoder.Core

  defp entry(seconds_old), do: %{time: DateTime.add(DateTime.utc_now(), -seconds_old), tag: %{}}

  test "nothing pending: the same map comes back" do
    for groups <- [%{}, %{"x" => %{}}, %{"x" => %{}, "y" => %{}}] do
      assert Core.prune_groups(groups) == groups
    end
  end

  test "an old group is dropped, a recent one kept, and the provider stays" do
    groups = %{"x" => %{"old" => entry(31), "new" => entry(1), "edge" => entry(30)}}
    assert %{"x" => pending} = Core.prune_groups(groups)
    assert Map.keys(pending) == ["new"]
  end

  test "a provider whose groups all expire is left with an empty map" do
    assert Core.prune_groups(%{"x" => %{"old" => entry(60)}, "y" => %{"new" => entry(0)}})
           |> Map.new(fn {k, v} -> {k, Map.keys(v)} end) ==
             %{"x" => [], "y" => ["new"]}
  end
end
