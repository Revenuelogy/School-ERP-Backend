# School ERP Backend

A multi-tenant backend for a school ERP. One deployment runs **100+ schools**, and each school's data is isolated in the database itself.

> **Status: Design phase (v0.1, for approval).** No application code yet. This repo holds the architecture, the data model and a schema draft that has been run and tested.

## What's here

| Doc | Contents |
|---|---|
| [00 · Lessons from VPS](docs/00-vps-lessons.md) | Why the current single-school system can't scale out, and how each issue is handled here |
| [01 · Architecture](docs/01-architecture.md) | Tenancy model, module map, tech stack, repo layout, request lifecycle |
| [02 · Database design](docs/02-database-design.md) | Terminology, ER diagram, constraints, mobile → parent → student model |
| [03 · Core flows](docs/03-core-flows.md) | School onboarding, admission, parent login, promotion, mid-year changes |
| [04 · Module integration](docs/04-module-integration.md) | How Fees, Attendance and Teacher Analytics plug into the core |
| [05 · Decisions & roadmap](docs/05-decisions-and-roadmap.md) | Decisions to approve, open questions, phased plan |
| [`db/schema-draft.sql`](db/schema-draft.sql) | PostgreSQL 16 DDL for the core |
| [`db/isolation-test.sql`](db/isolation-test.sql) | Checks that tenants can't see or reference each other's data |

## The core in one picture

```mermaid
flowchart LR
    subgraph Platform["Platform (global)"]
        SCH[School<br/>tenant]
        CL[Class levels<br/>Nursery … 12 preset]
        U[App user<br/>1 per mobile no.]
    end
    subgraph Tenant["Per school (RLS-isolated)"]
        SCL[Classes offered<br/>e.g. 1 → 8]
        AY[Academic year]
        CR[Classroom<br/>Class 1-A, 2026-27]
        G[Guardian]
        S[Student profile]
        E[Enrollment<br/>roll no, status]
        ST[Staff / Teacher]
        TA[Teaching assignment]
    end
    SCH --> SCL
    CL --> SCL --> CR
    AY --> CR
    U --> G --> S
    S --> E
    CR --> E
    U --> ST --> TA
    CR --> TA
    E -.->|referenced by id| FEES[Fees module]
    E -.-> ATT[Attendance / Exams]
    TA -.-> TAN[Teacher analytics]
```

## Try the schema

```bash
createdb erp
psql -d erp -v ON_ERROR_STOP=1 -f db/schema-draft.sql -f db/isolation-test.sql
```

The last query prints 12 `PASS` rows: cross-school reads, writes and references are all rejected, plus the class-range and academic-year rules.
