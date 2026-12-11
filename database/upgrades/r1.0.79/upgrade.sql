-- =============================================================================
-- APEX Feedback Hub - database changes from application Release 1.0.75 / 1.0.76 to 1.0.79
-- Product version stays 0.1.1. Run as the product schema (AFH) with SQLcl or SQL*Plus
-- from this directory:
--     cd database/upgrades/r1.0.79 && sql afh@<db> @upgrade.sql
-- Safe on 1.0.75 and 1.0.76, and safe to run again. Commits at the end.
-- Release 1.0.79 also needs the application import (pages 65, 67, 610, 650 and the static file afh_faq.html).
--
-- What changes (design docs/superpowers/specs/2026-12-11-mail-recipients-design.md):
--   * each EMAIL template says who gets the mail (to_reporter .. to_actor); the starting
--     settings are applied once, when the columns are added, and never overwrite a choice
--   * a mail that is not sent is recorded as state SKIPPED with skip_reason
--   * one mail per status change, mute keeps task mail, stale mail not sent late, retry wait grows
--   * AFH_APPLICATIONS.hub_app_id: mail links go to the Hub the host's users open
-- =============================================================================
SET DEFINE OFF
SET VERIFY OFF
SET FEEDBACK OFF
SET SERVEROUTPUT ON SIZE UNLIMITED
SET ECHO OFF
WHENEVER SQLERROR EXIT FAILURE ROLLBACK
WHENEVER OSERROR  EXIT FAILURE ROLLBACK

PROMPT ==== APEX Feedback Hub database changes for Release 1.0.79
DECLARE
  l_version afh_install_config.config_value%TYPE;
  l_cnt     PLS_INTEGER;
BEGIN
  SELECT MAX(config_value) INTO l_version FROM afh_install_config WHERE config_key = 'PRODUCT_VERSION';
  IF l_version IS NULL OR l_version <> '0.1.1' THEN
    RAISE_APPLICATION_ERROR(-20905, 'AFH-INS-005: this script needs product version 0.1.1; found ' || NVL(l_version, 'none') || '. Nothing was changed.');
  END IF;
  -- view column added in Release 1.0.75
  SELECT COUNT(*) INTO l_cnt FROM user_tab_columns WHERE table_name = 'AFH_V_WORKLOAD' AND column_name = 'WAITING_COUNT';
  IF l_cnt = 0 THEN
    RAISE_APPLICATION_ERROR(-20905, 'AFH-INS-005: run the Release 1.0.75 upgrade first (database/upgrades/r1.0.75). Nothing was changed.');
  END IF;
END;
/
PROMPT ---- tables (new columns; the starting recipient settings are set once here)
@@../../tables/AFH_NOTIFICATION_TEMPLATES.sql
@@../../tables/AFH_NOTIFICATIONS.sql
@@../../tables/AFH_APPLICATIONS.sql
PROMPT ---- constraints
@@../../constraints/AFH_NOTIFICATIONS_cons.sql
@@../../constraints/AFH_NOTIFICATION_TEMPLATES_cons.sql
PROMPT ---- package specifications
@@../../packages/AFH_NOTIFICATION_INT_PKG.pks
@@../../packages/AFH_NOTIFICATION_PKG.pks
@@../../packages/AFH_REGISTRY_PKG.pks
PROMPT ---- views
@@../../views/AFH_V_TEMPLATES.sql
@@../../views/AFH_V_MAIL_LOG.sql
@@../../views/AFH_V_APPLICATIONS.sql
PROMPT ---- package bodies
@@../../package_bodies/AFH_NOTIFICATION_INT_PKG.pkb
@@../../package_bodies/AFH_NOTIFICATION_PKG.pkb
@@../../package_bodies/AFH_REGISTRY_PKG.pkb
@@../../package_bodies/AFH_WORKFLOW_INT_PKG.pkb
PROMPT ---- seed
@@../../seed/10_config.sql
@@../../seed/40_templates.sql
COMMIT;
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

  FUNCTION col_count(p_table IN VARCHAR2, p_columns IN VARCHAR2) RETURN PLS_INTEGER IS
    l_cnt PLS_INTEGER;
  BEGIN
    SELECT COUNT(*) INTO l_cnt FROM user_tab_columns
     WHERE table_name = p_table
       AND column_name IN (SELECT column_value FROM TABLE(apex_string.split(p_columns, ',')));
    RETURN l_cnt;
  END col_count;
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
  check_that(col_count('AFH_NOTIFICATION_TEMPLATES', 'TO_REPORTER,TO_ASSIGNEE,TO_OWNER,TO_TARGET,TO_FOLLOWERS,TO_ACTOR') = 6,
             'templates carry the six recipient columns');
  check_that(col_count('AFH_NOTIFICATIONS', 'SKIP_REASON') = 1, 'notifications carry skip_reason');
  check_that(col_count('AFH_APPLICATIONS', 'HUB_APP_ID') = 1, 'applications carry hub_app_id');
  check_that(afh_security_pkg.config_value('MAIL_STALE_HOURS') IS NOT NULL, 'setting MAIL_STALE_HOURS');
  FOR r IN (SELECT event_label, recipients_label, is_active
              FROM afh_v_templates
             WHERE channel_code = 'EMAIL' AND event_code IN ('NEW_TICKET', 'ASSIGNMENT', 'RESOLUTION', 'CLOSURE')
             ORDER BY event_code) LOOP
    DBMS_OUTPUT.put_line('ok: ' || r.event_label || ' mails ' || r.recipients_label
                         || CASE WHEN r.is_active = 'N' THEN ' - template INACTIVE, nothing is sent' END);
  END LOOP;
  DBMS_OUTPUT.put_line('ok: MAIL_ENABLED ' || NVL(afh_security_pkg.config_value('MAIL_ENABLED'), 'N')
    || ', FEEDBACK_APP_ID ' || afh_security_pkg.config_value('FEEDBACK_APP_ID'));
END;
/
PROMPT ==== Release 1.0.79 database changes complete
