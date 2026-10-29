-- Smoke test for tenant isolation. Run after schema-draft.sql:
--   psql -v ON_ERROR_STOP=1 -f db/schema-draft.sql -f db/isolation-test.sql
-- Every "expect error" block must raise; every count must match.

\set ON_ERROR_STOP 1
SET client_min_messages = warning;

-- ---------- seed two schools (as owner, RLS context set per school) ----------
INSERT INTO platform.school (id, code, name, lowest_class_level_id, highest_class_level_id, status) VALUES
  ('00000000-0000-0000-0000-00000000000a', 'vps', 'VPS',          4, 11, 'active'), -- Class 1..8
  ('00000000-0000-0000-0000-00000000000b', 'dps', 'Other School', 1, 13, 'active'); -- Nursery..10

INSERT INTO platform.app_user (id, phone) VALUES
  ('00000000-0000-0000-0000-0000000000f1', '+919800000001');  -- parent with kids in BOTH schools

SET app.school_id = '00000000-0000-0000-0000-00000000000a';
INSERT INTO core.school_class_level (school_id, class_level_id)
  SELECT current_setting('app.school_id')::uuid, id FROM platform.class_level WHERE id BETWEEN 4 AND 11;
INSERT INTO core.academic_year (id, school_id, name, start_date, end_date, is_current, status) VALUES
  ('00000000-0000-0000-0000-0000000000a1', current_setting('app.school_id')::uuid, '2026-27', '2026-04-01', '2027-03-31', true, 'active');
INSERT INTO core.classroom (id, school_id, academic_year_id, class_level_id, section) VALUES
  ('00000000-0000-0000-0000-0000000000a2', current_setting('app.school_id')::uuid, '00000000-0000-0000-0000-0000000000a1', 4, 'A');
INSERT INTO core.guardian (id, school_id, user_id, full_name, phone) VALUES
  ('00000000-0000-0000-0000-0000000000a3', current_setting('app.school_id')::uuid, '00000000-0000-0000-0000-0000000000f1', 'Ramesh', '+919800000001');
INSERT INTO core.student (id, school_id, admission_no, full_name, date_of_birth, gender) VALUES
  ('00000000-0000-0000-0000-0000000000a4', current_setting('app.school_id')::uuid, 'VPS-001', 'Aarav', '2020-05-01', 'male'),
  ('00000000-0000-0000-0000-0000000000a5', current_setting('app.school_id')::uuid, 'VPS-002', 'Anaya', '2020-06-01', 'female');
INSERT INTO core.student_guardian (school_id, student_id, guardian_id, relation, is_primary) VALUES
  (current_setting('app.school_id')::uuid, '00000000-0000-0000-0000-0000000000a4', '00000000-0000-0000-0000-0000000000a3', 'father', true),
  (current_setting('app.school_id')::uuid, '00000000-0000-0000-0000-0000000000a5', '00000000-0000-0000-0000-0000000000a3', 'father', true);
INSERT INTO core.enrollment (school_id, student_id, academic_year_id, classroom_id, roll_no) VALUES
  (current_setting('app.school_id')::uuid, '00000000-0000-0000-0000-0000000000a4', '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000000a2', 1);

SET app.school_id = '00000000-0000-0000-0000-00000000000b';
INSERT INTO core.school_class_level (school_id, class_level_id)
  SELECT current_setting('app.school_id')::uuid, id FROM platform.class_level WHERE id BETWEEN 1 AND 13;
INSERT INTO core.academic_year (id, school_id, name, start_date, end_date, is_current) VALUES
  ('00000000-0000-0000-0000-0000000000b1', current_setting('app.school_id')::uuid, '2026-27', '2026-04-01', '2027-03-31', true);
INSERT INTO core.classroom (id, school_id, academic_year_id, class_level_id, section) VALUES
  ('00000000-0000-0000-0000-0000000000b2', current_setting('app.school_id')::uuid, '00000000-0000-0000-0000-0000000000b1', 4, 'A');
INSERT INTO core.guardian (id, school_id, user_id, full_name, phone) VALUES
  ('00000000-0000-0000-0000-0000000000b3', current_setting('app.school_id')::uuid, '00000000-0000-0000-0000-0000000000f1', 'Ramesh', '+919800000001');
INSERT INTO core.student (id, school_id, admission_no, full_name, date_of_birth, gender) VALUES
  ('00000000-0000-0000-0000-0000000000b4', current_setting('app.school_id')::uuid, 'DPS-001', 'Kabir', '2015-01-01', 'male');

-- ---------- switch to the application role ----------
SET ROLE erp_app;

