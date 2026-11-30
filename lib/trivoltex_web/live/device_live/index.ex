defmodule TrivoltexWeb.DeviceLive.Index do
  use TrivoltexWeb, :live_view

  alias Trivoltex.Energy

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active_nav={:devices}>
      <.header>
        {gettext("Listing Devices")}
        <:actions>
          <.button variant="primary" navigate={~p"/devices/new"}>
            <.icon name="hero-plus" /> {gettext("New Device")}
          </.button>
        </:actions>
      </.header>

      <.table
        id="devices"
        rows={@streams.devices}
        row_click={fn {_id, device} -> JS.navigate(~p"/devices/#{device}") end}
      >
        <:col :let={{_id, device}} label={gettext("Ref")}>{device.ref}</:col>
        <:col :let={{_id, device}} label={gettext("Name")}>{device.name}</:col>
        <:col :let={{_id, device}} label={gettext("Description")}>{device.description}</:col>
        <:action :let={{_id, device}}>
          <div class="sr-only">
            <.link navigate={~p"/devices/#{device}"}>{gettext("Show")}</.link>
          </div>
          <.link navigate={~p"/devices/#{device}/edit"}>{gettext("Edit")}</.link>
        </:action>
        <:action :let={{id, device}}>
          <.link
            phx-click={JS.push("delete", value: %{id: device.id}) |> hide("##{id}")}
            data-confirm={gettext("Are you sure?")}
          >
            {gettext("Delete")}
          </.link>
        </:action>
      </.table>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, gettext("Listing Devices"))
     |> stream(:devices, list_devices())}
  end

  @impl true
  def handle_event("delete", %{"id" => id}, socket) do
    device = Energy.get_device!(id)
    {:ok, _} = Energy.delete_device(device)

    {:noreply, stream_delete(socket, :devices, device)}
  end

  defp list_devices() do
    Energy.list_devices()
  end
end
