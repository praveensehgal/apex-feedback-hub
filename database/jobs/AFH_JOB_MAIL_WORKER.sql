-- AFH_JOB_MAIL_WORKER: Sends queued e-mail notifications; no-op while MAIL_ENABLED = N
-- A queued mail starts its own send on commit (afh_notification_int_pkg.request_send). This job is
-- the safety net and the retry, every 15 seconds. Created DISABLED; enable from the Administration
-- page or with DBMS_SCHEDULER.enable('AFH_JOB_MAIL_WORKER').
-- An existing job still on the old 2-minute default is moved to 15 seconds; any other interval an
-- administrator chose is kept. Enabled or disabled is never changed.
DECLARE
  c_job      CONSTANT VARCHAR2(30) := 'AFH_JOB_MAIL_WORKER';
  c_interval CONSTANT VARCHAR2(40) := 'FREQ=SECONDLY;INTERVAL=15';
  l_interval user_scheduler_jobs.repeat_interval%TYPE;
BEGIN
  BEGIN
    SELECT repeat_interval INTO l_interval FROM user_scheduler_jobs WHERE job_name = c_job;
  EXCEPTION
    WHEN NO_DATA_FOUND THEN
      DBMS_SCHEDULER.create_job(
        job_name        => c_job,
        job_type        => 'PLSQL_BLOCK',
        job_action      => q'[BEGIN afh_notification_pkg.process_mail_queue; END;]',
        repeat_interval => c_interval,
        enabled         => FALSE,
        auto_drop       => FALSE,
        comments        => 'Sends queued e-mail notifications; no-op while MAIL_ENABLED = N');
      l_interval := c_interval;
  END;
  IF l_interval = 'FREQ=MINUTELY;INTERVAL=2' THEN
    DBMS_SCHEDULER.set_attribute(c_job, 'repeat_interval', c_interval);
  END IF;
  -- 5,760 runs a day: keep only the failed ones in the scheduler log
  DBMS_SCHEDULER.set_attribute(c_job, 'logging_level', DBMS_SCHEDULER.logging_failed_runs);
END;
/
