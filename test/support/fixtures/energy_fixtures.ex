defmodule Trivoltex.EnergyFixtures do
  @moduledoc """
  This module defines test helpers for creating
  entities via the `Trivoltex.Energy` context.
  """

  @doc """
  Generate a device.
  """
  def device_fixture(attrs \\ %{}) do
    random_value = System.unique_integer([:positive])

    {:ok, device} =
      attrs
      |> Enum.into(%{
        ref: "device-#{random_value}",
        name: "Name for #{random_value}",
        description: "some description"
      })
      |> Trivoltex.Energy.create_device()

    device
  end
end
