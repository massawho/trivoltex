defmodule TrivoltexWeb.DeviceLive.Show do
  use TrivoltexWeb, :live_view

  alias Trivoltex.Energy

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active_nav={:devices}>
      <.header>
        {gettext("Device %{id}", id: @device.id)}
        <:subtitle>{gettext("This is a device record from your database.")}</:subtitle>
        <:actions>
          <.button navigate={~p"/devices"} aria-label={gettext("Back to devices")}>
            <.icon name="hero-arrow-left" />
          </.button>
          <.button variant="primary" navigate={~p"/devices/#{@device}/edit?return_to=show"}>
            <.icon name="hero-pencil-square" /> {gettext("Edit device")}
          </.button>
        </:actions>
      </.header>

      <.list>
        <:item title={gettext("Ref")}>{@device.ref}</:item>
        <:item title={gettext("Name")}>{@device.name}</:item>
        <:item title={gettext("Meter Role")}>{role_label(@device.role)}</:item>
        <:item title={gettext("Submeter of")}>
          {if(@device.parent_device,
            do: "#{@device.parent_device.name} (#{@device.parent_device.ref})",
            else: gettext("Independent circuit")
          )}
        </:item>
        <:item title={gettext("Overview")}>
          {if(@device.include_in_overview, do: gettext("Included"), else: gettext("Excluded"))}
        </:item>
        <:item title={gettext("Description")}>{@device.description}</:item>
      </.list>
    </Layouts.app>
    """
  end

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, gettext("Show Device"))
     |> assign(:device, Energy.get_device_with_parent!(id))}
  end

  defp role_label(:bidirectional), do: gettext("Bidirectional (Grid Entrance)")
  defp role_label(:generation), do: gettext("Generation (Inverter Output)")
  defp role_label(:consumption), do: gettext("Consumption (Load Circuit)")
  defp role_label(_), do: gettext("Auto-detect from readings")
end
