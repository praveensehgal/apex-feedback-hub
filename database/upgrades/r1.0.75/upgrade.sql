-- =============================================================================
-- APEX Feedback Hub - database changes from application Release 1.0.66 to 1.0.75
-- Product version stays 0.1.1. Run as the product schema (AFH) with SQLcl or SQL*Plus
-- from this directory:
--     cd database/upgrades/r1.0.75 && sql afh@<db> @upgrade.sql
-- Safe on 1.0.66 to 1.0.74, and safe to run again. Commits at the end.
-- Release 1.0.74/1.0.75 also need the application import (pages 1, 2, 50, 60, 200, 600 and new 602).
-- =============================================================================
SET DEFINE OFF
SET VERIFY OFF
SET FEEDBACK OFF
SET SERVEROUTPUT ON SIZE UNLIMITED
SET ECHO OFF
WHENEVER SQLERROR EXIT FAILURE ROLLBACK
WHENEVER OSERROR  EXIT FAILURE ROLLBACK

PROMPT ==== APEX Feedback Hub database changes for Release 1.0.75
DECLARE
  l_version afh_install_config.config_value%TYPE;
  l_cnt     PLS_INTEGER;
BEGIN
  SELECT MAX(config_value) INTO l_version FROM afh_install_config WHERE config_key = 'PRODUCT_VERSION';
  IF l_version IS NULL OR l_version <> '0.1.1' THEN
    RAISE_APPLICATION_ERROR(-20905, 'AFH-INS-005: this script needs product version 0.1.1; found ' || NVL(l_version, 'none') || '. Nothing was changed.');
  END IF;
  -- workflow row added in Release 1.0.65
  SELECT COUNT(*) INTO l_cnt FROM afh_workflow_transitions
   WHERE from_status_code = 'ACCEPTED' AND to_status_code = 'RESOLVED';
  IF l_cnt = 0 THEN
    RAISE_APPLICATION_ERROR(-20905, 'AFH-INS-005: install Release 1.0.66 first (install.sql). Nothing was changed.');
  END IF;
END;
/
PROMPT ---- constraints
@@../../constraints/AFH_INSTALL_CONFIG_cons.sql
PROMPT ---- package specifications
@@../../packages/AFH_SECURITY_PKG.pks
@@../../packages/AFH_SECURITY_INT_PKG.pks
@@../../packages/AFH_NOTIFICATION_PKG.pks
@@../../packages/AFH_NOTIFICATION_INT_PKG.pks
@@../../packages/AFH_WORKFLOW_PKG.pks
PROMPT ---- views
@@../../views/AFH_V_NAV_ENTRIES.sql
@@../../views/AFH_V_NOTIFICATION_PREFS.sql
@@../../views/AFH_V_WORKLOAD.sql
@@../../views/AFH_V_MY_NOTIFICATIONS.sql
@@../../views/AFH_V_TICKET_SEARCH.sql
@@../../views/AFH_V_TICKET_DETAIL.sql
@@../../views/AFH_V_TICKET_QUEUE.sql
@@../../views/AFH_V_MY_WORK_RECENT.sql
@@../../views/AFH_V_HEALTH_RECENT.sql
PROMPT ---- package bodies
@@../../package_bodies/AFH_SECURITY_INT_PKG.pkb
@@../../package_bodies/AFH_SECURITY_PKG.pkb
@@../../package_bodies/AFH_REGISTRY_PKG.pkb
@@../../package_bodies/AFH_SEARCH_PKG.pkb
@@../../package_bodies/AFH_NOTIFICATION_INT_PKG.pkb
@@../../package_bodies/AFH_NOTIFICATION_PKG.pkb
@@../../package_bodies/AFH_WORKFLOW_INT_PKG.pkb
@@../../package_bodies/AFH_WORKFLOW_PKG.pkb
@@../../package_bodies/AFH_COMMENT_PKG.pkb
@@../../package_bodies/AFH_UI_PKG.pkb
PROMPT ---- seed
@@../../seed/10_config.sql
@@../../seed/30_workflow.sql
@@../../seed/40_templates.sql
@@../../seed/50_navigation.sql
COMMIT;
PROMPT ---- jobs
@@../../jobs/AFH_JOB_MAIL_WORKER.sql
PROMPT ---- verify
DECLARE
  l_invalid PLS_INTEGER;
  l_msg     VARCHAR2(4000);

  PROCEDURE check_that(p_ok IN BOOLEAN, p_what IN VARCHAR2) IS
  BEGIN
    IF NOT p_ok THEN
      RAISE_APPLICATION_ERROR(-20909, 'AFH-INS-009: ' || p_what);
    END IF;
    DBMS_OUTPUT.put_line('ok: ' || p_what);
  END check_that;

  -- A hardened database may revoke DBMS_JOB from PUBLIC. The product still works: mail then waits
  -- for the 15-second worker instead of leaving on commit. Nothing is committed here.
  FUNCTION on_commit_state RETURN VARCHAR2 IS
    l_job NUMBER;
  BEGIN
    EXECUTE IMMEDIATE 'BEGIN sys.dbms_job.submit(:job, :what); END;' USING OUT l_job, IN 'NULL;';
    ROLLBACK;
    RETURN 'ok: mail is sent on commit';
  EXCEPTION
    WHEN OTHERS THEN
      ROLLBACK;
      RETURN 'NOTE: mail waits up to 15 seconds; a DBA can run GRANT EXECUTE ON sys.dbms_job TO ' || USER || ' (' || SUBSTR(SQLERRM, 1, 120) || ')';
  END on_commit_state;

  FUNCTION worker_state RETURN VARCHAR2 IS
    l_text VARCHAR2(200);
  BEGIN
    SELECT repeat_interval || ', enabled ' || enabled INTO l_text
      FROM user_scheduler_jobs WHERE job_name = 'AFH_JOB_MAIL_WORKER';
    RETURN l_text;
  END worker_state;

  FUNCTION row_count(p_check IN VARCHAR2) RETURN PLS_INTEGER IS
    l_cnt PLS_INTEGER;
  BEGIN
    IF p_check = 'REJECT_NEW' THEN
      SELECT COUNT(*) INTO l_cnt FROM afh_workflow_transitions
       WHERE from_status_code = 'NEW' AND to_status_code = 'REJECTED' AND is_active = 'Y' AND reason_required = 'Y';
    ELSIF p_check = 'SHORT_FLOW' THEN
      SELECT COUNT(*) INTO l_cnt FROM afh_workflow_transitions
       WHERE (from_status_code, to_status_code) IN (('NEW', 'IN_PROGRESS'), ('NEW', 'RESOLVED'), ('NEW', 'MORE_INFO'),
                                                     ('IN_PROGRESS', 'MORE_INFO'), ('MORE_INFO', 'IN_PROGRESS'), ('MORE_INFO', 'RESOLVED'));
    ELSIF p_check = 'SETTINGS' THEN
      SELECT COUNT(*) INTO l_cnt FROM afh_install_config
       WHERE config_key IN ('OWN_TICKETS_ONLY', 'SOURCE_LINK_AUDIENCE');
    ELSIF p_check = 'WAITING' THEN
      SELECT COUNT(*) INTO l_cnt FROM user_tab_columns WHERE table_name = 'AFH_V_WORKLOAD' AND column_name = 'WAITING_COUNT';
    ELSE
      SELECT COUNT(*) INTO l_cnt FROM afh_notification_templates WHERE event_code = 'REJECTION';
    END IF;
    RETURN l_cnt;
  END row_count;
