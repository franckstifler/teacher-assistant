defmodule TeacherAssistant.Academics.StrandedMarks do
  @moduledoc """
  Marks left on a class the pupil no longer belongs to (2026-12-13).

  A class change (`Enrollment.transfer/3`) moves the enrollment itself, so the pupil's
  marks stay on the old class's evaluations: no count, list or bulletin of either
  class sees them any more, while a shared (combined) course's marks page, which
  merges its classes by pupil, still shows them.

  `move/2` brings each such mark of a shared course to the evaluation of the pupil's
  new class with the same séquence and name. It is a move, not a new entry: the
  value is unchanged, so it goes past the entry lock and records no journal row. A
  copy equal to the mark the pupil already has there (typed again) is removed and
  counted as `duplicates`. A mark with nowhere to go (a course not shared with the new
  class, no evaluation of that name, or a different mark already there) stays where it
  is and is counted as `left`.
  """

  alias TeacherAssistant.Repo

  @doc """
  Moves the stranded marks of the school `workspace_id` (of `student_ids` only, or
  every pupil): `%{moved: n, duplicates: n, left: n}`. Running it again moves nothing more.
  """
  def move(workspace_id, student_ids \\ nil) do
    ids = student_ids && Enum.map(student_ids, &Ecto.UUID.dump!/1)

    %{rows: [[moved, duplicates, stranded]]} =
      Repo.query!(
        """
        WITH stranded AS (
          SELECT m.id AS mark_id, m.student_id, a.sequence_id, a.label,
                 c.combined_course_id, c.academic_year_id
          FROM marks m
          JOIN assessments a ON a.id = m.assessment_id AND a.archive_batch_id IS NULL
          JOIN teaching_contexts c ON c.id = a.teaching_context_id
          WHERE m.workspace_id = $1
            AND ($2::uuid[] IS NULL OR m.student_id = ANY($2::uuid[]))
            AND c.class_group_id IS NOT NULL
            -- Moved out of the class, not departed from it (a departure keeps the row).
            AND NOT EXISTS (SELECT 1 FROM enrollments e
                            WHERE e.student_id = m.student_id
                              AND e.class_group_id = c.class_group_id)
            AND EXISTS (SELECT 1 FROM enrollments e
                        WHERE e.student_id = m.student_id
                          AND e.academic_year_id = c.academic_year_id)
        ),
        candidates AS (
          SELECT DISTINCT ON (s.mark_id) s.mark_id, s.student_id, a2.id AS assessment_id
          FROM stranded s
          JOIN enrollments cur ON cur.student_id = s.student_id
                              AND cur.academic_year_id = s.academic_year_id
          JOIN teaching_contexts c2 ON c2.combined_course_id = s.combined_course_id
                                   AND c2.class_group_id = cur.class_group_id
          JOIN assessments a2 ON a2.teaching_context_id = c2.id
                             AND a2.sequence_id = s.sequence_id
                             AND a2.label = s.label
                             AND a2.archive_batch_id IS NULL
          WHERE s.combined_course_id IS NOT NULL
            AND NOT EXISTS (SELECT 1 FROM marks m2
                            WHERE m2.assessment_id = a2.id AND m2.student_id = s.student_id)
          ORDER BY s.mark_id, (cur.left_on IS NULL) DESC, a2.inserted_at
        ),
        -- One mark per pupil and evaluation, whatever the old classes.
        targets AS (
          SELECT DISTINCT ON (assessment_id, student_id) mark_id, assessment_id
          FROM candidates
          ORDER BY assessment_id, student_id, mark_id
        ),
        -- An old copy equal to the mark the pupil already has in the new class (typed
        -- again there) only goes stale: removed.
        duplicates AS (
          SELECT DISTINCT s.mark_id
          FROM stranded s
          JOIN marks old ON old.id = s.mark_id
          JOIN enrollments cur ON cur.student_id = s.student_id
                              AND cur.academic_year_id = s.academic_year_id
          JOIN teaching_contexts c2 ON c2.combined_course_id = s.combined_course_id
                                   AND c2.class_group_id = cur.class_group_id
          JOIN assessments a2 ON a2.teaching_context_id = c2.id
                             AND a2.sequence_id = s.sequence_id
                             AND a2.label = s.label
                             AND a2.archive_batch_id IS NULL
          JOIN marks m2 ON m2.assessment_id = a2.id AND m2.student_id = s.student_id
          WHERE s.combined_course_id IS NOT NULL
            AND m2.status = old.status
            AND m2.score IS NOT DISTINCT FROM old.score
        ),
        removed AS (
          DELETE FROM marks m USING duplicates d WHERE m.id = d.mark_id RETURNING m.id
        ),
        moved AS (
          UPDATE marks m SET assessment_id = t.assessment_id, updated_at = now()
          FROM targets t WHERE m.id = t.mark_id
          RETURNING m.id
        )
        SELECT (SELECT count(*) FROM moved), (SELECT count(*) FROM removed),
               (SELECT count(*) FROM stranded)
        """,
        [Ecto.UUID.dump!(workspace_id), ids]
      )

    %{moved: moved, duplicates: duplicates, left: stranded - moved - duplicates}
  end
end
