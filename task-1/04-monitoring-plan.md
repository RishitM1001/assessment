# Task 1 — Monitoring Plan

## Targets, metrics, thresholds, windows, first actions

| Target | Metric | Threshold | Window | First action |
|---|---|---|---|---|
| ALB / ECS service | `HTTPCode_Target_5XX_Count` ÷ request count | > 1% of requests | 5 min rolling | Page on-call; check recent deploy and ECS task health; roll back if tied to a release |
| ALB | `TargetResponseTime` p95 | > 800 ms | 5 min rolling | Check ECS service desired vs running task count; verify scheduled/target-tracking scaling has kicked in; manually bump desired count if not |
| ALB target group | Healthy host count | < 2 healthy targets per AZ | 1 min | Page on-call; inspect task logs for crash loops; check RDS connectivity |
| ECS service | CPU / memory utilization | > 80% sustained | 5 min rolling | Confirm auto-scaling is adding tasks; raise service max-capacity ceiling if hit |
| RDS PostgreSQL | `CPUUtilization` | > 80% | 5 min rolling | Check for slow/long-running queries; confirm `idx_applications_job_submitted` is being used (EXPLAIN); consider read scaling |
| RDS PostgreSQL | `DatabaseConnections` | > 80% of max_connections | 5 min rolling | Check for connection leaks in app; confirm connection pooling (e.g. PgBouncer) is in place |
| RDS PostgreSQL | `FreeableMemory` | < 10% of total | 5 min rolling | Investigate memory pressure; consider instance class bump ahead of next burst |
| RDS PostgreSQL (Multi-AZ) | Failover event | Any occurrence | Immediate | Page on-call; confirm app reconnected cleanly; verify no data-consistency issues post-failover |

## Tracing a single request without exposing student data

- Every request is tagged at the ALB/app layer with a generated `X-Request-Id` (or an AWS X-Ray trace ID), returned to the client and attached to every downstream log line and the X-Ray trace.
- To investigate one request: take the `X-Request-Id` from a support ticket or alert, then:
  1. Look it up in the X-Ray trace map to see the full path (ALB → ECS task → RDS call) and where latency or errors occurred.
  2. Grep the same ID in CloudWatch Logs across the app's log group to see the corresponding structured log lines.
- Application logs include only `request_id`, `job_id`, `status`, and timing fields — never student name, contact details, or other PII. `student_id` is logged as an opaque internal ID (not an email or roll number), so a log line is traceable without being personally identifying on its own.
- Access to the underlying `applications` table (for anyone who does need to look up a specific student's record) is separate from log/trace access and goes through the app's normal authorization, not through logs or traces.