BEGIN
  DBMS_UTILITY.compile_schema(schema => USER, compile_all => FALSE);
  SELECT COUNT(*), LISTAGG(object_type || ' ' || object_name, ', ') WITHIN GROUP (ORDER BY object_name)
    INTO l_invalid, l_msg
    FROM user_objects
   WHERE status = 'INVALID' AND object_name LIKE 'AFH%' AND object_name NOT LIKE 'AFH\_TEST\_%' ESCAPE '\';
  IF l_invalid > 0 THEN
    RAISE_APPLICATION_ERROR(-20909, 'AFH-INS-009: ' || l_invalid || ' invalid object(s): ' || l_msg);
  END IF;
  DBMS_OUTPUT.put_line('ok: 0 invalid AFH objects');
  check_that(row_count('REJECT_NEW') = 1, 'Reject is offered on New tickets, reason required');
  check_that(row_count('TEMPLATES') = 2, 'two REJECTION templates');
  check_that(afh_notification_pkg.is_important_event('REJECTION'), 'rejection is an Important event');
  check_that(afh_notification_pkg.is_important_event('INFO_RESPONSE'), 'the answer to an information request is an Important event');
  check_that(row_count('WAITING') = 1, 'workload counts tickets waiting on the reporter');
  check_that(row_count('SHORT_FLOW') = 6, 'short workflow: six new transitions');
  check_that(row_count('SETTINGS') = 2, 'settings OWN_TICKETS_ONLY and SOURCE_LINK_AUDIENCE');
  DBMS_OUTPUT.put_line('ok: OWN_TICKETS_ONLY ' || NVL(afh_security_pkg.config_value('OWN_TICKETS_ONLY'), 'N')
    || ', SOURCE_LINK_AUDIENCE ' || NVL(afh_security_pkg.config_value('SOURCE_LINK_AUDIENCE'), 'ALL'));
  DBMS_OUTPUT.put_line('ok: Act As mode ' || afh_security_int_pkg.act_as_mode
    || ', lock ' || CASE WHEN afh_security_pkg.config_yn('ACT_AS_PERMITTED', 'N') = 'Y' THEN 'open' ELSE 'closed' END);
  DBMS_OUTPUT.put_line(on_commit_state);
  DBMS_OUTPUT.put_line('ok: mail worker ' || worker_state);
END;
/
PROMPT ==== Release 1.0.75 database changes complete
