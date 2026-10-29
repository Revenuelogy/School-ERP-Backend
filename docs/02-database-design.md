# 02 · Database design (core)

Source of truth: [`db/schema-draft.sql`](../db/schema-draft.sql). It is tested by [`db/isolation-test.sql`](../db/isolation-test.sql).

## 1. Terminology

| Term | Meaning | Who controls it | Example |
|---|---|---|---|
| **Class level** (`platform.class_level`) | Preset rung of the school ladder. Same for every school, can't be changed. | Platform | Nursery, LKG, UKG, Class 1 … Class 12 |
| **School class level** (`core.school_class_level`) | Which class levels a school runs. Generated from the school's *lowest → highest* range. | School (set at onboarding) | VPS runs Class 1 → Class 8 |
| **Academic year** (`core.academic_year`) | The yearly cycle. VPS called it a "session". | School | 2026-27 |
| **Classroom** (`core.classroom`) | One **section** of one class level in one academic year of one school. | School | VPS · 2026-27 · Class 1 · A |
| **Student** (`core.student`) | Who the child is: the master profile. No class or section here. | School | Aarav, adm. no VPS-001 |
| **Guardian** (`core.guardian`) | Parent or guardian profile in a school. Linked to a login by mobile number. | School | Ramesh, +91 98… |
| **Enrollment** (`core.enrollment`) | A student's seat in a classroom for one academic year, with roll no and outcome. | School | Aarav → Class 1-A, roll 1, 2026-27 |
| **Staff** (`core.staff`) | Teacher or employee profile. | School | Mrs. Sharma, PGT Maths |
| **App user** (`platform.app_user`) | One login per human, keyed by mobile number. Works across schools. | The person | +91 98… |

> **Why "class level" vs "classroom":** a *class level* is the fixed concept ("Class 1"). A *classroom* is where students actually sit ("Class 1-A of VPS in 2026-27"). Students enroll in classrooms. Promotion moves them to a classroom on the next class level.

## 2. Entity-relationship diagram

```mermaid
erDiagram
    CLASS_LEVEL ||--o{ SCHOOL_CLASS_LEVEL : "offered as"
    SCHOOL ||--o{ SCHOOL_CLASS_LEVEL : "runs"
    SCHOOL ||--o{ ACADEMIC_YEAR : "has"
    SCHOOL ||--o{ SCHOOL_MEMBER : "grants role"
    APP_USER ||--o{ SCHOOL_MEMBER : "is member"
    APP_USER ||--o{ AUTH_SESSION : "logs in"

    ACADEMIC_YEAR ||--o{ CLASSROOM : "contains"
    SCHOOL_CLASS_LEVEL ||--o{ CLASSROOM : "sectioned into"

    APP_USER |o--o{ GUARDIAN : "login for"
    GUARDIAN ||--o{ STUDENT_GUARDIAN : "parent of"
    STUDENT ||--o{ STUDENT_GUARDIAN : "child of"

    STUDENT ||--o{ ENROLLMENT : "enrolled as"
    CLASSROOM ||--o{ ENROLLMENT : "seats"
    ACADEMIC_YEAR ||--o{ ENROLLMENT : "for year"
    ENROLLMENT |o--o| ENROLLMENT : "previous"

    APP_USER |o--o{ STAFF : "login for"
    STAFF ||--o{ TEACHING_ASSIGNMENT : "teaches"
    CLASSROOM ||--o{ TEACHING_ASSIGNMENT : "taught in"
    SUBJECT |o--o{ TEACHING_ASSIGNMENT : "subject"

    CLASS_LEVEL {
        smallint id PK
        text code UK "NUR LKG UKG G1..G12"
        text name
        smallint sequence UK
        text stage
    }
    SCHOOL {
        uuid id PK
        citext code UK "vps"
        text name
        smallint lowest_class_level_id FK
        smallint highest_class_level_id FK
        text status
        jsonb settings
    }
    SCHOOL_CLASS_LEVEL {
        uuid school_id PK
        smallint class_level_id PK
        bool is_active
    }
    APP_USER {
        uuid id PK
        text phone UK "E.164"
        citext email UK
        text password_hash
        text status
    }
    AUTH_SESSION {
        uuid id PK
        uuid user_id FK
        uuid school_id FK
        text refresh_token_hash UK
        timestamptz expires_at
        timestamptz revoked_at
    }
    SCHOOL_MEMBER {
        uuid school_id PK
        uuid user_id PK
        text role PK "owner admin teacher parent ..."
        text status
    }
    ACADEMIC_YEAR {
        uuid id PK
        uuid school_id FK
        text name "2026-27"
        date start_date
        date end_date
        bool is_current "one per school"
    }
    CLASSROOM {
        uuid id PK
        uuid school_id FK
        uuid academic_year_id FK
        smallint class_level_id FK
        text section "A"
        text medium
        text stream "11-12 only"
    }
    STUDENT {
        uuid id PK
        uuid school_id FK
        text admission_no UK
        text full_name
        date date_of_birth
        text gender
        text status
        uuid user_id FK "optional"
    }
    GUARDIAN {
        uuid id PK
        uuid school_id FK
        uuid user_id FK
        text full_name
        text phone UK "per school"
    }
    STUDENT_GUARDIAN {
        uuid student_id PK
        uuid guardian_id PK
        text relation "father mother guardian"
        bool is_primary
    }
    ENROLLMENT {
        uuid id PK
        uuid school_id FK
        uuid student_id FK
        uuid academic_year_id FK
        uuid classroom_id FK
        int roll_no
        text status "active promoted detained ..."
        uuid previous_enrollment_id FK
    }
    STAFF {
        uuid id PK
        uuid school_id FK
        uuid user_id FK
        text employee_code UK
        text full_name
        text phone UK
        text staff_type
    }
    SUBJECT {
        uuid id PK
        uuid school_id FK
        text code UK
        text name
    }
    TEACHING_ASSIGNMENT {
        uuid id PK
        uuid classroom_id FK
        uuid staff_id FK
        uuid subject_id FK "null = class teacher"
        text role
    }
```

