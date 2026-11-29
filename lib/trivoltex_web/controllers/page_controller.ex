defmodule TrivoltexWeb.PageController do
  use TrivoltexWeb, :controller

  def home(conn, _params) do
    render(conn, :home)
  end
end
