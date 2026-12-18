-- =============================================================================
-- APEX Feedback Hub - database changes from application Release 1.0.86 or 1.0.87 to 1.0.89
-- Product version stays 0.1.1. Run as the product schema (AFH) with SQLcl or SQL*Plus
-- from this directory:
--     cd database/upgrades/r1.0.89 && sql afh@<db> @upgrade.sql
-- From 1.0.82: run ../r1.0.86/upgrade.sql first; from 1.0.75, 1.0.76 or 1.0.79 run
-- ../r1.0.82/upgrade.sql before that. From 1.0.86 the 1.0.87 step is not needed: this script
-- reloads the same mail package. Safe to run again. Commits at the end.
-- (Running database/install/install.sql in place does the same.)
-- Then import the 1.0.89 application. (1.0.88 was an intermediate import, never released.)
--
-- What changes:
--   * Each registered application can hold a distribution list for e-mail
--     (AFH_APPLICATIONS.mail_list), set on its Application page by a Hub administrator.
--   * Templates get the recipient "The application's distribution list"
--     (AFH_NOTIFICATION_TEMPLATES.to_app_list), switched on for the New ticket e-mail.
--     An application with no list gets no extra mail.
--   * A mail to a list address has no Hub user behind it (AFH_NOTIFICATIONS.recipient_email,
--     recipient_user_id empty, e-mail only); the Mail log shows it as "Distribution list: <address>".
-- =============================================================================
SET DEFINE OFF
SET VERIFY OFF
SET FEEDBACK OFF
SET SERVEROUTPUT ON SIZE UNLIMITED
SET ECHO OFF
WHENEVER SQLERROR EXIT FAILURE ROLLBACK
WHENEVER OSERROR  EXIT FAILURE ROLLBACK

PROMPT ==== APEX Feedback Hub database changes for Release 1.0.89
DECLARE
  l_version afh_install_config.config_value%TYPE;
  l_cnt     PLS_INTEGER;
BEGIN
  SELECT MAX(config_value) INTO l_version FROM afh_install_config WHERE config_key = 'PRODUCT_VERSION';
  IF l_version IS NULL OR l_version <> '0.1.1' THEN
    RAISE_APPLICATION_ERROR(-20905, 'AFH-INS-005: this script needs product version 0.1.1; found ' || NVL(l_version, 'none') || '. Nothing was changed.');
  END IF;
  -- setting added in Release 1.0.86
  SELECT COUNT(*) INTO l_cnt FROM afh_install_config WHERE config_key = 'REPORTER_HUB_ACCESS';
  IF l_cnt = 0 THEN
    RAISE_APPLICATION_ERROR(-20905, 'AFH-INS-005: run the Release 1.0.86 upgrade first (database/upgrades/r1.0.86). Nothing was changed.');
  END IF;
END;
/
PROMPT ---- tables and constraints
@@../../tables/AFH_APPLICATIONS.sql
@@../../tables/AFH_NOTIFICATION_TEMPLATES.sql
@@../../tables/AFH_NOTIFICATIONS.sql
@@../../constraints/AFH_NOTIFICATION_TEMPLATES_cons.sql
@@../../constraints/AFH_NOTIFICATIONS_cons.sql
PROMPT ---- package specs
@@../../packages/AFH_REGISTRY_PKG.pks
@@../../packages/AFH_NOTIFICATION_INT_PKG.pks
@@../../packages/AFH_NOTIFICATION_LIST_PKG.pks
@@../../packages/AFH_NOTIFICATION_PKG.pks
PROMPT ---- views
@@../../views/AFH_V_APPLICATIONS.sql
@@../../views/AFH_V_TEMPLATES.sql
@@../../views/AFH_V_MAIL_LOG.sql
@@../../views/AFH_V_MAIL_FAILURES.sql
PROMPT ---- package bodies
@@../../package_bodies/AFH_REGISTRY_PKG.pkb
@@../../package_bodies/AFH_NOTIFICATION_INT_PKG.pkb
@@../../package_bodies/AFH_NOTIFICATION_LIST_PKG.pkb
@@../../package_bodies/AFH_NOTIFICATION_PKG.pkb
COMMIT;
PROMPT ---- verify
DECLARE
  l_invalid PLS_INTEGER;
  l_msg     VARCHAR2(4000);
  l_cnt     PLS_INTEGER;
  l_flag    VARCHAR2(1);

  PROCEDURE check_that(p_ok IN BOOLEAN, p_what IN VARCHAR2) IS
  BEGIN
    IF p_ok IS NULL OR NOT p_ok THEN
      RAISE_APPLICATION_ERROR(-20909, 'AFH-INS-009: ' || p_what);
    END IF;
    DBMS_OUTPUT.put_line('ok: ' || p_what);
  END check_that;

  FUNCTION col_count(p_table IN VARCHAR2, p_column IN VARCHAR2) RETURN PLS_INTEGER IS
    l_n PLS_INTEGER;
  BEGIN
    SELECT COUNT(*) INTO l_n FROM user_tab_columns WHERE table_name = p_table AND column_name = p_column;
    RETURN l_n;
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
  check_that(col_count('AFH_APPLICATIONS', 'MAIL_LIST') = 1, 'applications carry mail_list');
  check_that(col_count('AFH_NOTIFICATION_TEMPLATES', 'TO_APP_LIST') = 1, 'templates carry to_app_list');
  check_that(col_count('AFH_NOTIFICATIONS', 'RECIPIENT_EMAIL') = 1, 'notifications carry recipient_email');
  SELECT COUNT(*) INTO l_cnt FROM user_constraints WHERE constraint_name = 'AFH_NOTIFICATIONS_CK4';
  check_that(l_cnt = 1, 'AFH_NOTIFICATIONS_CK4 (an address only on e-mail)');
  SELECT MAX(to_app_list) INTO l_flag FROM afh_notification_templates
   WHERE event_code = 'NEW_TICKET' AND channel_code = 'EMAIL';
  DBMS_OUTPUT.put_line('ok: New ticket e-mail to the distribution list: ' || NVL(l_flag, 'no template row'));
  SELECT COUNT(*) INTO l_cnt FROM afh_applications WHERE mail_list IS NOT NULL;
  DBMS_OUTPUT.put_line('ok: applications with a distribution list: ' || l_cnt
    || ' (set on each Application page)');
  DBMS_OUTPUT.put_line('ok: Hub for reporters ' || afh_security_pkg.config_yn('REPORTER_HUB_ACCESS', 'Y')
    || ', MAIL_ENABLED ' || NVL(afh_security_pkg.config_value('MAIL_ENABLED'), 'N'));
END;
/
PROMPT ==== Release 1.0.89 database changes complete
