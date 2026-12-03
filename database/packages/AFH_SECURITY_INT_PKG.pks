CREATE OR REPLACE PACKAGE afh_security_int_pkg AUTHID DEFINER AS
  -- ---------------------------------------------------------------------------
  -- AFH_SECURITY_INT_PKG — private helper package for AFH_SECURITY_PKG. Holds the
  -- administrative mutations (configuration, users, roles) so the public security
  -- body stays within the file-size rule. Not a public API: pages and other
  -- packages call the identical subprograms on AFH_SECURITY_PKG, which delegate
  -- here. Every routine asserts AFH_ADMIN and writes one audit event.
  -- ---------------------------------------------------------------------------

  -- Act As modes (decision 017). act_as_mode is OFF unless ACT_AS_PERMITTED is Y and ACT_AS_MODE
  -- holds ADMIN or ALL; anything else counts as OFF.
  c_act_as_off   CONSTANT VARCHAR2(30) := 'OFF';
  c_act_as_admin CONSTANT VARCHAR2(30) := 'ADMIN';
  c_act_as_all   CONSTANT VARCHAR2(30) := 'ALL';
  FUNCTION act_as_mode RETURN VARCHAR2;

  -- Allowed values of a CHOICE setting, colon separated in display order; NULL for any other key.
  FUNCTION config_choices(p_key IN VARCHAR2) RETURN VARCHAR2;

  -- Ticket visibility (Jira JF-158). 'Y' while OWN_TICKETS_ONLY is not Y, or for a developer,
  -- application owner or administrator; otherwise only for tickets the user reported, is
  -- assigned, follows or has an open task on.
  FUNCTION sees_all_tickets_yn RETURN VARCHAR2;
  FUNCTION ticket_visible_yn(p_ticket_id IN NUMBER) RETURN VARCHAR2;

  -- 'Y' when the current user may see "Open the page this was reported from" (SOURCE_LINK_AUDIENCE).
  FUNCTION source_link_visible_yn RETURN VARCHAR2;

  -- Admin only; audits CONFIG_CHANGED with before/after (secret keys redacted).
  -- Errors: AFH-AUTH-002, AFH-VAL-001 (unknown key, not editable, bad value for data_type).
  PROCEDURE set_config(p_key IN VARCHAR2, p_value IN VARCHAR2);

  -- Admin only (Jira JF-158): who sees a main menu entry and whether it shows at all. Editable:
  -- MENU entries outside Administration. Audits NAV_CHANGED. An edited entry keeps its values
  -- across upgrades (seed/50_navigation.sql). Errors: AFH-AUTH-002, AFH-VAL-001.
  PROCEDURE set_nav_entry(p_entry_code IN VARCHAR2, p_audience_code IN VARCHAR2, p_is_active IN VARCHAR2);

  -- Admin only; audits USER_UPDATED. Errors: AFH-AUTH-002, AFH-VAL-001 (unknown user).
  PROCEDURE update_user(p_user_id IN NUMBER, p_display_name IN VARCHAR2, p_email IN VARCHAR2);

  -- Admin only; audits USER_ACTIVATED / USER_DEACTIVATED; no-op when unchanged.
  -- Errors: AFH-AUTH-002, AFH-VAL-001 (flag not Y/N, unknown user).
  PROCEDURE set_user_active(p_user_id IN NUMBER, p_is_active IN VARCHAR2);

  -- Admin only; audits ROLE_GRANTED (entity USER_ROLE). Errors: AFH-AUTH-002,
  -- AFH-VAL-001 (unknown role/user/application, AFH_ADMIN with an application,
  -- expiration before effective, duplicate grant).
  PROCEDURE grant_role(
    p_user_id        IN NUMBER,
    p_role_code      IN VARCHAR2,
    p_application_id IN NUMBER DEFAULT NULL,
    p_effective_date IN TIMESTAMP WITH LOCAL TIME ZONE DEFAULT NULL,
    p_expiration_date IN TIMESTAMP WITH LOCAL TIME ZONE DEFAULT NULL);

  -- Admin only; deletes the grant (roles are not history) and audits ROLE_REVOKED.
  -- Errors: AFH-AUTH-002, AFH-VAL-001 (unknown grant).
  PROCEDURE revoke_role(p_user_role_id IN NUMBER);
END afh_security_int_pkg;
/
