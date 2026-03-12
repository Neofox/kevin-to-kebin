defmodule KebinWeb.PageController do
  use KebinWeb, :controller

  def home(conn, _params) do
    render(conn, :home)
  end
end
