# 01 · Architecture

## 1. Goals

1. **Multi-tenant:** 100+ schools on one deployment and one database, with each school's data fully isolated.
2. **One identity per human:** a parent logs in with their mobile number and sees every child, even across schools.
3. **Stable core that other modules build on:** Fees, Attendance, Exams and Teacher Analytics *reference* students, guardians, staff and enrollments. They never copy them.
4. **Boring and scalable:** a modular monolith on PostgreSQL. Modules can be split into services later without changing the data model.

## 2. Tenancy model

| Option | Isolation | Cost at 100 schools | Verdict |
|---|---|---|---|
| Database per school | Strongest | 100 DBs to migrate, back up and monitor | Too heavy now |
| Schema per school | Strong | 100 × N tables, slow migrations | Too heavy now |
| **Shared schema + `school_id` + RLS** | Strong (enforced in the DB) | One migration, one pool | **Chosen** |

A large school can still be moved to its own database later. Every row already carries `school_id`, so the move is a filtered copy.

**Three isolation layers**

```mermaid
flowchart LR
    A[Request with<br/>Bearer token] --> B{Auth guard<br/>verify JWT}
    B -->|sch claim| C[Tenant context<br/>BEGIN<br/>SET LOCAL app.school_id]
    C --> D[(PostgreSQL<br/>role erp_app)]
    D --> E[RLS policy<br/>school_id = current_school_id]
    D --> F[Composite FKs<br/>school_id, id]
    style E fill:#e8f5e9
    style F fill:#e8f5e9
```

1. **Token:** `school_id` comes only from the verified token (`sch` claim). It is never taken from the request body or the URL.
2. **RLS:** every `core.*` table has `USING (school_id = core.current_school_id())`. If the context is missing, zero rows come back.
3. **Composite FKs:** `enrollment → classroom` is keyed on `(school_id, academic_year_id, classroom_id)`. A row can't point into another school, even through a bug or an FK check, which bypasses RLS.

`db/isolation-test.sql` checks all three layers.

## 3. System overview

```mermaid
flowchart TB
    subgraph Clients
        PA[Parent / Student app]
        TA[Teacher app]
        AD[School admin web]
        PL[Platform console<br/>onboard schools]
    end

    subgraph API["School ERP Backend (modular monolith)"]
        GW[HTTP layer<br/>auth guard · tenant context · rate limit]
        subgraph Kernel["Core (shared kernel) — this phase"]
            M1[Platform<br/>schools · class ladder]
            M2[Identity & Access<br/>users · OTP · tokens · roles]
            M3[Academic Structure<br/>years · classrooms · subjects]
            M4[People<br/>students · guardians · staff]
            M5[Enrollment<br/>admission · promotion · transfer]
        end
        subgraph Later["Domain modules — later phases"]
            F[Fees]
            AT[Attendance]
            EX[Exams & Results]
            TN[Teacher Analytics]
            NT[Notifications]
        end
        OB[Outbox relay]
    end

    DB[(PostgreSQL 16<br/>platform.* · core.* · fees.* …)]
    RD[(Redis<br/>OTP · rate limit · cache · jobs)]
    S3[(Object storage<br/>photos · documents)]
    EXT[External systems<br/>existing Fees app · BI]

    PA & TA & AD & PL --> GW --> Kernel
    GW --> Later
    Later -->|read via Core services<br/>by school_id + id| Kernel
    Kernel --> DB
    Later --> DB
    Kernel -->|events in same tx| OB --> EXT
    OB --> Later
    M2 --> RD
    M4 --> S3
```

## 4. Modules of the core

| Module | Owns tables | Public capabilities (what other modules may call) |
|---|---|---|
| **Platform** | `platform.school`, `platform.class_level`, `core.school_class_level` | onboard school, set class range, suspend school |
| **Identity & Access** | `platform.app_user`, `platform.auth_session`, `core.school_member` | OTP/password login, switch school/child, refresh, revoke, `can(user, action, school)` |
| **Academic Structure** | `core.academic_year`, `core.classroom`, `core.subject`, `core.teaching_assignment` | open year, clone classrooms to next year, assign teachers |
| **People** | `core.student`, `core.guardian`, `core.student_guardian`, `core.staff` | create/find student, link guardian by mobile, staff onboarding |
| **Enrollment** | `core.enrollment` | admit, change section, promote/detain/pass out, transfer out |
| *cross-cutting* | `core.outbox_event`, `core.audit_log` | domain events, audit trail |

