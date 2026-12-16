-- =============================================================================
-- APEX Feedback Hub - database changes from application Release 1.0.86 to 1.0.87
-- Product version stays 0.1.1. Run as the product schema (AFH) with SQLcl or SQL*Plus
-- from this directory:
--     cd database/upgrades/r1.0.87 && sql afh@<db> @upgrade.sql
-- From 1.0.82: run ../r1.0.86/upgrade.sql first; from 1.0.75, 1.0.76 or 1.0.79 run
-- ../r1.0.82/upgrade.sql before that. Safe to run again. Commits at the end.
-- (Running database/install/install.sql in place does the same.)
-- The application import for 1.0.87 changes nothing but the version shown.
--
-- What changes:
--   * AFH_NOTIFICATION_PKG compiles on Oracle 19c again. Releases 1.0.79 to 1.0.86 used a
--     PL/SQL BOOLEAN inside the mail worker's query, which only 23ai accepts; on 19c the package
--     body stayed invalid and every Hub page failed with "Error processing computation."
--     Behavior is unchanged.
-- =============================================================================
SET DEFINE OFF
SET VERIFY OFF
SET FEEDBACK OFF
SET SERVEROUTPUT ON SIZE UNLIMITED
SET ECHO OFF
WHENEVER SQLERROR EXIT FAILURE ROLLBACK
WHENEVER OSERROR  EXIT FAILURE ROLLBACK

PROMPT ==== APEX Feedback Hub database changes for Release 1.0.87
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
PROMPT ---- package bodies
@@../../package_bodies/AFH_NOTIFICATION_PKG.pkb
COMMIT;
PROMPT ---- verify
DECLARE
  l_invalid PLS_INTEGER;
  l_msg     VARCHAR2(4000);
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
  DBMS_OUTPUT.put_line('ok: follow ' || afh_security_pkg.follow_enabled_yn
    || ', notification preferences ' || afh_security_pkg.notify_prefs_enabled_yn
    || ', affected ' || afh_security_pkg.affected_enabled_yn
    || ', Hub for reporters ' || afh_security_pkg.config_yn('REPORTER_HUB_ACCESS', 'Y')
    || ', MAIL_ENABLED ' || NVL(afh_security_pkg.config_value('MAIL_ENABLED'), 'N'));
END;
/
PROMPT ==== Release 1.0.87 database changes complete
