# 03 · Core flows

## 1. Onboard a new school (platform admin)

```mermaid
sequenceDiagram
    autonumber
    actor PA as Platform admin
    participant API
    participant DB as Postgres

    PA->>API: POST /v1/platform/schools {code:"vps", name, lowest:"G1", highest:"G8", owner_phone}
    API->>DB: BEGIN
    API->>DB: INSERT platform.school
    API->>DB: SET LOCAL app.school_id = new id
    API->>DB: INSERT school_class_level for G1..G8 (8 rows)
    API->>DB: UPSERT app_user(phone=owner_phone)
    API->>DB: INSERT school_member(role='owner')
    API->>DB: INSERT academic_year '2026-27' (is_current)
    API->>DB: INSERT outbox_event 'school.onboarded'
    API->>DB: COMMIT
    API-->>PA: 201 {schoolId}
    Note over PA,DB: Owner logs in with OTP and sees only Class 1 to 8 everywhere
```

Changing the range later (for example, adding Class 9) inserts or activates rows in `school_class_level`. Deactivating a level is blocked while any current-year classroom uses it.

## 2. Set up the academic year

```mermaid
flowchart LR
    A[Create academic year<br/>2027-28 · planned] --> B[Clone classrooms from 2026-27<br/>same class levels & sections]
    B --> C[Adjust sections<br/>add 3-C, drop 7-B]
    C --> D[Assign class teachers<br/>& subject teachers]
    D --> E[Run promotion]
    E --> F[Mark 2027-28 current<br/>close 2026-27]
```

## 3. Admission: create parent + student + enrollment

The three steps can be separate API calls (UI wizard) or one atomic `POST /v1/admissions`.

```mermaid
sequenceDiagram
    autonumber
    actor AD as School admin
    participant API
    participant DB as Postgres (RLS: this school)

    AD->>API: POST /v1/admissions {guardians:[{phone, name, relation}], student:{…}, classroomId}
    API->>DB: BEGIN, SET LOCAL app.school_id
    loop each guardian
        API->>DB: SELECT guardian WHERE phone = ?
        alt exists (sibling already studies here)
            DB-->>API: guardian row (reuse)
        else new
            API->>DB: UPSERT platform.app_user(phone)  (global login)
            API->>DB: INSERT guardian(user_id, …)
            API->>DB: INSERT school_member(role='parent')
        end
    end
    API->>DB: INSERT student(admission_no = next in school series)
    API->>DB: INSERT student_guardian(… is_primary)
    API->>DB: INSERT enrollment(student, current year, classroom, roll_no)
    API->>DB: INSERT outbox_event 'student.admitted' {studentId, enrollmentId, guardianIds}
    API->>DB: COMMIT
    API-->>AD: 201 {studentId, enrollmentId}
    Note right of API: Fees module consumes 'student.admitted' and creates the fee account
```

**Lookup by mobile number:** typing a phone number in the admission form calls `GET /v1/guardians?phone=…`. If that parent already has children in this school, the form pre-fills, and the new child joins the same family.

## 4. Login: parent with one mobile number

```mermaid
sequenceDiagram
    autonumber
    actor P as Parent
    participant API
    participant R as Redis
    participant DB as Postgres

    P->>API: POST /v1/auth/otp {phone}
    API->>R: store hashed OTP (5 min, rate-limited)
    API-->>P: 202
    P->>API: POST /v1/auth/verify {phone, otp}
    API->>DB: SELECT app_user by phone
    API->>DB: SELECT school_member WHERE user_id (all schools)
    API->>DB: per school: guardian → student_guardian → student + current enrollment
    API->>DB: INSERT auth_session(refresh_token_hash)
    API-->>P: {refreshToken, contexts:[{school:"VPS", children:[Aarav 1-A, Anaya UKG-B]}, {school:"B", children:[Kabir 6-A]}]}
    P->>API: POST /v1/auth/context {schoolId, studentId}
    API->>API: check the student is linked to this user in that school
    API-->>P: accessToken {sub, sch, roles:[parent], ctx:{studentId}}  (15 min)
```

Teachers and admins use the same flow. Their contexts are their staff roles per school. A person who is both a teacher and a parent in the same school sees both contexts.

## 5. Year-end promotion

```mermaid
flowchart TD
    A[Admin opens promotion for 2026-27 → 2027-28] --> B[Preview: for each active enrollment<br/>next class level = sequence + 1]
    B --> C{Is it the school's<br/>highest class level?}
    C -- yes --> D[Proposed: passed_out]
    C -- no --> E[Proposed: promoted → target classroom<br/>same section if it exists]
    D & E --> F[Admin overrides per student:<br/>detain · change section · transfer out]
    F --> G[Submit batch]
    G --> H[[ONE transaction]]
    H --> I[old enrollment.status = promoted / detained / passed_out]
    H --> J[new enrollment in 2027-28<br/>previous_enrollment_id = old]
    H --> K[student.status = passed_out where applicable]
    H --> L[outbox: enrollment.promoted × N]
```

* "Highest class" means the **school's** `highest_class_level_id`, not a hard-coded "10".
* Re-running promotion is safe. `UNIQUE (student_id, academic_year_id)` turns duplicates into "skipped".

## 6. Mid-year events

| Event | Change | Event emitted |
|---|---|---|
| Section change (1-A → 1-B) | `enrollment.classroom_id` updated, audit row written | `enrollment.section_changed` |
| Transfer out / TC issued | `enrollment.status = transferred_out`, `left_on`; `student.status = transferred_out` | `student.transferred_out` |
| Dropout | same, with `dropped` | `student.dropped` |
| Guardian phone change | `guardian.phone` and `user_id` re-linked. Children follow automatically. | `guardian.contact_changed` |
| Add second guardian | new `student_guardian` row | `guardian.linked` |
