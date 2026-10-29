-- =============================================================================
-- School ERP – Core schema (DRAFT v0.1, for design review)
-- PostgreSQL 16
--
-- Two Postgres schemas:
--   platform  – global data shared by every school (tenant registry, login
--               identities, the preset class ladder). Not tenant-scoped.
--   core      – the "shared kernel" every module builds on: students,
--               guardians, staff, academic years, classrooms, enrollments.
--               EVERY row carries school_id and is protected by Row Level
--               Security.
--
-- Isolation is enforced in three layers:
--   1. RLS: the app connects as role erp_app and runs
--      SET LOCAL app.school_id = '<uuid>' per request/transaction; policies
--      hide every row of other schools.
--   2. Composite foreign keys (school_id, id): a row can only point at rows
--      of the SAME school, even if application code has a bug.
--   3. The app never receives a school_id from the client body; it comes from
--      the verified access token.
--
-- Future modules (fees, attendance, exams, analytics) get their own schema
-- and reference core tables only by (school_id, id).
-- =============================================================================

CREATE EXTENSION IF NOT EXISTS citext;
CREATE EXTENSION IF NOT EXISTS btree_gist;  -- for non-overlapping academic years

CREATE SCHEMA IF NOT EXISTS platform;
CREATE SCHEMA IF NOT EXISTS core;

-- Returns the school of the current request, or NULL when not set.
CREATE OR REPLACE FUNCTION core.current_school_id() RETURNS uuid
LANGUAGE sql STABLE AS $$
  SELECT nullif(current_setting('app.school_id', true), '')::uuid
$$;

CREATE OR REPLACE FUNCTION core.touch_updated_at() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  NEW.updated_at := now();
  RETURN NEW;
END $$;

-- =============================================================================
-- PLATFORM (global)
-- =============================================================================

-- Preset class ladder. Seeded by the platform, read-only for schools.
CREATE TABLE platform.class_level (
  id          smallint PRIMARY KEY,
  code        text     NOT NULL UNIQUE,        -- 'NUR','LKG','UKG','G1'..'G12'
  name        text     NOT NULL,               -- 'Nursery', 'Class 1'
  sequence    smallint NOT NULL UNIQUE,        -- promotion order
  stage       text     NOT NULL CHECK (stage IN
                ('pre_primary','primary','middle','secondary','senior_secondary'))
);

INSERT INTO platform.class_level (id, code, name, sequence, stage) VALUES
  ( 1,'NUR','Nursery',   1,'pre_primary'),
  ( 2,'LKG','LKG',       2,'pre_primary'),
  ( 3,'UKG','UKG',       3,'pre_primary'),
  ( 4,'G1', 'Class 1',   4,'primary'),
  ( 5,'G2', 'Class 2',   5,'primary'),
  ( 6,'G3', 'Class 3',   6,'primary'),
  ( 7,'G4', 'Class 4',   7,'primary'),
  ( 8,'G5', 'Class 5',   8,'primary'),
  ( 9,'G6', 'Class 6',   9,'middle'),
  (10,'G7', 'Class 7',  10,'middle'),
  (11,'G8', 'Class 8',  11,'middle'),
  (12,'G9', 'Class 9',  12,'secondary'),
  (13,'G10','Class 10', 13,'secondary'),
  (14,'G11','Class 11', 14,'senior_secondary'),
  (15,'G12','Class 12', 15,'senior_secondary');

-- The tenant. One row per school running on the platform.
CREATE TABLE platform.school (
  id                     uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  code                   citext   NOT NULL UNIQUE,       -- short slug, e.g. 'vps'
  name                   text     NOT NULL,
  board                  text,                           -- CBSE / ICSE / State
  affiliation_no         text,
  phone                  text,
  email                  citext,
  address                jsonb    NOT NULL DEFAULT '{}',
  timezone               text     NOT NULL DEFAULT 'Asia/Kolkata',
  lowest_class_level_id  smallint NOT NULL REFERENCES platform.class_level(id),
  highest_class_level_id smallint NOT NULL REFERENCES platform.class_level(id),
  status                 text     NOT NULL DEFAULT 'onboarding'
                           CHECK (status IN ('onboarding','active','suspended','archived')),
  settings               jsonb    NOT NULL DEFAULT '{}',
  created_at             timestamptz NOT NULL DEFAULT now(),
  updated_at             timestamptz NOT NULL DEFAULT now(),
  CHECK (lowest_class_level_id <= highest_class_level_id)  -- ids follow sequence
);

