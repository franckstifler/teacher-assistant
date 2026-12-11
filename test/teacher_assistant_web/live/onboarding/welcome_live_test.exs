defmodule TeacherAssistantWeb.Onboarding.WelcomeLiveTest do
  use TeacherAssistantWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  alias TeacherAssistant.TeacherFixtures

  defp fresh_conn(user \\ TeacherFixtures.user_fixture()) do
    {Phoenix.ConnTest.build_conn() |> log_in_user(user), user}
  end

  test "a user with no school is sent from /school to the choice page" do
    {conn, _user} = fresh_conn()
    assert {:error, {:live_redirect, %{to: "/welcome"}}} = live(conn, ~p"/school")

    {:ok, view, _} = live(conn, ~p"/welcome")
    assert has_element?(view, "#welcome-head")
    assert has_element?(view, "#welcome-teacher")
  end

  test "« Je dirige » leads to school creation" do
    {conn, _user} = fresh_conn()
    {:ok, view, _} = live(conn, ~p"/welcome")

    assert {:error, {:live_redirect, %{to: "/schools/new"}}} =
             view |> element("#welcome-head") |> render_click()
  end

  test "« Je suis enseignant » shows what to give the school and a WhatsApp link" do
    {conn, user} = fresh_conn()
    {:ok, view, _} = live(conn, ~p"/welcome")

    view |> element("#welcome-teacher") |> render_click()
    assert_patch(view, ~p"/welcome?as=teacher")

    assert has_element?(view, "#welcome-identity", to_string(user.email))
    assert has_element?(view, ~s(#welcome-whatsapp[href^="https://wa.me/?text="]))

    href =
      view
      |> element("#welcome-whatsapp")
      |> render()
      |> then(&Regex.run(~r/href="([^"]+)"/, &1))
      |> List.last()

    assert href =~ "Bonjour%2C%20merci"
    refute href =~ "+"
    assert has_element?(view, ~s(#welcome-teacher-create[href="/schools/new"]))
  end

  test "« J'ai été ajouté(e) » waits until the school adds them, then opens it" do
    {conn, user} = fresh_conn()
    {:ok, view, _} = live(conn, ~p"/welcome?as=teacher")

    view |> element("#welcome-check") |> render_click()
    assert has_element?(view, "#welcome-not-yet")

    TeacherFixtures.school_fixture(%{head_user: user})

    assert {:error, {:live_redirect, %{to: "/school"}}} =
             view |> element("#welcome-check") |> render_click()
  end

  test "a member of a school is sent to /school" do
    %{head_user: user} = TeacherFixtures.school_fixture()
    {conn, _user} = fresh_conn(user)
    assert {:error, {:live_redirect, %{to: "/school"}}} = live(conn, ~p"/welcome")
  end

  test "the school creation form points teachers to the choice page" do
    {conn, _user} = fresh_conn()
    {:ok, view, _} = live(conn, ~p"/schools/new")

    assert has_element?(
             view,
             ~s(#create-school-teacher-hint a[href="/welcome?as=teacher"])
           )
  end
end