Not drawn: `core.outbox_event` (integration events) and `core.audit_log` (who changed what). Both carry `school_id`.

## 3. Layered view: what depends on what

```mermaid
flowchart BT
    subgraph L0["Platform (global)"]
        CL[class_level]
        SC[school]
        AU[app_user]
    end
    subgraph L1["Tenant setup"]
        SCL[school_class_level]
        AY[academic_year]
        SM[school_member]
        SU[subject]
    end
    subgraph L2["Independent profiles"]
        ST[student]
        GU[guardian]
        SF[staff]
    end
    subgraph L3["Relationships for a year"]
        CR[classroom]
        SG[student_guardian]
        EN[enrollment]
        TA[teaching_assignment]
    end
    subgraph L4["Future modules reference only L2/L3 ids"]
        FE[fees.*]
        AT[attendance.*]
        EX[exams.*]
        AN[analytics.*]
    end
    L0 --> L1 --> L2 --> L3 --> L4
```

Profiles (L2) don't depend on the academic year. A student or teacher exists once, and their yearly placement is a separate row (L3). The **student profile → enrollment** split is exactly this.

## 4. Key rules enforced by the database

| Rule | How |
|---|---|
| A school only sees its own rows | RLS `tenant_isolation` on every `core.*` table, plus `FORCE ROW LEVEL SECURITY` |
| A row can't reference another school's row | Composite FKs `(school_id, …)` → `UNIQUE (school_id, id)` |
| Classrooms only for class levels the school runs | FK `classroom (school_id, class_level_id) → school_class_level` |
| One current academic year per school | Partial unique index `WHERE is_current` |
| Academic years of a school don't overlap | `EXCLUDE USING gist (school_id =, daterange &&)` |
| A student has one seat per academic year | `UNIQUE (student_id, academic_year_id)` |
| An enrollment's classroom belongs to that same year | FK `(school_id, academic_year_id, classroom_id)` |
| Roll numbers are unique in a classroom | `UNIQUE (classroom_id, roll_no)` |
| One primary guardian per student | Partial unique index `WHERE is_primary` |
| One class teacher per classroom | Partial unique index `WHERE role='class_teacher'` |
| Admission no / employee code unique per school | `UNIQUE (school_id, admission_no)` etc. |
| Phone numbers stored in one format | `CHECK (phone ~ '^\+[1-9][0-9]{7,14}$')` (E.164) |

## 5. Identity model: mobile number → parent → students

```mermaid
flowchart LR
    P(("+91 98xxxxxx01")) --> U[app_user]
    U --> GA["guardian @ VPS<br/>Ramesh"]
    U --> GB["guardian @ School B<br/>Ramesh"]
    GA --> S1[Aarav · VPS]
    GA --> S2[Anaya · VPS]
    GB --> S3[Kabir · School B]
    S1 --> E1["enrollment 2026-27<br/>Class 1-A roll 1"]
    S2 --> E2["enrollment 2026-27<br/>UKG-B roll 7"]
    S3 --> E3["enrollment 2026-27<br/>Class 6-A roll 12"]
```

* **`app_user` is global.** It only holds credentials. It holds no school data.
* **`guardian` is per school.** Each school keeps its own copy of the parent's details (name, occupation, address), so school data stays isolated. The *link* is the shared `user_id`, which is set when the phone number matches.
* **The student "inherits" from the parent** through `student_guardian`. The student's contact number, app access and fee-payer contact all come from the primary guardian. Nothing is copied onto the student.
* Siblings are automatic: same guardian row, many `student_guardian` links.
* Optional: older students can get their own login (`student.user_id`).

## 6. Conventions

* **IDs:** UUID (the app generates v7 for index locality; the draft uses `gen_random_uuid()`). Never expose sequential ids.
* **Every tenant table:** `school_id uuid NOT NULL`, `UNIQUE (school_id, id)`, RLS policy, and indexes that start with `school_id`.
* **Timestamps:** `timestamptz`, stored in UTC. The school's `timezone` is used for display and "today".
* **Status columns** are `text + CHECK`, not PG enums, so adding a value is a cheap migration.
* **School-specific extra fields** (caste category, Aadhaar, house, transport route…) go in `student.extra jsonb` until a module promotes them to columns. Sensitive IDs such as Aadhaar are encrypted at the application layer.
* **Soft delete:** profiles are never hard-deleted. Use `status` instead (`dropped`, `left`, `transferred_out`), because fee and exam history must keep resolving.
