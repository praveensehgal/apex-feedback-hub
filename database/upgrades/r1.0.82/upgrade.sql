-- =============================================================================
-- APEX Feedback Hub - database changes from application Release 1.0.75, 1.0.76 or 1.0.79 to 1.0.82
-- Product version stays 0.1.1. Run as the product schema (AFH) with SQLcl or SQL*Plus
-- from this directory:
--     cd database/upgrades/r1.0.82 && sql afh@<db> @upgrade.sql
-- One script for 1.0.75, 1.0.76 and 1.0.79 (it carries the 1.0.79 changes, which are safe to
-- repeat). Safe to run again. Commits at the end.
-- Release 1.0.82 also needs the application import (the whole application: pages 1, 2, 10, 20,
-- 50, 51, 65, 67, 610, 650, the authorization scheme AFH_NOTIFY_PREFS_ON and the static files
-- afh_hub.js and afh_faq.html).
--
-- What changes since 1.0.79 (design docs/superpowers/specs/2026-12-14-slim-settings-design.md):
--   * settings FOLLOW_ENABLED, NOTIFY_PREFS_ENABLED, AFFECTED_ENABLED (YN, start at Y; a
--     value already set is kept): each switches one feature off for everyone
--   * the server refuses a switched-off action (AFH-AUTH-002); automatic following stays
--   * with notification preferences off everyone gets DEFAULT_NOTIFY_PRESET; stored mutes,
--     presets and overrides are kept for when it is switched back on
-- What 1.0.79 changed, for a database on 1.0.75 or 1.0.76
-- (design docs/superpowers/specs/2026-12-11-mail-recipients-design.md):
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

PROMPT ==== APEX Feedback Hub database changes for Release 1.0.82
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
PROMPT ---- tables (1.0.79 columns; the starting recipient settings are set once here)
@@../../tables/AFH_NOTIFICATION_TEMPLATES.sql
@@../../tables/AFH_NOTIFICATIONS.sql
@@../../tables/AFH_APPLICATIONS.sql
PROMPT ---- constraints
@@../../constraints/AFH_NOTIFICATIONS_cons.sql
@@../../constraints/AFH_NOTIFICATION_TEMPLATES_cons.sql
PROMPT ---- package specifications
@@../../packages/AFH_SECURITY_PKG.pks
@@../../packages/AFH_NOTIFICATION_INT_PKG.pks
@@../../packages/AFH_NOTIFICATION_PKG.pks
@@../../packages/AFH_REGISTRY_PKG.pks
@@../../packages/AFH_SUBMIT_PKG.pks
PROMPT ---- views
@@../../views/AFH_V_TEMPLATES.sql
@@../../views/AFH_V_MAIL_LOG.sql
@@../../views/AFH_V_APPLICATIONS.sql
PROMPT ---- package bodies
@@../../package_bodies/AFH_SECURITY_PKG.pkb
@@../../package_bodies/AFH_NOTIFICATION_INT_PKG.pkb
@@../../package_bodies/AFH_NOTIFICATION_PKG.pkb
@@../../package_bodies/AFH_REGISTRY_PKG.pkb
@@../../package_bodies/AFH_WORKFLOW_INT_PKG.pkb
@@../../package_bodies/AFH_TICKET_PKG.pkb
@@../../package_bodies/AFH_SUBMIT_PKG.pkb
PROMPT ---- seed (adds settings and templates; keeps every value already set)
@@../../seed/10_config.sql
@@../../seed/40_templates.sql
COMMIT;
PROMPT ---- verify
DECLARE
  l_invalid PLS_INTEGER;
  l_msg     VARCHAR2(4000);
  l_type    afh_install_config.data_type%TYPE;

  PROCEDURE check_that(p_ok IN BOOLEAN, p_what IN VARCHAR2) IS
  BEGIN
    IF p_ok IS NULL OR NOT p_ok THEN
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
  FOR r IN (SELECT column_value AS k FROM TABLE(apex_string.split('FOLLOW_ENABLED,NOTIFY_PREFS_ENABLED,AFFECTED_ENABLED', ','))) LOOP
    SELECT MAX(data_type) INTO l_type FROM afh_install_config WHERE config_key = r.k;
    check_that(l_type = 'YN', 'setting ' || r.k || ' (YN) = ' || NVL(afh_security_pkg.config_value(r.k), 'empty, reads Y'));
  END LOOP;
  DBMS_OUTPUT.put_line('ok: follow ' || afh_security_pkg.follow_enabled_yn
    || ', notification preferences ' || afh_security_pkg.notify_prefs_enabled_yn
    || ', affected ' || afh_security_pkg.affected_enabled_yn
    || ', default preset ' || NVL(afh_security_pkg.config_value('DEFAULT_NOTIFY_PRESET'), 'IMMEDIATE'));
  DBMS_OUTPUT.put_line('ok: MAIL_ENABLED ' || NVL(afh_security_pkg.config_value('MAIL_ENABLED'), 'N')
    || ', FEEDBACK_APP_ID ' || afh_security_pkg.config_value('FEEDBACK_APP_ID'));
END;
/
PROMPT ==== Release 1.0.82 database changes complete
