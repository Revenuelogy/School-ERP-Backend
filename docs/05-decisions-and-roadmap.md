# 05 · Decisions for approval & roadmap

## 1. Decisions made in this draft

| # | Decision | Alternative rejected | Reversible? |
|---|---|---|---|
| D1 | Shared database, shared schema, `school_id` + **RLS** | DB-per-school, schema-per-school | Yes: a school can be moved to its own DB later |
| D2 | **One login per mobile number** (`app_user`), roles per school (`school_member`) | Separate login tables for students, teachers and admins (as in VPS) | Hard once there are users |
| D3 | **Guardian profile is per school**, linked by `user_id` | One global parent profile shared by schools | Yes |
| D4 | **Student profile ≠ enrollment.** Class, section and roll no live only on `enrollment` | Class columns on `student` | Hard once there is data |
| D5 | **Preset class ladder** Nursery → 12, plus a per-school enabled range | Free-text class names | Platform can add levels (e.g. Play Group) |
| D6 | **Classroom is per academic year** (cloned each year) | Classrooms shared across years | Hard |
| D7 | Postgres only. Redis for ephemeral data. No MongoDB. | Keep Mongo for OTP and notifications | Yes |
| D8 | Modular monolith (NestJS) with an outbox for events | Microservices from day 1 | Yes: modules can be split out later |

## 2. Open questions (please answer before Phase 1)

1. **Stack:** is NestJS + Drizzle + PostgreSQL OK? Do you want to stay on **Supabase** as the Postgres host? It works, as long as we use our own app role instead of the service-role key.
2. **School groups:** does one owner or trust run several schools (for example, VPS branches)? If so, we add an `organization` above `school` for group-level dashboards. This is cheap to add now.
3. **Student login:** do students need their own login, or is access always through the parent's mobile number?
4. **Medium and stream:** is medium (English/Hindi) a property of the section, as drafted, or can one section mix mediums?
5. **Admission number format:** should it be per school (`VPS/2026/0001`) and continue each year, or restart each year?
6. **Inter-school transfer** on the same platform: should the new school see the old record (with consent), or start fresh? The draft starts fresh.
7. **Existing Fees system:** which stack and DB does it use? That decides between Option A and Option B in [04](04-module-integration.md#3-plugging-in-the-existing-fees-system).
8. **Class range:** should Play Group / Pre-Nursery be added to the preset ladder?

## 3. Roadmap

```mermaid
gantt
    dateFormat YYYY-MM-DD
    axisFormat %b %d
    section Phase 0 · Design
    This document & schema draft             :done,    p0, 2026-10-29, 3d
    Review & answer open questions           :active,  p0b, after p0, 4d
    section Phase 1 · Core foundation
    Repo scaffold, CI, migrations, tenancy   :p1a, after p0b, 5d
    Identity (OTP, tokens, roles, context)   :p1b, after p1a, 6d
    Platform (school onboarding, ladder)     :p1c, after p1a, 3d
    Academics (years, classrooms, subjects)  :p1d, after p1c, 5d
    People (students, guardians, staff)      :p1e, after p1c, 6d
    Enrollment (admission, promotion)        :p1f, after p1e, 6d
    Outbox + event relay                     :p1g, after p1f, 3d
    section Phase 2 · Integrations
    Fees integration (Option B)              :p2a, after p1g, 7d
    Attendance module                        :p2b, after p1g, 7d
    section Phase 3 · Migration
    VPS data import into tenant 'vps'        :p3, after p2a, 7d
```

### Phase 1 definition of done
* Migrations create everything in `schema-draft.sql`. `isolation-test.sql` runs in CI against real Postgres.
* An API-level test proves that a token for school A gets 404, not 403, for every school-B resource id.
* The full admission flow works end to end, from a parent mobile number to a student, guardian and enrollment, as does promotion to the next year.
* OpenAPI docs are published.

### VPS migration sketch (Phase 3)
| VPS | New |
|---|---|
| `sessions` | `academic_year` |
| `classrooms.class` (text) + `section` | `classroom` (class_level by name match) |
| `students.father_name / mother_name / mobile` + `auth_data` | `guardian` ×1–2 + `student_guardian` + `app_user` |
| `students` (rest) | `student` |
| `student_enrollment` | `enrollment` |
| `teachers` | `staff` + `app_user` + `school_member(teacher)` |
| `teacher_class` | `teaching_assignment` |
| `admin_users` | `app_user` + `school_member(admin)` |
