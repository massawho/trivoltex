defmodule TrivoltexWeb.DeviceLive.Show do
  use TrivoltexWeb, :live_view

  alias Trivoltex.Energy

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active_nav={:devices}>
      <.header>
        Device {@device.id}
        <:subtitle>This is a device record from your database.</:subtitle>
        <:actions>
          <.button navigate={~p"/devices"}>
            <.icon name="hero-arrow-left" />
          </.button>
          <.button variant="primary" navigate={~p"/devices/#{@device}/edit?return_to=show"}>
            <.icon name="hero-pencil-square" /> Edit device
          </.button>
        </:actions>
      </.header>

      <.list>
        <:item title="Ref">{@device.ref}</:item>
        <:item title="Name">{@device.name}</:item>
        <:item title="Description">{@device.description}</:item>
      </.list>
    </Layouts.app>
    """
  end

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Show Device")
     |> assign(:device, Energy.get_device!(id))}
  end
end
