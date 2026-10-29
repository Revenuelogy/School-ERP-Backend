# 00 · What we learned from the VPS backend

The VPS backend (`revenuelogy/vps`, Next.js API routes + Supabase + MongoDB) runs one school. It was used only as a reference. The table below lists what blocks it from running many schools, and how this design handles each item.

| # | VPS today | Why it breaks at 100 schools | This design |
|---|-----------|------------------------------|-------------|
| 1 | No `school_id` on any table. `sessions.is_active` is a single global flag. | You can't hold two schools in one database, and "the active session" means nothing across schools. | `school_id` on every tenant row. `academic_year.is_current` is unique **per school**. |
| 2 | Every query uses the Supabase **service-role key**, which bypasses RLS. | A single missing `.eq()` filter leaks every school's data. | App connects as `erp_app` (no BYPASSRLS). RLS policy on every core table. Composite FKs `(school_id, id)`. |
| 3 | JWT lasts 90 days and can't be revoked. Student tokens have no `role`. `authenticateUser` accepts any valid token, so a teacher token passes student routes. | No tenant claim and no way to log out a stolen phone. | Access token lasts 15 minutes and carries `sub`, `sch` (school), `roles`, `ctx` (active child/staff). Refresh tokens are stored in `platform.auth_session` and can be revoked. Route guards check role **and** school. |
| 4 | Class is free text (`'3'`, `'UKG'`). The promotion ladder is a hard-coded `CLASS_ORDER` from Nursery to 10. | No 11/12, no per-school range, and typos create phantom classes. | Preset `platform.class_level` (Nursery → 12, fixed). Each school enables a range in `school_class_level`. The FK blocks classrooms outside that range. |
| 5 | `students` holds `father_name`, `mother_name` and `mobile`. Login goes through `auth_data` keyed by mobile. | Parent data is copied onto each sibling, and changing a number means editing every child. | Separate `guardian` profile linked through `student_guardian`. One mobile number reaches all of that parent's children, across schools. |
| 6 | `medium` is stored on both `students` and `classrooms`. | The two copies drift apart. | `medium` lives only on `classroom`. |
| 7 | Promotion runs as a per-student loop of separate writes. | A partial failure leaves half a class promoted. | Promotion is one DB transaction per batch, written to an outbox. Idempotent per `(student, academic_year)` because of the unique key. |
| 8 | Two databases: Postgres for business data, Mongo for OTP, reset tokens, notifications and preferences. | Two backups, two consistency models, and no transaction across them. | Postgres only. OTP and rate limits go in Redis because they are ephemeral. |
| 9 | Search text is put straight into `.or(name.ilike.%${q}%…)`. | PostgREST filter injection. | Parameterised queries only, with an index-backed `pg_trgm` search. |
| 10 | CORS is `*` on every API. | Any website can call the APIs with a stolen token. | An allow-list of origins per environment. |
| 11 | Teachers log in by `teacher_id`. Admins are a separate `admin_users` table. | Logins clash once two schools exist, and one person needs several accounts. | One `app_user` per mobile number. Roles are granted per school in `school_member`. |
| 12 | Duplicate tables and routes (`subject`/`subjects`, `dairy`/`diary`). Counters are kept by RPC (`increment_total_student`). | Drift and race conditions. | One owner per table. Counts are computed or kept as materialised views, never by hand. |

> These points are about architecture only. VPS keeps running as it is. Moving VPS onto the new platform comes later (see [05](05-decisions-and-roadmap.md)).
