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

  @doc """
  Generate a reading.
  """
  def reading_fixture(attrs \\ %{}) do
    attrs = Map.new(attrs)

    {device_ref, attrs} =
      Map.pop_lazy(attrs, :device_ref, fn ->
        device_fixture().ref
      end)

    reading_attrs =
      Map.merge(
        %{
          epa: 120.5,
          epb: 120.5,
          epc: 120.5,
          ept: 120.5,
          ept_c: 120.5,
          ept_g: 120.5,
          eqa: 120.5,
          eqb: 120.5,
          eqc: 120.5,
          eqt: 120.5,
          freq: 120.5,
          iarms: 120.5,
          ibrms: 120.5,
          icrms: 120.5,
          itrms: 120.5,
          pa: 120.5,
          pb: 120.5,
          pc: 120.5,
          pfa: 120.5,
          pfb: 120.5,
          pfc: 120.5,
          pft: 120.5,
          pga: 120.5,
          pgb: 120.5,
          pgc: 120.5,
          pt: 120.5,
          qa: 120.5,
          qb: 120.5,
          qc: 120.5,
          qt: 120.5,
          sa: 120.5,
          sb: 120.5,
          sc: 120.5,
          st: 120.5,
          tpsd: 120.5,
          uarms: 120.5,
          ubrms: 120.5,
          ucrms: 120.5,
          yuaub: 120.5,
          yuauc: 120.5,
          yubuc: 120.5
        },
        attrs
      )

    {:ok, reading} = Trivoltex.Energy.create_reading(device_ref, reading_attrs)

    reading
  end
end