CREATE TEMP TABLE IF NOT EXISTS _check (name text, ok boolean, detail text);

-- 1. School A sees only its own students.
SET app.school_id = '00000000-0000-0000-0000-00000000000a';
INSERT INTO _check SELECT 'A sees 2 students', count(*) = 2 FROM core.student;
INSERT INTO _check SELECT 'A sees 0 rows of B', count(*) = 0 FROM core.student WHERE admission_no = 'DPS-001';

-- 2. School B sees only its own.
SET app.school_id = '00000000-0000-0000-0000-00000000000b';
INSERT INTO _check SELECT 'B sees 1 student', count(*) = 1 FROM core.student;

-- 3. No tenant context => nothing visible.
RESET app.school_id;
INSERT INTO _check SELECT 'no context sees nothing', count(*) = 0 FROM core.student;

-- 4. Sibling lookup by mobile inside school A returns both children.
SET app.school_id = '00000000-0000-0000-0000-00000000000a';
INSERT INTO _check
  SELECT 'one mobile -> 2 siblings in A', count(*) = 2
  FROM core.guardian g JOIN core.student_guardian sg ON sg.guardian_id = g.id
  WHERE g.phone = '+919800000001';

-- Helper: run a statement and record whether it was rejected.
CREATE OR REPLACE FUNCTION pg_temp.expect_error(label text, stmt text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  BEGIN
    EXECUTE stmt;
    INSERT INTO _check VALUES (label, false, 'statement succeeded');
  EXCEPTION WHEN others THEN
    INSERT INTO _check VALUES (label, true, SQLERRM);
  END;
END $$;

\o /dev/null
-- 5. School A cannot write a row tagged with school B.
SELECT pg_temp.expect_error('A cannot insert into B',
  $s$INSERT INTO core.student (school_id, admission_no, full_name, date_of_birth, gender)
     VALUES ('00000000-0000-0000-0000-00000000000b','X-1','Hacker','2015-01-01','male')$s$);

-- 6. School A runs Class 1..8 only: a Class 10 classroom is rejected.
SELECT pg_temp.expect_error('A cannot open Class 10',
  $s$INSERT INTO core.classroom (school_id, academic_year_id, class_level_id, section)
     VALUES ('00000000-0000-0000-0000-00000000000a','00000000-0000-0000-0000-0000000000a1',13,'A')$s$);

-- 7. Second enrollment for the same student in the same year is rejected.
SELECT pg_temp.expect_error('one seat per student per year',
  $s$INSERT INTO core.enrollment (school_id, student_id, academic_year_id, classroom_id, roll_no)
     VALUES ('00000000-0000-0000-0000-00000000000a','00000000-0000-0000-0000-0000000000a4',
             '00000000-0000-0000-0000-0000000000a1','00000000-0000-0000-0000-0000000000a2',2)$s$);

-- 8. Overlapping academic year in the same school is rejected.
SELECT pg_temp.expect_error('no overlapping academic years',
  $s$INSERT INTO core.academic_year (school_id, name, start_date, end_date)
     VALUES ('00000000-0000-0000-0000-00000000000a','2026-27b','2027-01-01','2027-12-31')$s$);

-- 9. Second "current" year in the same school is rejected.
SELECT pg_temp.expect_error('one current academic year',
  $s$INSERT INTO core.academic_year (school_id, name, start_date, end_date, is_current)
     VALUES ('00000000-0000-0000-0000-00000000000a','2027-28','2027-04-01','2028-03-31',true)$s$);

-- 10. A's student cannot be seated in B's classroom, even by id. FK checks
--     bypass RLS, so this is what the composite (school_id, ...) keys are for.
SELECT pg_temp.expect_error('no cross-school references',
  $s$INSERT INTO core.enrollment (school_id, student_id, academic_year_id, classroom_id, roll_no)
     VALUES ('00000000-0000-0000-0000-00000000000a','00000000-0000-0000-0000-0000000000a5',
             '00000000-0000-0000-0000-0000000000b1','00000000-0000-0000-0000-0000000000b2',1)$s$);
\o

-- 11. Updating a B row while in A's context changes nothing.
UPDATE core.student SET full_name = 'pwned' WHERE admission_no = 'DPS-001';
RESET ROLE;
SET app.school_id = '00000000-0000-0000-0000-00000000000b';
INSERT INTO _check SELECT 'cross-tenant update is a no-op', full_name = 'Kabir'
  FROM core.student WHERE admission_no = 'DPS-001';

-- ---------- report ----------
SELECT name, CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS result, detail FROM _check;
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM _check WHERE NOT ok) THEN
    RAISE EXCEPTION 'isolation test FAILED';
  END IF;
END $$;
