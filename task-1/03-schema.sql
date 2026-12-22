-- Task 1 — Applications schema (PostgreSQL)

CREATE TABLE applications (
    id            BIGSERIAL PRIMARY KEY,
    student_id    BIGINT       NOT NULL,
    job_id        BIGINT       NOT NULL,
    status        VARCHAR(20)  NOT NULL DEFAULT 'submitted',
    submitted_at  TIMESTAMPTZ  NOT NULL DEFAULT now(),

    -- A student may submit to a job only once; this also makes retries
    -- (from slow/dropped connections) safe to resend as-is.
    CONSTRAINT uq_student_job UNIQUE (student_id, job_id)
);

-- Supports "latest 20 applications for one job" without a sort-heavy scan:
-- the index is already ordered by submitted_at within each job_id, so the
-- query below is an index-only backward scan with a LIMIT, not a full
-- table sort. Justified because this is the query the portal will run
-- most often during the 09:00 burst.
CREATE INDEX idx_applications_job_submitted
    ON applications (job_id, submitted_at DESC);

-- ---------------------------------------------------------------------
-- Idempotent insert: a student's retried submission (same student_id +
-- job_id) is silently absorbed instead of creating a duplicate row or
-- erroring the retry.
-- ---------------------------------------------------------------------
INSERT INTO applications (student_id, job_id, status)
VALUES ($1, $2, 'submitted')
ON CONFLICT (student_id, job_id) DO NOTHING
RETURNING id;

-- ---------------------------------------------------------------------
-- Latest 20 applications submitted for a given job.
-- ---------------------------------------------------------------------
SELECT id, student_id, status, submitted_at
FROM applications
WHERE job_id = $1
ORDER BY submitted_at DESC
LIMIT 20;

-- ---------------------------------------------------------------------
-- Restore test plan (to validate backups, not just take them):
-- 1. Restore the latest automated RDS snapshot into a separate,
--    temporary RDS instance (not production).
-- 2. Compare row counts and a checksum (e.g. COUNT(*) and
--    md5(string_agg(...)) per table) between production and the
--    restored instance to confirm the data matches as of snapshot time.
-- 3. Point a non-production copy of the API at the restored instance
--    and run the smoke-test suite against it to confirm the app can
--    actually read/write against a restored database, not just that
--    the snapshot file exists.
-- 4. Record the wall-clock time the restore took, to validate it meets
--    the required RTO; tear down the temporary instance afterward.
-- 5. Run this drill on a schedule (e.g. monthly), not only once.
-- ---------------------------------------------------------------------