**Rule:** a module writes only its own tables. Other modules call its service, or listen to its events. Foreign keys *into* core tables are allowed. Writes into them are not.

## 5. Tech stack (proposed)

| Concern | Choice | Why |
|---|---|---|
| Runtime | Node.js 22 + **TypeScript** | Same language as VPS, now with types |
| Framework | **NestJS** | Its modules map 1:1 to the modules above, with DI, guards and interceptors for tenant context |
| DB | **PostgreSQL 16** (managed, so Supabase/RDS/Neon all work) | RLS, exclusion constraints, JSONB |
| Data access | **Drizzle ORM** + SQL migrations | Type-safe, thin, and works with `SET LOCAL` per transaction (Prisma makes per-tx RLS awkward) |
| Validation / API docs | Zod DTOs → OpenAPI | One schema for validation and docs |
| Cache / OTP / queues | Redis + BullMQ | Ephemeral data stays out of Postgres |
| Files | S3-compatible storage with presigned URLs | Already used in VPS |
| Tests | Vitest + Testcontainers (real Postgres) | The RLS tests must run against a real DB |

## 6. Proposed repository layout

```
school-erp-backend/
├── db/
│   ├── migrations/            # numbered SQL migrations (from schema-draft.sql)
│   ├── seeds/                 # class_level ladder, demo schools
│   └── isolation-test.sql
├── src/
│   ├── main.ts
│   ├── common/
│   │   ├── tenancy/           # TenantContext, tx wrapper that SETs app.school_id
│   │   ├── auth/              # JWT guard, @Roles(), @CurrentSchool()
│   │   ├── db/                # drizzle client, schema typings
│   │   ├── events/            # outbox writer + relay
│   │   └── errors/ · logging/ · pagination/
│   └── modules/
│       ├── platform/          # schools, class ladder
│       ├── identity/          # users, otp, sessions, memberships
│       ├── academics/         # academic years, classrooms, subjects, assignments
│       ├── people/            # students, guardians, staff
│       └── enrollment/        # admission, promotion, transfer
│           ├── enrollment.controller.ts
│           ├── enrollment.service.ts      # public API for other modules
│           ├── enrollment.repository.ts
│           ├── dto/
│           └── events.ts                  # EnrollmentCreated, StudentPromoted …
├── test/
└── docs/
```

## 7. Request lifecycle

```mermaid
sequenceDiagram
    autonumber
    participant C as Client
    participant G as Auth guard
    participant T as Tenant interceptor
    participant S as Service
    participant DB as Postgres (erp_app)

    C->>G: GET /v1/students?classroomId=…  (Bearer)
    G->>G: verify JWT, load {sub, sch, roles}
    G-->>C: 401/403 if invalid or role missing
    G->>T: request + principal
    T->>DB: BEGIN, SET LOCAL app.school_id = sch
    T->>S: handler(principal)
    S->>DB: SELECT … (no school filter needed, RLS applies)
    DB-->>S: rows of this school only
    S->>DB: INSERT outbox_event (if writing)
    T->>DB: COMMIT
    T-->>C: 200 JSON
```

## 8. Scale envelope

| Item | Per school | × 100 schools |
|---|---|---|
| Students | ~1,500 | 150 k |
| Guardians | ~2,500 | 250 k |
| Enrollments / year | ~1,500 | 150 k |
| Attendance rows / year (later module) | ~330 k | 33 M |

The core tables are small for Postgres. The high-volume tables (attendance, marks, fee ledger) belong to later modules. They will lead their indexes with `school_id` and be partitioned by month or by `school_id` hash once they pass ~50 M rows. Connection pooling goes through PgBouncer in **transaction mode**, which is safe because the tenant setting uses `SET LOCAL`.
