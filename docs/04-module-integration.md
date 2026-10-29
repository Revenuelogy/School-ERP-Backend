# 04 · How other modules use the core

The core owns **who** (student, guardian, staff) and **where/when** (school, academic year, classroom, enrollment). Every other module (Fees, Attendance, Exams, Teacher Analytics, Transport…) owns its own facts and points at core rows by id.

## 1. Contract

```mermaid
flowchart LR
    subgraph Core
        direction TB
        RA[Read API<br/>/v1/students · /v1/enrollments<br/>/v1/guardians · /v1/staff · /v1/classrooms]
        EV[Domain events<br/>via outbox]
    end
    subgraph InProc["In-process modules (same repo)"]
        FE1[fees.*]
        AT[attendance.*]
        EX[exams.*]
    end
    subgraph Ext["External systems"]
        FE2[Existing Fees app]
        TA[Teacher analytics]
    end
    InProc -- "FK to core.student / core.enrollment<br/>(school_id, id)" --> Core
    InProc -- "call EnrollmentService / PeopleService" --> RA
    EV -- "in-process subscriber" --> InProc
    Ext -- "HTTPS + service token<br/>(scoped to school)" --> RA
    EV -- "webhook / queue" --> Ext
```

**Rules**

1. **Reference by id, don't copy.** `fees.invoice.student_id` holds `core.student.id`. The fee module never stores a separate copy of the student's name, class or father's name. For reports, it joins (in-process) or reads them through the Read API (external).
2. **Bill against enrollments, not students.** Fees are per academic year and per class, so `fees.*` should key on `enrollment_id`. Attendance and marks key on `enrollment_id` too. Then history stays correct after promotion.
3. **Every module table carries `school_id`** and uses the same RLS policy. A module gets multi-tenancy for free.
4. **Writes to core go through core services.** Example: the fee module must not update `student.status`.

## 2. Event catalogue (v1)

All events share one envelope:

```json
{
  "id": "evt_01J…",
  "type": "enrollment.promoted",
  "schoolId": "8b0c…",
  "occurredAt": "2027-04-01T05:30:00Z",
  "version": 1,
  "data": { "studentId": "…", "fromEnrollmentId": "…", "toEnrollmentId": "…", "classLevel": "G2" }
}
```

| Event | Typical consumer reaction |
|---|---|
| `school.onboarded` | Fees: create default fee heads. Notifications: create sender profile. |
| `student.admitted` | Fees: open student account and apply admission fee. Analytics: new admission. |
| `student.updated` | Projections refresh their display name or photo. |
| `guardian.linked` / `guardian.contact_changed` | Notifications: update recipients. Fees: update payer contact. |
| `enrollment.created` | Fees: apply the class fee structure for the year. Attendance: add to register. |
| `enrollment.section_changed` | Attendance and timetable: move the student. |
| `enrollment.promoted` / `detained` / `passed_out` | Fees: close the old year and open the new one. Exams: carry forward. |
| `student.transferred_out` / `dropped` | Fees: stop future dues and compute the settlement. |
| `staff.joined` / `staff.left` | Teacher analytics: start or stop tracking. |
| `teaching_assignment.changed` | Teacher analytics: attribute results to the right teacher. |

Delivery is **at-least-once**, so consumers must be idempotent on `id`. Order is kept per `schoolId`.

## 3. Plugging in the existing Fees system

| Option | When to use it | Work |
|---|---|---|
| **A. Move it into this repo as the `fees` module** (recommended long-term) | The fee app is Postgres or Node and we control it | Rename its student/class columns to `student_id` / `enrollment_id` FKs, add `school_id` + RLS, and drop its copied student data |
| **B. Keep it separate and integrate** (recommended first step) | It ships on its own release cycle | Fees calls the core Read API with a per-school service token, subscribes to the events above, and keeps only `core ids → its own ledger` |

Both options use the same ids and events, so we can start with B and move to A without any data migration.

## 4. Teacher analytics

Teacher analytics needs who taught which classroom and subject, and how those students performed or attended.

* `core.teaching_assignment` gives (staff × classroom × subject × year).
* The Exams and Attendance modules give results keyed by `enrollment_id`.
* Analytics joins them through `enrollment.classroom_id`. Core needs nothing extra.
