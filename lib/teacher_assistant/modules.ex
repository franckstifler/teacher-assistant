defmodule TeacherAssistant.Modules do
  @moduledoc """
  The switchable parts of the product (operator console spec §1): which LiveViews and
  controller actions each module owns. Everything listed under `@core` is always on.
  This map is the single source for the route guard, the controller plug, the menus
  and the router coverage test.
  """
  use Gettext, backend: TeacherAssistantWeb.Gettext

  alias TeacherAssistantWeb, as: W

  @keys [:notes, :appel, :discipline, :emploi_du_temps, :frais, :photos]

  @views %{
    notes: [
      W.Teacher.RosterLive,
      W.Teacher.MarksLive,
      W.Teacher.MarksSummaryLive,
      W.Teacher.StatisticsLive,
      W.School.ResultsLive,
      W.School.SchoolResultsLive,
      W.School.ResultsLayoutLive,
      W.School.BulletinLive,
      W.School.BulletinsLive,
      W.School.CouncilsLive,
      W.School.CouncilLive,
      W.School.CorrectionsLive,
      W.School.CorrectionReviewLive,
      W.School.StaffMarksLive,
      W.School.QuickEntryLive,
      W.School.StaffMarkHistoryLive,
      W.School.SequenceTrackingLive,
      W.School.MarksBacklogLive,
      W.School.EvaluationsLive,
      W.School.CoefficientsLive,
      W.School.AppreciationsLive,
      W.School.PassageLive,
      W.School.BulletinTemplateLive
    ],
    appel: [
      W.School.MyDayLive,
      W.School.AttendanceLive,
      W.School.RollCallHistoryLive,
      W.School.RegisterLive,
      W.School.RollSheetLive,
      W.School.DayLive,
      W.School.AbsencesLive
    ],
    discipline: [
      W.School.DisciplineLive,
      W.School.AbsenceHoursLive,
      W.School.AbsenceHoursOverviewLive,
      W.School.AbsenceTotalsLive,
      W.School.ConductLive,
      W.School.SanctionsLive,
      W.School.SchoolLifeSettingsLive
    ],
    emploi_du_temps: [
      W.School.TimetableLive,
      W.School.TimetableEditorLive,
      W.School.MyTimetableLive,
      W.School.AvailabilityLive,
      W.School.RoomsLive
    ],
    frais: [
      W.School.FeesLive,
      W.School.FeeSettingsLive,
      W.School.FeesOverviewLive,
      W.School.FeeControlLive
    ],
    photos: [W.School.ClassPhotosLive, W.School.ExamPhotosLive]
  }

  @controllers %{
    {W.BulletinPrintController, :show} => :notes,
    {W.BulletinPrintController, :class} => :notes,
    {W.CouncilPrintController, :show} => :notes,
    {W.MarkSheetPrintController, :class} => :notes,
    {W.MarkSheetPrintController, :all} => :notes,
    {W.StatisticsPrintController, :show} => :notes,
    {W.EntryReportPrintController, :show} => :notes,
    {W.MarksBacklogPrintController, :show} => :notes,
    {W.ResultsSynthesisPrintController, :show} => :notes,
    {W.StudentPhotoController, :frozen} => :notes,
    {W.TimetablePrintController, :class} => :emploi_du_temps,
    {W.TimetablePrintController, :member} => :emploi_du_temps,
    {W.TimetablePrintController, :me} => :emploi_du_temps,
    {W.TimetablePrintController, :teachers} => :emploi_du_temps,
    {W.TimetablePrintController, :general} => :emploi_du_temps,
    {W.AbsenceTotalsPrintController, :show} => :discipline,
    {W.RollSheetPrintController, :class} => :appel,
    {W.RollSheetPrintController, :all} => :appel,
    {W.ReceiptPrintController, :show} => :frais,
    {W.FeePaperPrintController, :note} => :frais,
    {W.FeePaperPrintController, :warnings} => :frais,
    {W.FeePaperPrintController, :control} => :frais,
    {W.CardPrintController, :show} => :photos,
    {W.ClassListPrintController, :roster} => :core,
    {W.ClassListPrintController, :roster_all} => :core,
    {W.ClassListPrintController, :working} => :core,
    {W.ClassListPrintController, :teacher} => :notes,
    {W.ClassListPrintController, :teacher_all} => :notes,
    {W.ClassListPrintController, :marks_sheet} => :notes,
    {W.StudentPhotoController, :show} => :core,
    {W.SchoolLogoController, :show} => :core
  }

  @core [
    W.School.DashboardLive,
    W.School.CoursesLive,
    W.School.ClassesLive,
    W.School.ClassLive,
    W.School.ClassOverviewLive,
    W.School.TeachingsLive,
    W.School.StudentsLive,
    W.School.StudentLive,
    W.School.EnrollImportLive,
    W.School.MembersLive,
    W.School.MemberLive,
    W.School.SettingsLive,
    W.School.OfficialHeaderLive,
    W.School.RolesLive,
    W.School.NewYearLive,
    W.School.YearLive,
    W.School.HolidaysLive,
    W.School.AssignmentsLive,
    W.School.PeriodsLive,
    W.School.NotificationsLive,
    W.School.SuspendedLive,
    W.Onboarding.SetupWizardLive
  ]

  @by_view for {key, views} <- @views, view <- views, into: %{}, do: {view, key}

  def keys, do: @keys

  def label(:notes), do: gettext("Notes et bulletins")
  def label(:appel), do: gettext("Appel et absences")
  def label(:discipline), do: gettext("Discipline")
  def label(:emploi_du_temps), do: gettext("Emploi du temps")
  def label(:frais), do: gettext("Frais de scolarité")
  def label(:photos), do: gettext("Photos et cartes")

  @doc "The module a LiveView belongs to, `:core`, or nil when it is not a school screen."
  def module_for_view(view) do
    cond do
      key = @by_view[view] -> key
      view in @core -> :core
      true -> nil
    end
  end

  @doc "The module a school controller action belongs to, `:core`, or nil."
  def module_for_controller(controller, action), do: @controllers[{controller, action}]

  @doc "Modules a newly created school starts with (config `:new_school_modules`)."
  def new_school_default, do: Application.fetch_env!(:teacher_assistant, :new_school_modules)
end
