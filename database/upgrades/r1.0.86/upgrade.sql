-- =============================================================================
-- APEX Feedback Hub - database changes from application Release 1.0.82 to 1.0.86
-- Product version stays 0.1.1. Run as the product schema (AFH) with SQLcl or SQL*Plus
-- from this directory:
--     cd database/upgrades/r1.0.86 && sql afh@<db> @upgrade.sql
-- From 1.0.75, 1.0.76 or 1.0.79: run ../r1.0.82/upgrade.sql first. Safe to run again.
-- Commits at the end. (Running database/install/install.sql in place does the same.)
-- Release 1.0.86 also needs the application import (the whole application: the authorization
-- schemes AFH_CAN_OPEN_HUB and AFH_NOTIFY_PREFS_ON, pages 1, 2, 3, 10, 11, 50, 100, 101, 200, the
-- application processes DOWNLOAD and VIEW_ATTACHMENT, and the static files afh_hub.js and
-- afh_faq.html). 1.0.83, 1.0.84 and 1.0.85 were intermediate imports, never released.
-- Since Release 1.0.87 this script also reloads AFH_NOTIFICATION_PKG's body: on Oracle 19c the
-- body shipped from 1.0.79 to 1.0.86 does not compile, and reloading AFH_SECURITY_PKG's spec
-- would otherwise leave it invalid and stop the verify below with AFH-INS-009.
-- Since Release 1.0.89 it also adds the distribution-list columns and loads the registry and mail
-- packages: this tree's shared seed and mail code use them, so without them a 1.0.82 site upgraded
-- with a later bundle stops here (found in the 1.0.82 -> 1.0.86 rehearsal, 2026-12-18).
--
-- What changes (design docs/superpowers/specs/2026-12-15-hub-access-switch-design.md):
--   * setting REPORTER_HUB_ACCESS (YN, starts at Y; a value already set is kept). With N a user
--     who is not a tester, developer, application owner or administrator on any application
--     sends feedback from their application only: the Hub's other pages refuse them, they see no
--     menu, page 20 offers no "Open ticket", and their mail has no link to the ticket
--   * the "Ticket created" mail no longer says "Use the link below" (templates an administrator
--     changed are left alone)
--   * "Request information" (a move to More Information) is neither offered nor accepted on a
--     ticket whose reporter cannot open the Hub, since they could not answer it there; tickets
--     already waiting can still be moved on (Release 1.0.86)
-- =============================================================================
SET DEFINE OFF
SET VERIFY OFF
SET FEEDBACK OFF
SET SERVEROUTPUT ON SIZE UNLIMITED
SET ECHO OFF
WHENEVER SQLERROR EXIT FAILURE ROLLBACK
WHENEVER OSERROR  EXIT FAILURE ROLLBACK

PROMPT ==== APEX Feedback Hub database changes for Release 1.0.86
DECLARE
  l_version afh_install_config.config_value%TYPE;
  l_cnt     PLS_INTEGER;
BEGIN
  SELECT MAX(config_value) INTO l_version FROM afh_install_config WHERE config_key = 'PRODUCT_VERSION';
  IF l_version IS NULL OR l_version <> '0.1.1' THEN
    RAISE_APPLICATION_ERROR(-20905, 'AFH-INS-005: this script needs product version 0.1.1; found ' || NVL(l_version, 'none') || '. Nothing was changed.');
  END IF;
  -- setting added in Release 1.0.82
  SELECT COUNT(*) INTO l_cnt FROM afh_install_config WHERE config_key = 'FOLLOW_ENABLED';
  IF l_cnt = 0 THEN
    RAISE_APPLICATION_ERROR(-20905, 'AFH-INS-005: run the Release 1.0.82 upgrade first (database/upgrades/r1.0.82). Nothing was changed.');
  END IF;
END;
/
PROMPT ---- tables, constraints and packages the current mail code needs (Release 1.0.89: distribution lists)
@@../../tables/AFH_APPLICATIONS.sql
@@../../tables/AFH_NOTIFICATION_TEMPLATES.sql
@@../../tables/AFH_NOTIFICATIONS.sql
@@../../constraints/AFH_NOTIFICATION_TEMPLATES_cons.sql
@@../../constraints/AFH_NOTIFICATIONS_cons.sql
@@../../packages/AFH_REGISTRY_PKG.pks
@@../../packages/AFH_NOTIFICATION_INT_PKG.pks
@@../../packages/AFH_NOTIFICATION_LIST_PKG.pks
@@../../packages/AFH_NOTIFICATION_PKG.pks
PROMPT ---- package specifications
@@../../packages/AFH_SECURITY_PKG.pks
@@../../packages/AFH_SUBMIT_PKG.pks
@@../../packages/AFH_WORKFLOW_PKG.pks
@@../../packages/AFH_WORKFLOW_INT_PKG.pks
PROMPT ---- views
@@../../views/AFH_V_NAV_ENTRIES.sql
PROMPT ---- package bodies
@@../../package_bodies/AFH_SECURITY_PKG.pkb
@@../../package_bodies/AFH_SUBMIT_PKG.pkb
@@../../package_bodies/AFH_REGISTRY_PKG.pkb
@@../../package_bodies/AFH_NOTIFICATION_INT_PKG.pkb
@@../../package_bodies/AFH_NOTIFICATION_LIST_PKG.pkb
@@../../package_bodies/AFH_NOTIFICATION_PKG.pkb
@@../../package_bodies/AFH_WORKFLOW_PKG.pkb
@@../../package_bodies/AFH_WORKFLOW_INT_PKG.pkb
PROMPT ---- seed (adds the setting; keeps every value already set)
@@../../seed/10_config.sql
@@../../seed/40_templates.sql
COMMIT;
PROMPT ---- verify
DECLARE
  l_invalid PLS_INTEGER;
  l_msg     VARCHAR2(4000);
  l_type    afh_install_config.data_type%TYPE;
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
  SELECT MAX(data_type) INTO l_type FROM afh_install_config WHERE config_key = 'REPORTER_HUB_ACCESS';
  IF l_type IS NULL OR l_type <> 'YN' THEN
    RAISE_APPLICATION_ERROR(-20909, 'AFH-INS-009: setting REPORTER_HUB_ACCESS (YN) is missing');
  END IF;
  DBMS_OUTPUT.put_line('ok: setting REPORTER_HUB_ACCESS (YN) = '
    || NVL(afh_security_pkg.config_value('REPORTER_HUB_ACCESS'), 'empty, reads Y'));
  DBMS_OUTPUT.put_line('ok: follow ' || afh_security_pkg.follow_enabled_yn
    || ', notification preferences ' || afh_security_pkg.notify_prefs_enabled_yn
    || ', affected ' || afh_security_pkg.affected_enabled_yn
    || ', MAIL_ENABLED ' || NVL(afh_security_pkg.config_value('MAIL_ENABLED'), 'N'));
END;
/
PROMPT ==== Release 1.0.86 database changes complete