-- One login identity per human, keyed by mobile number. A parent with
-- children in two schools on the platform still has ONE account.
CREATE TABLE platform.app_user (
  id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  phone              text   NOT NULL UNIQUE CHECK (phone ~ '^\+[1-9][0-9]{7,14}$'), -- E.164
  phone_verified_at  timestamptz,
  email              citext UNIQUE,
  password_hash      text,                       -- NULL => OTP-only login
  is_platform_admin  boolean NOT NULL DEFAULT false,
  status             text NOT NULL DEFAULT 'active'
                       CHECK (status IN ('active','locked','disabled')),
  last_login_at      timestamptz,
  created_at         timestamptz NOT NULL DEFAULT now(),
  updated_at         timestamptz NOT NULL DEFAULT now()
);

-- Refresh tokens (revocable sessions). Access tokens are short-lived JWTs.
CREATE TABLE platform.auth_session (
  id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id             uuid NOT NULL REFERENCES platform.app_user(id) ON DELETE CASCADE,
  school_id           uuid REFERENCES platform.school(id),   -- school chosen at login
  refresh_token_hash  text NOT NULL UNIQUE,
  device              jsonb NOT NULL DEFAULT '{}',
  expires_at          timestamptz NOT NULL,
  revoked_at          timestamptz,
  created_at          timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ON platform.auth_session (user_id) WHERE revoked_at IS NULL;

-- =============================================================================
-- CORE (tenant-scoped; every table has school_id + RLS)
-- =============================================================================

-- Which preset classes this school runs (generated from the school's
-- lowest..highest range). Classrooms can only be created for these.
CREATE TABLE core.school_class_level (
  school_id       uuid     NOT NULL REFERENCES platform.school(id),
  class_level_id  smallint NOT NULL REFERENCES platform.class_level(id),
  is_active       boolean  NOT NULL DEFAULT true,
  PRIMARY KEY (school_id, class_level_id)
);

-- Who can do what in which school. Profiles (staff / guardian / student)
-- hold the details; this table holds the grant.
CREATE TABLE core.school_member (
  school_id   uuid NOT NULL REFERENCES platform.school(id),
  user_id     uuid NOT NULL REFERENCES platform.app_user(id),
  role        text NOT NULL CHECK (role IN
                ('owner','admin','accountant','teacher','staff','parent','student')),
  status      text NOT NULL DEFAULT 'active' CHECK (status IN ('active','revoked')),
  created_at  timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (school_id, user_id, role)
);
CREATE INDEX ON core.school_member (user_id);

-- Academic year (the old "session"). Exactly one current year per school,
-- and years of one school may not overlap.
CREATE TABLE core.academic_year (
  id          uuid NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  school_id   uuid NOT NULL REFERENCES platform.school(id),
  name        text NOT NULL,                     -- '2026-27'
  start_date  date NOT NULL,
  end_date    date NOT NULL,
  status      text NOT NULL DEFAULT 'planned'
                CHECK (status IN ('planned','active','closed')),
  is_current  boolean NOT NULL DEFAULT false,
  created_at  timestamptz NOT NULL DEFAULT now(),
  CHECK (start_date < end_date),
  UNIQUE (school_id, id),
  UNIQUE (school_id, name),
  EXCLUDE USING gist (school_id WITH =, daterange(start_date, end_date, '[]') WITH &&)
);
CREATE UNIQUE INDEX academic_year_one_current
  ON core.academic_year (school_id) WHERE is_current;

-- Classroom = one section of one class in one academic year of one school.
-- e.g. VPS / 2026-27 / Class 1 / Section A.
CREATE TABLE core.classroom (
  id                uuid NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  school_id         uuid NOT NULL,
  academic_year_id  uuid NOT NULL,
  class_level_id    smallint NOT NULL,
  section           text NOT NULL,                -- 'A', 'B', 'Rose'
  medium            text NOT NULL DEFAULT 'english',
  stream            text,                         -- 11/12 only: science/commerce/arts
  capacity          smallint,
  room_label        text,
  status            text NOT NULL DEFAULT 'active' CHECK (status IN ('active','archived')),
  created_at        timestamptz NOT NULL DEFAULT now(),
  UNIQUE (school_id, id),
  UNIQUE (school_id, academic_year_id, id),
  UNIQUE (school_id, academic_year_id, class_level_id, section),
  FOREIGN KEY (school_id, academic_year_id) REFERENCES core.academic_year (school_id, id),
  -- only classes the school actually offers:
  FOREIGN KEY (school_id, class_level_id)
    REFERENCES core.school_class_level (school_id, class_level_id)
);

-- Parent / guardian profile within a school. Linked to a login (app_user)
-- through the mobile number.
CREATE TABLE core.guardian (
  id          uuid NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  school_id   uuid NOT NULL REFERENCES platform.school(id),
  user_id     uuid REFERENCES platform.app_user(id),
  full_name   text NOT NULL,
  phone       text NOT NULL CHECK (phone ~ '^\+[1-9][0-9]{7,14}$'),
  alt_phone   text,
  email       citext,
  occupation  text,
  address     jsonb NOT NULL DEFAULT '{}',
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now(),
  UNIQUE (school_id, id),
  UNIQUE (school_id, phone)
);

-- Student master profile: who the child is. No class / section / roll no
-- here – that lives on enrollment and changes every year.
CREATE TABLE core.student (
  id              uuid NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  school_id       uuid NOT NULL REFERENCES platform.school(id),
  admission_no    text NOT NULL,
  user_id         uuid REFERENCES platform.app_user(id),  -- optional own login (older students)
  full_name       text NOT NULL,
  date_of_birth   date NOT NULL,
  gender          text NOT NULL CHECK (gender IN ('male','female','other')),
  blood_group     text,
  photo_url       text,
  address         jsonb NOT NULL DEFAULT '{}',
  admission_date  date NOT NULL DEFAULT current_date,
  status          text NOT NULL DEFAULT 'active' CHECK (status IN
                    ('active','inactive','transferred_out','passed_out','dropped')),
  extra           jsonb NOT NULL DEFAULT '{}',    -- school-specific fields
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  UNIQUE (school_id, id),
  UNIQUE (school_id, admission_no)
);

-- Student <-> guardian (many-to-many). Siblings share a guardian row, so one
-- mobile number reaches all children.
CREATE TABLE core.student_guardian (
  school_id    uuid NOT NULL,
  student_id   uuid NOT NULL,
  guardian_id  uuid NOT NULL,
  relation     text NOT NULL CHECK (relation IN ('father','mother','guardian','other')),
  is_primary   boolean NOT NULL DEFAULT false,   -- default contact & app login
  created_at   timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (school_id, student_id, guardian_id),
  FOREIGN KEY (school_id, student_id)  REFERENCES core.student  (school_id, id) ON DELETE CASCADE,
  FOREIGN KEY (school_id, guardian_id) REFERENCES core.guardian (school_id, id) ON DELETE CASCADE
);
CREATE UNIQUE INDEX student_one_primary_guardian
  ON core.student_guardian (school_id, student_id) WHERE is_primary;
CREATE INDEX ON core.student_guardian (school_id, guardian_id);

-- A student's seat in a classroom for one academic year.
CREATE TABLE core.enrollment (
  id                      uuid NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  school_id               uuid NOT NULL,
  student_id              uuid NOT NULL,
  academic_year_id        uuid NOT NULL,
  classroom_id            uuid NOT NULL,
  roll_no                 integer,
  status                  text NOT NULL DEFAULT 'active' CHECK (status IN
                            ('active','promoted','detained','transferred_out',
                             'passed_out','dropped')),
  joined_on               date NOT NULL DEFAULT current_date,
  left_on                 date,
  previous_enrollment_id  uuid,
  created_at              timestamptz NOT NULL DEFAULT now(),
  updated_at              timestamptz NOT NULL DEFAULT now(),
  UNIQUE (school_id, id),
  UNIQUE (student_id, academic_year_id),            -- one seat per student per year
  UNIQUE (classroom_id, roll_no),
  FOREIGN KEY (school_id, student_id) REFERENCES core.student (school_id, id),
  -- classroom must belong to the same school AND the same academic year:
  FOREIGN KEY (school_id, academic_year_id, classroom_id)
    REFERENCES core.classroom (school_id, academic_year_id, id),
  FOREIGN KEY (school_id, previous_enrollment_id) REFERENCES core.enrollment (school_id, id)
);
CREATE INDEX ON core.enrollment (school_id, classroom_id);

-- Teacher / employee profile.
CREATE TABLE core.staff (
  id             uuid NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  school_id      uuid NOT NULL REFERENCES platform.school(id),
  user_id        uuid REFERENCES platform.app_user(id),
  employee_code  text NOT NULL,
  full_name      text NOT NULL,
  phone          text NOT NULL CHECK (phone ~ '^\+[1-9][0-9]{7,14}$'),
  email          citext,
  gender         text CHECK (gender IN ('male','female','other')),
  designation    text,                          -- 'PGT Maths', 'Principal'
  staff_type     text NOT NULL DEFAULT 'teaching'
                   CHECK (staff_type IN ('teaching','non_teaching','management')),
  qualification  text,
  joining_date   date,
  status         text NOT NULL DEFAULT 'active' CHECK (status IN ('active','on_leave','left')),
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  UNIQUE (school_id, id),
  UNIQUE (school_id, employee_code),
  UNIQUE (school_id, phone)
);

CREATE TABLE core.subject (
  id          uuid NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  school_id   uuid NOT NULL REFERENCES platform.school(id),
  code        text NOT NULL,
  name        text NOT NULL,
  kind        text NOT NULL DEFAULT 'scholastic'
                CHECK (kind IN ('scholastic','co_scholastic','language','elective')),
  is_active   boolean NOT NULL DEFAULT true,
  UNIQUE (school_id, id),
  UNIQUE (school_id, code)
);

-- Who teaches what in which classroom (replaces VPS teacher_class).
-- subject_id NULL + role 'class_teacher' = the class teacher.
CREATE TABLE core.teaching_assignment (
  id                uuid NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  school_id         uuid NOT NULL,
  academic_year_id  uuid NOT NULL,
  classroom_id      uuid NOT NULL,
  staff_id          uuid NOT NULL,
  subject_id        uuid,
  role              text NOT NULL CHECK (role IN ('class_teacher','subject_teacher')),
  created_at        timestamptz NOT NULL DEFAULT now(),
  UNIQUE (school_id, id),
  CHECK ((role = 'class_teacher') = (subject_id IS NULL)),
  FOREIGN KEY (school_id, academic_year_id, classroom_id)
    REFERENCES core.classroom (school_id, academic_year_id, id),
  FOREIGN KEY (school_id, staff_id)   REFERENCES core.staff (school_id, id),
  FOREIGN KEY (school_id, subject_id) REFERENCES core.subject (school_id, id)
);
CREATE UNIQUE INDEX one_class_teacher_per_classroom
  ON core.teaching_assignment (classroom_id) WHERE role = 'class_teacher';
CREATE UNIQUE INDEX one_teacher_per_subject_per_classroom
  ON core.teaching_assignment (classroom_id, subject_id) WHERE role = 'subject_teacher';

-- Transactional outbox: core writes events here in the same transaction as
-- the change; a relay publishes them to the fees / analytics modules.
CREATE TABLE core.outbox_event (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  school_id     uuid NOT NULL,
  event_type    text NOT NULL,                  -- 'enrollment.created' ...
  aggregate_id  uuid NOT NULL,
  payload       jsonb NOT NULL,
  created_at    timestamptz NOT NULL DEFAULT now(),
  published_at  timestamptz
);
CREATE INDEX outbox_unpublished ON core.outbox_event (id) WHERE published_at IS NULL;

CREATE TABLE core.audit_log (
  id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  school_id      uuid NOT NULL,
  actor_user_id  uuid,
  action         text NOT NULL,                 -- 'student.update'
  entity         text NOT NULL,
  entity_id      uuid,
  before         jsonb,
  after          jsonb,
  at             timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ON core.audit_log (school_id, entity, entity_id);

-- updated_at triggers
CREATE TRIGGER t_touch BEFORE UPDATE ON core.guardian   FOR EACH ROW EXECUTE FUNCTION core.touch_updated_at();
CREATE TRIGGER t_touch BEFORE UPDATE ON core.student    FOR EACH ROW EXECUTE FUNCTION core.touch_updated_at();
CREATE TRIGGER t_touch BEFORE UPDATE ON core.enrollment FOR EACH ROW EXECUTE FUNCTION core.touch_updated_at();
CREATE TRIGGER t_touch BEFORE UPDATE ON core.staff      FOR EACH ROW EXECUTE FUNCTION core.touch_updated_at();

-- =============================================================================
-- ROW LEVEL SECURITY – one identical policy on every core table
-- =============================================================================
DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'school_class_level','school_member','academic_year','classroom','guardian',
    'student','student_guardian','enrollment','staff','subject',
    'teaching_assignment','outbox_event','audit_log']
  LOOP
    EXECUTE format('ALTER TABLE core.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('ALTER TABLE core.%I FORCE ROW LEVEL SECURITY', t);
    EXECUTE format($p$
      CREATE POLICY tenant_isolation ON core.%I
        USING (school_id = core.current_school_id())
        WITH CHECK (school_id = core.current_school_id())$p$, t);
  END LOOP;
END $$;

-- Application role: no BYPASSRLS, not the table owner.
DO $$ BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'erp_app') THEN
    CREATE ROLE erp_app NOLOGIN;
  END IF;
END $$;
GRANT USAGE ON SCHEMA platform, core TO erp_app;
GRANT SELECT ON platform.class_level, platform.school TO erp_app;
GRANT SELECT, INSERT, UPDATE ON platform.app_user, platform.auth_session TO erp_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA core TO erp_app;
