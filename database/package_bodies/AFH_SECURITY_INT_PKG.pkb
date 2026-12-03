CREATE OR REPLACE PACKAGE BODY afh_security_int_pkg AS
  -- ---------------------------------------------------------------------------
  -- Administrative mutations behind AFH_SECURITY_PKG. Authorization and error
  -- raising are delegated back to AFH_SECURITY_PKG so role logic stays in one
  -- place. No COMMIT; the caller controls the transaction.
  -- ---------------------------------------------------------------------------

  c_ts_format CONSTANT VARCHAR2(40) := 'YYYY-MM-DD"T"HH24:MI:SS';

  -- =========================================================== act as
  FUNCTION act_as_mode RETURN VARCHAR2 IS
    l_mode VARCHAR2(30 CHAR);
  BEGIN
    IF afh_security_pkg.config_yn('ACT_AS_PERMITTED', 'N') <> 'Y' THEN
      RETURN c_act_as_off;
    END IF;
    l_mode := SUBSTR(UPPER(TRIM(afh_security_pkg.config_value('ACT_AS_MODE'))), 1, 30);
    RETURN CASE WHEN l_mode IN (c_act_as_admin, c_act_as_all) THEN l_mode ELSE c_act_as_off END;
  END act_as_mode;

  -- Value to store for ACT_AS_MODE.
  FUNCTION checked_act_as_mode(p_value IN VARCHAR2) RETURN VARCHAR2 IS
    l_mode VARCHAR2(4000) := UPPER(TRIM(p_value));
  BEGIN
    IF l_mode IS NULL OR l_mode NOT IN (c_act_as_off, c_act_as_admin, c_act_as_all) THEN
      afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001, 'ACT_AS_MODE must be OFF, ADMIN or ALL.');
    END IF;
    IF l_mode <> c_act_as_off AND afh_security_pkg.config_yn('ACT_AS_PERMITTED', 'N') <> 'Y' THEN
      afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001,
        'Act As is locked on this installation, so it stays OFF.');
    END IF;
    RETURN l_mode;
  END checked_act_as_mode;

  -- =========================================================== configuration
  FUNCTION config_choices(p_key IN VARCHAR2) RETURN VARCHAR2 IS
  BEGIN
    RETURN CASE UPPER(TRIM(p_key))
             WHEN 'ACT_AS_MODE'          THEN c_act_as_off || ':' || c_act_as_admin || ':' || c_act_as_all
             WHEN 'SOURCE_LINK_AUDIENCE' THEN 'ALL:DEVELOPER:ADMIN:NOBODY'
           END;
  END config_choices;

  FUNCTION sees_all_tickets_yn RETURN VARCHAR2 IS
  BEGIN
    RETURN CASE WHEN afh_security_pkg.config_yn('OWN_TICKETS_ONLY', 'N') <> 'Y'
                  OR afh_security_pkg.is_developer_or_above THEN 'Y' ELSE 'N' END;
  END sees_all_tickets_yn;

  FUNCTION ticket_visible_yn(p_ticket_id IN NUMBER) RETURN VARCHAR2 IS
    l_me  NUMBER := afh_security_pkg.current_user_id;
    l_cnt PLS_INTEGER;
  BEGIN
    IF sees_all_tickets_yn = 'Y' THEN
      RETURN 'Y';
    END IF;
    SELECT COUNT(*) INTO l_cnt
      FROM afh_tickets t
     WHERE t.ticket_id = p_ticket_id
       AND (t.reporter_user_id = l_me OR t.assignee_user_id = l_me
            OR EXISTS (SELECT 1 FROM afh_followers f WHERE f.ticket_id = t.ticket_id AND f.user_id = l_me)
            OR EXISTS (SELECT 1 FROM afh_tasks k
                        WHERE k.ticket_id = t.ticket_id AND k.user_id = l_me AND k.state_code = 'OPEN'));
    RETURN CASE WHEN l_cnt > 0 THEN 'Y' ELSE 'N' END;
  END ticket_visible_yn;

  FUNCTION source_link_visible_yn RETURN VARCHAR2 IS
  BEGIN
    RETURN CASE NVL(UPPER(TRIM(afh_security_pkg.config_value('SOURCE_LINK_AUDIENCE'))), 'ALL')
             WHEN 'NOBODY'    THEN 'N'
             WHEN 'ADMIN'     THEN afh_security_pkg.is_admin_yn
             WHEN 'DEVELOPER' THEN CASE WHEN afh_security_pkg.is_developer_or_above THEN 'Y' ELSE 'N' END
             ELSE 'Y'
           END;
  END source_link_visible_yn;

  PROCEDURE validate_config_value(p_key IN VARCHAR2, p_data_type IN VARCHAR2, p_value IN VARCHAR2) IS
    l_num NUMBER;
  BEGIN
    IF p_value IS NULL THEN
      RETURN;
    END IF;
    CASE p_data_type
      WHEN 'NUMBER' THEN
        BEGIN
          l_num := TO_NUMBER(p_value);
        EXCEPTION
          WHEN VALUE_ERROR OR INVALID_NUMBER THEN
            afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001, p_key || ' must be a number.');
        END;
      WHEN 'CHOICE' THEN
        IF INSTR(':' || config_choices(p_key) || ':', ':' || p_value || ':') = 0 THEN
          afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001,
            p_key || ' must be one of ' || REPLACE(config_choices(p_key), ':', ', ') || '.');
        END IF;
      WHEN 'YN' THEN
        IF p_value NOT IN ('Y', 'N') THEN
          afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001, p_key || ' must be Y or N.');
        END IF;
      WHEN 'COLOR' THEN
        IF NOT afh_theme_pkg.is_valid_value('COLOR', p_value) THEN
          afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001,
            p_key || ' must be a hex color such as #1F4E79.');
        END IF;
      WHEN 'LENGTH' THEN
        IF NOT afh_theme_pkg.is_valid_value('LENGTH', p_value) THEN
          afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001,
            p_key || ' must be a length such as 6px, 0.5rem or 1em.');
        END IF;
      WHEN 'FONT' THEN
        IF NOT afh_theme_pkg.is_valid_value('FONT', p_value) THEN
          afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001,
            p_key || ' must be a font stack of installed font names.');
        END IF;
      ELSE
        -- TEXT, URL and LIST are unvalidated free text. They must never be rendered into
        -- markup or a stylesheet; only COLOR, LENGTH and FONT may reach a <style> element.
        -- See docs/decisions/007 and afh_theme_pkg.style_block.
        NULL;
    END CASE;
  END validate_config_value;

  FUNCTION config_facts(p_key IN VARCHAR2, p_value IN VARCHAR2, p_is_secret IN VARCHAR2) RETURN CLOB IS
  BEGIN
    RETURN afh_audit_pkg.json_obj(
      apex_t_varchar2('config_key', 'value'),
      apex_t_varchar2(p_key, CASE WHEN p_is_secret = 'Y' AND p_value IS NOT NULL THEN '[redacted]' ELSE p_value END));
  END config_facts;

  PROCEDURE set_config(p_key IN VARCHAR2, p_value IN VARCHAR2) IS
    l_key VARCHAR2(30 CHAR) := UPPER(TRIM(p_key));
    l_row afh_install_config%ROWTYPE;
    l_value afh_install_config.config_value%TYPE := p_value;
  BEGIN
    afh_security_pkg.assert_admin;
    afh_security_pkg.assert_not_acting('change settings');
    BEGIN
      SELECT * INTO l_row FROM afh_install_config WHERE config_key = l_key FOR UPDATE;
    EXCEPTION
      WHEN NO_DATA_FOUND THEN
        afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001, 'Unknown configuration setting.');
    END;
    IF l_row.is_editable = 'N' THEN
      afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001, 'Setting ' || l_key || ' cannot be changed.');
    END IF;
    IF l_row.data_type IN ('CHOICE', 'YN') THEN
      l_value := UPPER(TRIM(p_value));
    END IF;
    IF l_key = 'ACT_AS_MODE' THEN
      l_value := checked_act_as_mode(p_value);
    END IF;
    validate_config_value(l_key, l_row.data_type, l_value);
    UPDATE afh_install_config SET config_value = l_value WHERE config_id = l_row.config_id;
    afh_audit_pkg.log_event(
      p_entity_type  => afh_audit_pkg.c_entity_config,
      p_entity_id    => l_row.config_id,
      p_event_code   => 'CONFIG_CHANGED',
      p_before_facts => config_facts(l_key, l_row.config_value, l_row.is_secret),
      p_after_facts  => config_facts(l_key, l_value, l_row.is_secret),
      p_summary      => 'Setting ' || l_key || ' changed',
      p_is_public    => 'N');
  END set_config;

  PROCEDURE set_nav_entry(p_entry_code IN VARCHAR2, p_audience_code IN VARCHAR2, p_is_active IN VARCHAR2) IS
    l_row      afh_nav_entries%ROWTYPE;
    l_audience VARCHAR2(4000) := UPPER(TRIM(p_audience_code));
    l_active   VARCHAR2(4000) := UPPER(TRIM(p_is_active));
  BEGIN
    afh_security_pkg.assert_admin;
    afh_security_pkg.assert_not_acting('change the menu');
    BEGIN
      SELECT * INTO l_row FROM afh_nav_entries
       WHERE entry_code = UPPER(TRIM(p_entry_code)) AND list_code = 'MENU'
         AND entry_code <> 'ADMIN' AND NVL(parent_entry_code, '-') <> 'ADMIN'
         FOR UPDATE;
    EXCEPTION
      WHEN NO_DATA_FOUND THEN
        afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001, 'This menu entry cannot be changed.');
    END;
    IF l_audience IS NULL OR l_audience NOT IN ('AUTHENTICATED', 'DEVELOPER_OR_ABOVE', 'APP_OWNER_OR_ADMIN', 'ADMIN') THEN
      afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001, 'Unknown audience.');
    END IF;
    IF l_active IS NULL OR l_active NOT IN ('Y', 'N') THEN
      afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001, 'Shown must be Y or N.');
    END IF;
    UPDATE afh_nav_entries SET audience_code = l_audience, is_active = l_active
     WHERE nav_entry_id = l_row.nav_entry_id;
    afh_audit_pkg.log_event(
      p_entity_type  => afh_audit_pkg.c_entity_config,
      p_entity_id    => l_row.nav_entry_id,
      p_event_code   => 'NAV_CHANGED',
      p_before_facts => afh_audit_pkg.json_obj(apex_t_varchar2('entry_code', 'audience_code', 'is_active'),
                                               apex_t_varchar2(l_row.entry_code, l_row.audience_code, l_row.is_active)),
      p_after_facts  => afh_audit_pkg.json_obj(apex_t_varchar2('entry_code', 'audience_code', 'is_active'),
                                               apex_t_varchar2(l_row.entry_code, l_audience, l_active)),
      p_summary      => 'Menu entry ' || l_row.label || ' changed',
      p_is_public    => 'N');
  END set_nav_entry;

  -- =========================================================== users
  FUNCTION lock_user(p_user_id IN NUMBER) RETURN afh_users%ROWTYPE IS
    l_row afh_users%ROWTYPE;
  BEGIN
    SELECT * INTO l_row FROM afh_users WHERE user_id = p_user_id FOR UPDATE;
    RETURN l_row;
  EXCEPTION
    WHEN NO_DATA_FOUND THEN
      afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001, 'Unknown user.');
  END lock_user;

  FUNCTION user_facts(p_display_name IN VARCHAR2, p_email IN VARCHAR2, p_is_active IN VARCHAR2) RETURN CLOB IS
  BEGIN
    RETURN afh_audit_pkg.json_obj(
      apex_t_varchar2('display_name', 'email', 'is_active'),
      apex_t_varchar2(p_display_name, p_email, p_is_active));
  END user_facts;

  PROCEDURE update_user(p_user_id IN NUMBER, p_display_name IN VARCHAR2, p_email IN VARCHAR2) IS
    l_row afh_users%ROWTYPE;
  BEGIN
    afh_security_pkg.assert_admin;
    afh_security_pkg.assert_not_acting('edit users');
    l_row := lock_user(p_user_id);
    UPDATE afh_users
       SET display_name = SUBSTR(p_display_name, 1, 255),
           email        = afh_security_pkg.normalize_email(p_email)
     WHERE user_id = p_user_id;
    afh_audit_pkg.log_event(
      p_entity_type  => afh_audit_pkg.c_entity_user,
      p_entity_id    => p_user_id,
      p_event_code   => 'USER_UPDATED',
      p_before_facts => user_facts(l_row.display_name, l_row.email, l_row.is_active),
      p_after_facts  => user_facts(SUBSTR(p_display_name, 1, 255), afh_security_pkg.normalize_email(p_email), l_row.is_active),
      p_summary      => 'User ' || l_row.subject_canonical || ' updated',
      p_is_public    => 'N');
  END update_user;

  PROCEDURE set_user_active(p_user_id IN NUMBER, p_is_active IN VARCHAR2) IS
    l_row afh_users%ROWTYPE;
  BEGIN
    IF p_is_active IS NULL OR p_is_active NOT IN ('Y', 'N') THEN
      afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001, 'Active flag must be Y or N.');
    END IF;
    afh_security_pkg.assert_admin;
    afh_security_pkg.assert_not_acting('activate or deactivate users');
    l_row := lock_user(p_user_id);
    IF l_row.is_active = p_is_active THEN
      RETURN;   -- nothing changes, nothing to audit
    END IF;
    UPDATE afh_users SET is_active = p_is_active WHERE user_id = p_user_id;
    afh_audit_pkg.log_event(
      p_entity_type  => afh_audit_pkg.c_entity_user,
      p_entity_id    => p_user_id,
      p_event_code   => CASE WHEN p_is_active = 'Y' THEN 'USER_ACTIVATED' ELSE 'USER_DEACTIVATED' END,
      p_before_facts => user_facts(l_row.display_name, l_row.email, l_row.is_active),
      p_after_facts  => user_facts(l_row.display_name, l_row.email, p_is_active),
      p_summary      => 'User ' || l_row.subject_canonical ||
                        CASE WHEN p_is_active = 'Y' THEN ' activated' ELSE ' deactivated' END,
      p_is_public    => 'N');
  END set_user_active;

  -- =========================================================== roles
  FUNCTION role_facts(
    p_user_id         IN NUMBER,
    p_role_code       IN VARCHAR2,
    p_application_id  IN NUMBER,
    p_effective_date  IN TIMESTAMP WITH LOCAL TIME ZONE,
    p_expiration_date IN TIMESTAMP WITH LOCAL TIME ZONE) RETURN CLOB IS
  BEGIN
    RETURN afh_audit_pkg.json_obj(
      apex_t_varchar2('user_id', 'role_code', 'application_id', 'effective_date', 'expiration_date'),
      apex_t_varchar2(TO_CHAR(p_user_id), p_role_code, TO_CHAR(p_application_id),
                      TO_CHAR(p_effective_date, c_ts_format), TO_CHAR(p_expiration_date, c_ts_format)));
  END role_facts;

  PROCEDURE validate_grant(
    p_role_code       IN VARCHAR2,
    p_application_id  IN NUMBER,
    p_effective_date  IN TIMESTAMP WITH LOCAL TIME ZONE,
    p_expiration_date IN TIMESTAMP WITH LOCAL TIME ZONE) IS
    l_cnt PLS_INTEGER;
  BEGIN
    IF p_role_code IS NULL OR p_role_code NOT IN (
         afh_security_pkg.c_role_user, afh_security_pkg.c_role_tester, afh_security_pkg.c_role_developer,
         afh_security_pkg.c_role_app_owner, afh_security_pkg.c_role_admin) THEN
      afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001, 'Unknown role code.');
    END IF;
    IF p_role_code = afh_security_pkg.c_role_admin AND p_application_id IS NOT NULL THEN
      afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001,
        'The administrator role applies to the whole installation, not one application.');
    END IF;
    IF p_effective_date IS NOT NULL AND p_expiration_date IS NOT NULL AND p_expiration_date <= p_effective_date THEN
      afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001,
        'The expiration date must be after the effective date.');
    END IF;
    IF p_application_id IS NOT NULL THEN
      SELECT COUNT(*) INTO l_cnt FROM afh_applications WHERE application_id = p_application_id;
      IF l_cnt = 0 THEN
        afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001, 'Unknown application.');
      END IF;
    END IF;
  END validate_grant;

  PROCEDURE grant_role(
    p_user_id        IN NUMBER,
    p_role_code      IN VARCHAR2,
    p_application_id IN NUMBER DEFAULT NULL,
    p_effective_date IN TIMESTAMP WITH LOCAL TIME ZONE DEFAULT NULL,
    p_expiration_date IN TIMESTAMP WITH LOCAL TIME ZONE DEFAULT NULL) IS
    l_role VARCHAR2(30 CHAR) := UPPER(TRIM(p_role_code));
    l_user afh_users%ROWTYPE;
    l_id   NUMBER;
  BEGIN
    afh_security_pkg.assert_admin;
    afh_security_pkg.assert_not_acting('grant roles');
    validate_grant(l_role, p_application_id, p_effective_date, p_expiration_date);
    l_user := lock_user(p_user_id);
    BEGIN
      INSERT INTO afh_user_roles (user_id, role_code, application_id, effective_date, expiration_date)
      VALUES (p_user_id, l_role, p_application_id, p_effective_date, p_expiration_date)
      RETURNING user_role_id INTO l_id;
    EXCEPTION
      WHEN DUP_VAL_ON_INDEX THEN
        afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001,
          'This role is already granted to the user for that scope.');
    END;
    afh_audit_pkg.log_event(
      p_entity_type => afh_audit_pkg.c_entity_user_role,
      p_entity_id   => l_id,
      p_event_code  => 'ROLE_GRANTED',
      p_after_facts => role_facts(p_user_id, l_role, p_application_id, p_effective_date, p_expiration_date),
      p_summary     => 'Role ' || l_role || ' granted to ' || l_user.subject_canonical,
      p_is_public   => 'N');
  END grant_role;

  PROCEDURE revoke_role(p_user_role_id IN NUMBER) IS
    l_row  afh_user_roles%ROWTYPE;
    l_user afh_users%ROWTYPE;
  BEGIN
    afh_security_pkg.assert_admin;
    afh_security_pkg.assert_not_acting('revoke roles');
    BEGIN
      SELECT * INTO l_row FROM afh_user_roles WHERE user_role_id = p_user_role_id FOR UPDATE;
    EXCEPTION
      WHEN NO_DATA_FOUND THEN
        afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001, 'Unknown role grant.');
    END;
    l_user := lock_user(l_row.user_id);
    -- An administrator cannot remove their own admin role: it locks them out until another
    -- administrator restores it, and the last administrator could lock everyone out.
    IF l_row.role_code = afh_security_pkg.c_role_admin AND l_row.user_id = afh_security_pkg.current_user_id THEN
      afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001,
        'You cannot remove your own administrator role. Ask another administrator to do it.');
    END IF;
    DELETE FROM afh_user_roles WHERE user_role_id = p_user_role_id;
    afh_audit_pkg.log_event(
      p_entity_type  => afh_audit_pkg.c_entity_user_role,
      p_entity_id    => p_user_role_id,
      p_event_code   => 'ROLE_REVOKED',
      p_before_facts => role_facts(l_row.user_id, l_row.role_code, l_row.application_id,
                                   l_row.effective_date, l_row.expiration_date),
      p_summary      => 'Role ' || l_row.role_code || ' revoked from ' || l_user.subject_canonical,
      p_is_public    => 'N');
  END revoke_role;

END afh_security_int_pkg;
/
