CREATE OR REPLACE PACKAGE BODY afh_notification_pkg AS
  -- ---------------------------------------------------------------------------
  -- AFH_NOTIFICATION_PKG body. Spec §19, WU-12, PRD §7.9.
  -- Rendering, delivery and digest assembly live in AFH_NOTIFICATION_INT_PKG.
  -- No COMMIT here except through afh_notification_int_pkg.batch_commit, which
  -- only the job entry points (process_mail_queue, send_digests) call.
  -- ---------------------------------------------------------------------------

  c_default_preset CONSTANT VARCHAR2(30) := c_preset_immediate;

  -- Counts kept per raise_event call: in-app, e-mail queued, digest, e-mail skipped.
  c_cnt_in_app  CONSTANT PLS_INTEGER := 1;
  c_cnt_email   CONSTANT PLS_INTEGER := 2;
  c_cnt_digest  CONSTANT PLS_INTEGER := 3;
  c_cnt_skipped CONSTANT PLS_INTEGER := 4;

  -- Who gets the mail of an event: the EMAIL template row (design 2026-12-11). No row keeps
  -- the earlier rule: the target plus followers, the actor left out.
  TYPE t_mail_rules IS RECORD (
    is_active    VARCHAR2(1) := 'Y',
    to_reporter  VARCHAR2(1) := 'N',
    to_assignee  VARCHAR2(1) := 'N',
    to_owner     VARCHAR2(1) := 'N',
    to_target    VARCHAR2(1) := 'Y',
    to_followers VARCHAR2(1) := 'Y',
    to_actor     VARCHAR2(1) := 'N',
    to_app_list  VARCHAR2(1) := 'N');

  c_max_retries    CONSTANT PLS_INTEGER  := 3;
  c_src_manual     CONSTANT VARCHAR2(30) := 'MANUAL';

  -- Who the last raise_event call queued a mail for, and on which ticket, so the next call can
  -- leave them out (p_dedupe_mail): a status change raises STATUS_CHANGE after its specific event.
  g_mailed        apex_t_number := apex_t_number();
  g_mailed_ticket NUMBER;

  -- ------------------------------------------------------------------ classification
  FUNCTION is_important_event(p_event_code IN VARCHAR2) RETURN BOOLEAN IS
  BEGIN
    RETURN p_event_code IN (c_ev_assignment, c_ev_mention, c_ev_info_request, c_ev_info_response,
                            c_ev_test_request, c_ev_resolution, c_ev_rejection, c_ev_reopened);
  END is_important_event;

  FUNCTION is_direct_event(p_event_code IN VARCHAR2) RETURN BOOLEAN IS
  BEGIN
    RETURN p_event_code IN (c_ev_assignment, c_ev_info_request, c_ev_test_request, c_ev_mention);
  END is_direct_event;

  -- ------------------------------------------------------------------ private helpers
  FUNCTION current_user RETURN NUMBER IS
    l_id NUMBER;
  BEGIN
    afh_security_pkg.assert_authenticated;
    l_id := afh_security_pkg.current_user_id;
    IF l_id IS NULL THEN
      afh_security_pkg.raise_error(afh_security_pkg.c_err_auth_001, 'No trusted identity is available.');
    END IF;
    RETURN l_id;
  END current_user;

  PROCEDURE assert_yn(p_value IN VARCHAR2, p_what IN VARCHAR2) IS
  BEGIN
    IF p_value IS NULL OR p_value NOT IN ('Y', 'N') THEN
      afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001, p_what || ' must be Y or N.');
    END IF;
  END assert_yn;

  PROCEDURE assert_event(p_event_code IN VARCHAR2) IS
  BEGIN
    IF NOT afh_notification_int_pkg.is_known_event(p_event_code) THEN
      afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001, 'Unknown notification event.');
    END IF;
  END assert_event;

  PROCEDURE assert_preset(p_preset_code IN VARCHAR2) IS
  BEGIN
    IF p_preset_code IS NULL OR p_preset_code NOT IN (c_preset_immediate, c_preset_important,
                                                      c_preset_daily, c_preset_weekly, c_preset_in_app) THEN
      afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001, 'Unknown notification preset.');
    END IF;
  END assert_preset;

  -- Application of a ticket; raises AFH-VAL-001 when the ticket does not exist.
  FUNCTION ticket_app(p_ticket_id IN NUMBER) RETURN NUMBER IS
    l_app NUMBER;
  BEGIN
    SELECT t.application_id INTO l_app FROM afh_tickets t WHERE t.ticket_id = p_ticket_id;
    RETURN l_app;
  EXCEPTION
    WHEN NO_DATA_FOUND THEN
      afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001, 'The ticket does not exist.');
  END ticket_app;

  PROCEDURE assert_application(p_application_id IN NUMBER) IS
    l_cnt PLS_INTEGER;
  BEGIN
    IF p_application_id IS NOT NULL THEN
      SELECT COUNT(*) INTO l_cnt FROM afh_applications a WHERE a.application_id = p_application_id;
      IF l_cnt = 0 THEN
        afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001, 'The application does not exist.');
      END IF;
    END IF;
  END assert_application;

  FUNCTION user_facts(p_user_id IN NUMBER, p_ticket_id IN NUMBER, p_extra_name IN VARCHAR2, p_extra_value IN VARCHAR2)
    RETURN CLOB IS
  BEGIN
    RETURN afh_audit_pkg.json_obj(
      apex_t_varchar2('user_id', 'ticket_id', p_extra_name),
      apex_t_varchar2(TO_CHAR(p_user_id), TO_CHAR(p_ticket_id), p_extra_value));
  END user_facts;

  -- ------------------------------------------------------------------ follows
  FUNCTION is_following(p_ticket_id IN NUMBER, p_user_id IN NUMBER DEFAULT NULL) RETURN BOOLEAN IS
    l_cnt PLS_INTEGER;
  BEGIN
    SELECT COUNT(*) INTO l_cnt
      FROM afh_followers f
     WHERE f.ticket_id = p_ticket_id
       AND f.user_id = COALESCE(p_user_id, afh_security_pkg.current_user_id);
    RETURN l_cnt > 0;
  END is_following;

  -- With NOTIFY_PREFS_ENABLED = N a stored mute is ignored (kept for when it is switched on).
  FUNCTION is_muted(p_ticket_id IN NUMBER, p_user_id IN NUMBER DEFAULT NULL) RETURN BOOLEAN IS
    l_cnt PLS_INTEGER;
  BEGIN
    IF afh_security_pkg.notify_prefs_enabled_yn = 'N' THEN
      RETURN FALSE;
    END IF;
    SELECT COUNT(*) INTO l_cnt
      FROM afh_followers f
     WHERE f.ticket_id = p_ticket_id
       AND f.user_id = COALESCE(p_user_id, afh_security_pkg.current_user_id)
       AND f.is_muted = 'Y';
    RETURN l_cnt > 0;
  END is_muted;

  -- Idempotent. Automatic follows (REPORTER, MENTION, ASSIGNMENT, COMMENT, AFFECTED,
  -- MERGE, TEST) are side effects of audited actions and write no audit of their
  -- own; only a MANUAL follow is a user decision worth a FOLLOW_CHANGED event.
  PROCEDURE follow(p_ticket_id IN NUMBER, p_user_id IN NUMBER DEFAULT NULL, p_source_code IN VARCHAR2 DEFAULT 'MANUAL') IS
    l_user NUMBER := p_user_id;
    l_app  NUMBER := ticket_app(p_ticket_id);
  BEGIN
    IF p_source_code = c_src_manual THEN
      afh_security_pkg.assert_feature('FOLLOW_ENABLED');                -- automatic follows always work
    END IF;
    IF l_user IS NULL THEN
      l_user := current_user;
    END IF;
    IF p_source_code IS NULL OR p_source_code NOT IN
       ('REPORTER', 'MANUAL', 'MENTION', 'ASSIGNMENT', 'COMMENT', 'AFFECTED', 'MERGE', 'TEST') THEN
      afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001, 'Unknown follow source.');
    END IF;
    IF is_following(p_ticket_id, l_user) THEN
      RETURN;
    END IF;
    INSERT INTO afh_followers (ticket_id, user_id, follow_source_code, is_muted)
    VALUES (p_ticket_id, l_user, p_source_code, 'N');
    IF p_source_code = c_src_manual THEN
      afh_audit_pkg.log_event(
        p_entity_type => afh_audit_pkg.c_entity_ticket, p_entity_id => p_ticket_id,
        p_event_code  => 'FOLLOW_CHANGED', p_ticket_id => p_ticket_id,
        p_after_facts => user_facts(l_user, p_ticket_id, 'following', 'Y'),
        p_summary     => 'Started following', p_is_public => 'N');
    END IF;
  END follow;

  FUNCTION is_assignee(p_ticket_id IN NUMBER, p_user_id IN NUMBER) RETURN BOOLEAN IS
    l_cnt PLS_INTEGER;
  BEGIN
    SELECT COUNT(*) INTO l_cnt FROM afh_tickets
     WHERE ticket_id = p_ticket_id AND assignee_user_id = p_user_id;
    RETURN l_cnt > 0;
  END is_assignee;

  PROCEDURE follow_required(p_ticket_id IN NUMBER, p_user_id IN NUMBER, p_source_code IN VARCHAR2) IS
  BEGIN
    follow(p_ticket_id, p_user_id, p_source_code);
    UPDATE afh_followers f SET f.is_muted = 'N'
     WHERE f.ticket_id = p_ticket_id AND f.user_id = p_user_id AND f.is_muted = 'Y';
  END follow_required;

  PROCEDURE unfollow(p_ticket_id IN NUMBER) IS
    l_user NUMBER := current_user;
    l_open PLS_INTEGER;
  BEGIN
    afh_security_pkg.assert_feature('FOLLOW_ENABLED');
    IF is_assignee(p_ticket_id, l_user) THEN
      afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001,
        'You are assigned to this ticket, so you always follow it.');
    END IF;
    SELECT COUNT(*) INTO l_open
      FROM afh_tasks k
     WHERE k.ticket_id = p_ticket_id
       AND k.user_id = l_user
       AND k.state_code = 'OPEN'
       AND k.task_type_code IN (c_ev_assignment, c_ev_info_request);
    IF l_open > 0 THEN
      afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001,
        'You cannot unfollow a ticket while you own an open assignment or information request on it.');
    END IF;
    DELETE FROM afh_followers f WHERE f.ticket_id = p_ticket_id AND f.user_id = l_user;
    IF SQL%ROWCOUNT = 0 THEN
      RETURN;
    END IF;
    afh_audit_pkg.log_event(
      p_entity_type => afh_audit_pkg.c_entity_ticket, p_entity_id => p_ticket_id,
      p_event_code  => 'FOLLOW_CHANGED', p_ticket_id => p_ticket_id,
      p_after_facts => user_facts(l_user, p_ticket_id, 'following', 'N'),
      p_summary     => 'Stopped following', p_is_public => 'N');
  END unfollow;

  PROCEDURE set_mute(p_ticket_id IN NUMBER, p_is_muted IN VARCHAR2) IS
    l_user NUMBER := current_user;
  BEGIN
    afh_security_pkg.assert_feature('NOTIFY_PREFS_ENABLED');
    assert_yn(p_is_muted, 'Mute flag');
    IF p_is_muted = 'Y' AND is_assignee(p_ticket_id, l_user) THEN
      afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001,
        'You are assigned to this ticket, so its notifications cannot be muted.');
    END IF;
    IF NOT is_following(p_ticket_id, l_user) THEN
      follow(p_ticket_id, l_user, c_src_manual);
    END IF;
    UPDATE afh_followers f
       SET f.is_muted = p_is_muted
     WHERE f.ticket_id = p_ticket_id AND f.user_id = l_user AND f.is_muted <> p_is_muted;
    IF SQL%ROWCOUNT = 0 THEN
      RETURN;
    END IF;
    afh_audit_pkg.log_event(
      p_entity_type => afh_audit_pkg.c_entity_ticket, p_entity_id => p_ticket_id,
      p_event_code  => 'MUTE_CHANGED', p_ticket_id => p_ticket_id,
      p_after_facts => user_facts(l_user, p_ticket_id, 'is_muted', p_is_muted),
      p_summary     => CASE WHEN p_is_muted = 'Y' THEN 'Muted ticket' ELSE 'Unmuted ticket' END,
      p_is_public   => 'N');
  END set_mute;

  -- ------------------------------------------------------------------ preferences
  PROCEDURE audit_pref(p_user_id IN NUMBER, p_summary IN VARCHAR2, p_facts IN CLOB) IS
  BEGIN
    afh_audit_pkg.log_event(
      p_entity_type => afh_audit_pkg.c_entity_user, p_entity_id => p_user_id,
      p_event_code  => 'PREFERENCE_CHANGED', p_after_facts => p_facts,
      p_summary     => p_summary, p_is_public => 'N');
  END audit_pref;

  FUNCTION pref_facts(p_application_id IN NUMBER, p_event_code IN VARCHAR2,
                      p_preset IN VARCHAR2, p_email IN VARCHAR2, p_in_app IN VARCHAR2) RETURN CLOB IS
  BEGIN
    RETURN afh_audit_pkg.json_obj(
      apex_t_varchar2('application_id', 'event_code', 'preset_code', 'email_enabled', 'in_app_enabled'),
      apex_t_varchar2(TO_CHAR(p_application_id), p_event_code, p_preset, p_email, p_in_app));
  END pref_facts;

  PROCEDURE set_preset(p_preset_code IN VARCHAR2, p_application_id IN NUMBER DEFAULT NULL) IS
    l_user NUMBER := current_user;
  BEGIN
    afh_security_pkg.assert_feature('NOTIFY_PREFS_ENABLED');
    assert_preset(p_preset_code);
    assert_application(p_application_id);
    UPDATE afh_notification_prefs p
       SET p.preset_code = p_preset_code
     WHERE p.user_id = l_user
       AND p.event_code IS NULL
       AND ((p_application_id IS NULL AND p.application_id IS NULL) OR p.application_id = p_application_id);
    IF SQL%ROWCOUNT = 0 THEN
      INSERT INTO afh_notification_prefs (user_id, application_id, event_code, preset_code)
      VALUES (l_user, p_application_id, NULL, p_preset_code);
    END IF;
    audit_pref(l_user, 'Notification preset set to ' || p_preset_code,
               pref_facts(p_application_id, NULL, p_preset_code, NULL, NULL));
  END set_preset;

  PROCEDURE clear_preset(p_application_id IN NUMBER) IS
    l_user NUMBER := current_user;
  BEGIN
    afh_security_pkg.assert_feature('NOTIFY_PREFS_ENABLED');
    IF p_application_id IS NULL THEN
      afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001, 'An application is required.');
    END IF;
    DELETE FROM afh_notification_prefs p
     WHERE p.user_id = l_user AND p.application_id = p_application_id AND p.event_code IS NULL;
    IF SQL%ROWCOUNT = 0 THEN
      RETURN;
    END IF;
    audit_pref(l_user, 'Application notification preset removed',
               pref_facts(p_application_id, NULL, NULL, NULL, NULL));
  END clear_preset;

  PROCEDURE set_event_override(
    p_event_code     IN VARCHAR2,
    p_email_enabled  IN VARCHAR2,
    p_in_app_enabled IN VARCHAR2,
    p_application_id IN NUMBER DEFAULT NULL) IS
    l_user NUMBER := current_user;
  BEGIN
    afh_security_pkg.assert_feature('NOTIFY_PREFS_ENABLED');
    assert_event(p_event_code);
    assert_yn(p_email_enabled, 'E-mail flag');
    assert_yn(p_in_app_enabled, 'In-app flag');
    assert_application(p_application_id);
    UPDATE afh_notification_prefs p
       SET p.email_enabled = p_email_enabled, p.in_app_enabled = p_in_app_enabled
     WHERE p.user_id = l_user
       AND p.event_code = p_event_code
       AND ((p_application_id IS NULL AND p.application_id IS NULL) OR p.application_id = p_application_id);
    IF SQL%ROWCOUNT = 0 THEN
      INSERT INTO afh_notification_prefs (user_id, application_id, event_code, email_enabled, in_app_enabled)
      VALUES (l_user, p_application_id, p_event_code, p_email_enabled, p_in_app_enabled);
    END IF;
    audit_pref(l_user, 'Notification override set for ' || p_event_code,
               pref_facts(p_application_id, p_event_code, NULL, p_email_enabled, p_in_app_enabled));
  END set_event_override;

  PROCEDURE clear_event_override(p_event_code IN VARCHAR2, p_application_id IN NUMBER DEFAULT NULL) IS
    l_user NUMBER := current_user;
  BEGIN
    afh_security_pkg.assert_feature('NOTIFY_PREFS_ENABLED');
    assert_event(p_event_code);
    DELETE FROM afh_notification_prefs p
     WHERE p.user_id = l_user
       AND p.event_code = p_event_code
       AND ((p_application_id IS NULL AND p.application_id IS NULL) OR p.application_id = p_application_id);
    IF SQL%ROWCOUNT = 0 THEN
      RETURN;
    END IF;
    audit_pref(l_user, 'Notification override removed for ' || p_event_code,
               pref_facts(p_application_id, p_event_code, NULL, NULL, NULL));
  END clear_event_override;

  -- Per-app preset -> global preset -> config DEFAULT_NOTIFY_PRESET -> IMMEDIATE.
  -- With NOTIFY_PREFS_ENABLED = N everyone is on the install default.
  FUNCTION effective_preset(p_application_id IN NUMBER DEFAULT NULL, p_user_id IN NUMBER DEFAULT NULL) RETURN VARCHAR2 IS
    l_user   NUMBER := COALESCE(p_user_id, afh_security_pkg.current_user_id);
    l_preset afh_notification_prefs.preset_code%TYPE;
  BEGIN
    IF afh_security_pkg.notify_prefs_enabled_yn = 'N' THEN
      RETURN COALESCE(afh_security_pkg.config_value('DEFAULT_NOTIFY_PRESET'), c_default_preset);
    END IF;
    SELECT MAX(p.preset_code) KEEP (DENSE_RANK FIRST ORDER BY CASE WHEN p.application_id IS NULL THEN 2 ELSE 1 END)
      INTO l_preset
      FROM afh_notification_prefs p
     WHERE p.user_id = l_user
       AND p.event_code IS NULL
       AND (p.application_id IS NULL OR p.application_id = p_application_id);
    RETURN COALESCE(l_preset, afh_security_pkg.config_value('DEFAULT_NOTIFY_PRESET'), c_default_preset);
  END effective_preset;

  PROCEDURE resolve_channels(
    p_user_id        IN  NUMBER,
    p_ticket_id      IN  NUMBER,
    p_event_code     IN  VARCHAR2,
    p_is_direct_task IN  VARCHAR2,
    o_in_app         OUT VARCHAR2,
    o_email          OUT VARCHAR2,
    o_digest         OUT VARCHAR2) IS
  BEGIN
    afh_notification_int_pkg.resolve_core(
      p_user_id, ticket_app(p_ticket_id), p_ticket_id, p_event_code, p_is_direct_task,
      o_in_app, o_email, o_digest);
  END resolve_channels;

  -- ------------------------------------------------------------------ raising events
  PROCEDURE insert_row(
    p_recipient IN NUMBER, p_ticket_id IN NUMBER, p_event_code IN VARCHAR2, p_channel IN VARCHAR2,
    p_state IN VARCHAR2, p_subject IN VARCHAR2, p_body IN CLOB, p_digest IN VARCHAR2,
    p_actor IN NUMBER, p_task_id IN NUMBER, p_link IN VARCHAR2, p_skip_reason IN VARCHAR2 DEFAULT NULL) IS
  BEGIN
    INSERT INTO afh_notifications (
      recipient_user_id, ticket_id, event_code, channel_code, state_code, subject, body,
      delivery_attempts, digest_frequency, actor_user_id, task_id, link_target, skip_reason)
    VALUES (
      p_recipient, p_ticket_id, p_event_code, p_channel, p_state, p_subject, p_body,
      0, p_digest, p_actor, p_task_id, p_link, p_skip_reason);
  END insert_row;

  FUNCTION mail_rules(p_event_code IN VARCHAR2) RETURN t_mail_rules IS
    l_r t_mail_rules;
  BEGIN
    SELECT t.is_active, t.to_reporter, t.to_assignee, t.to_owner, t.to_target, t.to_followers, t.to_actor, t.to_app_list
      INTO l_r.is_active, l_r.to_reporter, l_r.to_assignee, l_r.to_owner, l_r.to_target, l_r.to_followers,
           l_r.to_actor, l_r.to_app_list
      FROM afh_notification_templates t
     WHERE t.event_code = p_event_code AND t.channel_code = 'EMAIL';
    RETURN l_r;
  EXCEPTION
    WHEN NO_DATA_FOUND THEN RETURN l_r;
  END mail_rules;

  -- An inactive IN_APP template creates no in-app row. No row: active (built-in fallback text).
  FUNCTION in_app_active(p_event_code IN VARCHAR2) RETURN BOOLEAN IS
    l_active afh_notification_templates.is_active%TYPE;
  BEGIN
    SELECT MAX(t.is_active) INTO l_active
      FROM afh_notification_templates t
     WHERE t.event_code = p_event_code AND t.channel_code = 'IN_APP';
    RETURN NVL(l_active, 'Y') = 'Y';
  END in_app_active;

  -- One in-app/digest recipient: decide channels, render, insert rows. Counts in/out.
  PROCEDURE notify_one(
    p_event_code IN VARCHAR2, p_ticket_id IN NUMBER, p_recipient IN NUMBER, p_is_direct IN VARCHAR2,
    p_summary IN VARCHAR2, p_actor IN NUMBER, p_task_id IN NUMBER, p_link IN VARCHAR2,
    p_has_email IN BOOLEAN, p_in_app_on IN BOOLEAN, p_counts IN OUT NOCOPY apex_t_number) IS
    l_in_app  VARCHAR2(1);
    l_email   VARCHAR2(1);
    l_digest  VARCHAR2(30);
    l_subject VARCHAR2(500 CHAR);
    l_body    CLOB;
  BEGIN
    resolve_channels(p_recipient, p_ticket_id, p_event_code, p_is_direct, l_in_app, l_email, l_digest);
    IF l_in_app = 'Y' AND p_in_app_on THEN
      render(p_event_code, 'IN_APP', p_ticket_id, p_recipient, p_summary, l_subject, l_body);
      insert_row(p_recipient, p_ticket_id, p_event_code, 'IN_APP', 'NEW', l_subject, l_body, NULL, p_actor, p_task_id, p_link);
      p_counts(c_cnt_in_app) := p_counts(c_cnt_in_app) + 1;
    END IF;
    IF l_digest IN ('DAILY', 'WEEKLY') AND p_has_email THEN
      render(p_event_code, 'DIGEST', p_ticket_id, p_recipient, p_summary, l_subject, l_body);
      insert_row(p_recipient, p_ticket_id, p_event_code, 'DIGEST', 'NEW', l_subject, l_body, l_digest, p_actor, p_task_id, p_link);
      p_counts(c_cnt_digest) := p_counts(c_cnt_digest) + 1;
    END IF;
  END notify_one;

  -- One e-mail recipient: QUEUED when it goes, otherwise SKIPPED with the reason. p_reason
  -- arrives set (ACTOR) or NULL; the rest of the design's order is decided here.
  PROCEDURE mail_one(
    p_event_code IN VARCHAR2, p_ticket_id IN NUMBER, p_app_id IN NUMBER, p_recipient IN NUMBER,
    p_email IN VARCHAR2, p_by_role IN VARCHAR2, p_active IN VARCHAR2, p_reason IN VARCHAR2,
    p_ticket_no IN VARCHAR2, p_summary IN VARCHAR2, p_actor IN NUMBER, p_task_id IN NUMBER,
    p_link IN VARCHAR2, p_is_direct IN VARCHAR2, p_counts IN OUT NOCOPY apex_t_number) IS
    l_reason  VARCHAR2(30) := p_reason;
    l_subject VARCHAR2(500 CHAR);
    l_body    CLOB;
  BEGIN
    IF l_reason IS NULL AND p_active = 'N' THEN
      l_reason := afh_notification_int_pkg.c_skip_template;
    END IF;
    IF l_reason IS NULL THEN
      l_reason := afh_notification_int_pkg.email_skip_reason(p_recipient, p_app_id, p_ticket_id, p_event_code,
                                                             p_by_role, p_is_direct);
    END IF;
    IF l_reason IS NULL AND p_email IS NULL THEN
      l_reason := afh_notification_int_pkg.c_skip_no_address;
    END IF;
    IF l_reason IS NOT NULL THEN
      insert_row(p_recipient, p_ticket_id, p_event_code, 'EMAIL', 'SKIPPED',
                 SUBSTR(p_ticket_no || ' - ' || afh_notification_int_pkg.event_label(p_event_code), 1, 500),
                 NULL, NULL, p_actor, p_task_id, p_link, l_reason);
      p_counts(c_cnt_skipped) := p_counts(c_cnt_skipped) + 1;
      RETURN;
    END IF;
    render(p_event_code, 'EMAIL', p_ticket_id, p_recipient, p_summary, l_subject, l_body);
    insert_row(p_recipient, p_ticket_id, p_event_code, 'EMAIL', 'QUEUED', l_subject, l_body, NULL, p_actor, p_task_id, p_link);
    afh_notification_int_pkg.request_send;   -- goes out when the caller commits
    p_counts(c_cnt_email) := p_counts(c_cnt_email) + 1;
    g_mailed.EXTEND;
    g_mailed(g_mailed.COUNT) := p_recipient;
  END mail_one;

  -- Audit: one NOTIFICATION_RAISED per call (never per row), non-public, skipped
  -- when nothing was created so an event with no audience leaves no trace.
  PROCEDURE audit_raise(p_ticket_id IN NUMBER, p_event_code IN VARCHAR2, p_counts IN apex_t_number) IS
  BEGIN
    IF p_counts(c_cnt_in_app) + p_counts(c_cnt_email) + p_counts(c_cnt_digest) + p_counts(c_cnt_skipped) = 0 THEN
      RETURN;
    END IF;
    afh_audit_pkg.log_event(
      p_entity_type => afh_audit_pkg.c_entity_ticket, p_entity_id => p_ticket_id,
      p_event_code  => 'NOTIFICATION_RAISED', p_ticket_id => p_ticket_id,
      p_after_facts => afh_audit_pkg.json_obj(
        apex_t_varchar2('event_code', 'in_app', 'email', 'digest', 'email_skipped'),
        apex_t_varchar2(p_event_code, TO_CHAR(p_counts(c_cnt_in_app)), TO_CHAR(p_counts(c_cnt_email)),
                        TO_CHAR(p_counts(c_cnt_digest)), TO_CHAR(p_counts(c_cnt_skipped)))),
      p_summary     => 'Notifications raised for ' || p_event_code, p_is_public => 'N');
  END audit_raise;

  -- In-app and digest: the target plus followers (not for personal events), the actor left out.
  PROCEDURE raise_in_app(
    p_event_code IN VARCHAR2, p_ticket_id IN NUMBER, p_target_user_id IN NUMBER, p_task_id IN NUMBER,
    p_summary IN VARCHAR2, p_notify_actor IN VARCHAR2, p_actor IN NUMBER, p_personal IN VARCHAR2,
    p_link IN VARCHAR2, p_counts IN OUT NOCOPY apex_t_number) IS
    l_direct VARCHAR2(1);
    l_on     BOOLEAN := in_app_active(p_event_code);
  BEGIN
    FOR r IN (SELECT u.user_id, u.email
                FROM afh_users u
               WHERE u.is_active = 'Y'
                 AND (u.user_id = p_target_user_id
                      OR (p_personal = 'N'
                          AND u.user_id IN (SELECT f.user_id FROM afh_followers f WHERE f.ticket_id = p_ticket_id)))
                 AND (p_notify_actor = 'Y' OR p_actor IS NULL OR u.user_id <> p_actor)
               ORDER BY u.user_id) LOOP
      l_direct := CASE WHEN r.user_id = p_target_user_id
                        AND p_event_code IN (c_ev_assignment, c_ev_info_request, c_ev_test_request)
                       THEN 'Y' ELSE 'N' END;
      notify_one(p_event_code, p_ticket_id, r.user_id, l_direct, p_summary, p_actor, p_task_id,
                 p_link, r.email IS NOT NULL, l_on, p_counts);
    END LOOP;
  END raise_in_app;

  -- E-mail: whoever the EMAIL template names. A role (reporter, assignee, owner, target) keeps
  -- the person who acted when to_actor = 'Y'; a follower who acted is always left out.
  PROCEDURE raise_mail(
    p_event_code IN VARCHAR2, p_ticket_id IN NUMBER, p_target_user_id IN NUMBER, p_task_id IN NUMBER,
    p_summary IN VARCHAR2, p_notify_actor IN VARCHAR2, p_actor IN NUMBER, p_personal IN VARCHAR2,
    p_link IN VARCHAR2, p_covered IN apex_t_number, p_counts IN OUT NOCOPY apex_t_number) IS
    l_r      t_mail_rules := mail_rules(p_event_code);
    l_direct VARCHAR2(1);
    l_rep    NUMBER;
    l_asg    NUMBER;
    l_own    NUMBER;
    l_app    NUMBER;
    l_no     afh_tickets.ticket_no%TYPE;
    l_fol    VARCHAR2(1) := CASE WHEN l_r.to_followers = 'Y' AND p_personal = 'N' THEN 'Y' ELSE 'N' END;
    l_reason VARCHAR2(30);
  BEGIN
    SELECT t.reporter_user_id, t.assignee_user_id, t.owner_user_id, t.application_id, t.ticket_no
      INTO l_rep, l_asg, l_own, l_app, l_no
      FROM afh_tickets t WHERE t.ticket_id = p_ticket_id;
    FOR r IN (SELECT x.user_id, x.email, x.by_role
                FROM (SELECT u.user_id, u.email,
                             CASE WHEN (l_r.to_reporter = 'Y' AND u.user_id = l_rep)
                                    OR (l_r.to_assignee = 'Y' AND u.user_id = l_asg)
                                    OR (l_r.to_owner    = 'Y' AND u.user_id = l_own)
                                    OR (l_r.to_target   = 'Y' AND u.user_id = p_target_user_id)
                                  THEN 'Y' ELSE 'N' END AS by_role,
                             CASE WHEN l_fol = 'Y' AND EXISTS (SELECT 1 FROM afh_followers f
                                                                WHERE f.ticket_id = p_ticket_id AND f.user_id = u.user_id)
                                  THEN 'Y' ELSE 'N' END AS by_follow
                        FROM afh_users u
                       WHERE u.is_active = 'Y') x
               WHERE x.by_role = 'Y' OR x.by_follow = 'Y'
               ORDER BY x.user_id) LOOP
      l_reason := CASE WHEN p_actor IS NOT NULL AND r.user_id = p_actor
                        AND p_notify_actor = 'N'
                        AND NOT (r.by_role = 'Y' AND l_r.to_actor = 'Y')
                       THEN afh_notification_int_pkg.c_skip_actor
                       WHEN r.user_id MEMBER OF p_covered
                       THEN afh_notification_int_pkg.c_skip_covered END;
      l_direct := CASE WHEN r.user_id = p_target_user_id
                        AND p_event_code IN (c_ev_assignment, c_ev_info_request, c_ev_test_request)
                       THEN 'Y' ELSE 'N' END;
      mail_one(p_event_code, p_ticket_id, l_app, r.user_id, r.email, r.by_role, l_r.is_active, l_reason,
               l_no, p_summary, p_actor, p_task_id, p_link, l_direct, p_counts);
    END LOOP;
    IF l_r.to_app_list = 'Y' AND l_r.is_active = 'Y' THEN   -- the application's distribution list (1.0.89)
      p_counts(c_cnt_email) := p_counts(c_cnt_email) + afh_notification_list_pkg.raise(
        p_event_code, p_ticket_id, l_app, p_summary, p_actor,
        CASE WHEN p_notify_actor = 'Y' OR l_r.to_actor = 'Y' THEN 'Y' ELSE 'N' END,
        p_task_id, p_link, g_mailed);
    END IF;
  END raise_mail;

  PROCEDURE raise_event(
    p_event_code     IN VARCHAR2,
    p_ticket_id      IN NUMBER,
    p_target_user_id IN NUMBER   DEFAULT NULL,
    p_task_id        IN NUMBER   DEFAULT NULL,
    p_summary        IN VARCHAR2 DEFAULT NULL,
    p_notify_actor   IN VARCHAR2 DEFAULT 'N',
    p_dedupe_mail    IN VARCHAR2 DEFAULT 'N') IS
    l_actor  NUMBER := afh_security_pkg.current_user_id;
    l_covered apex_t_number := apex_t_number();
    l_no     afh_tickets.ticket_no%TYPE;
    l_link   VARCHAR2(500 CHAR);
    l_counts apex_t_number := apex_t_number(0, 0, 0, 0);
    -- "Assigned to you", "Information requested from you", "Test requested from you" and "You were
    -- mentioned" speak to one person: followers never receive them.
    l_personal VARCHAR2(1) := CASE WHEN is_direct_event(p_event_code) THEN 'Y' ELSE 'N' END;
  BEGIN
    assert_event(p_event_code);
    BEGIN
      SELECT t.ticket_no INTO l_no FROM afh_tickets t WHERE t.ticket_id = p_ticket_id;
    EXCEPTION
      WHEN NO_DATA_FOUND THEN
        afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001, 'The ticket does not exist.');
    END;
    l_link := afh_notification_int_pkg.in_app_link(l_no);
    raise_in_app(p_event_code, p_ticket_id, p_target_user_id, p_task_id, p_summary, p_notify_actor,
                 l_actor, l_personal, l_link, l_counts);
    IF p_dedupe_mail = 'Y' AND g_mailed_ticket = p_ticket_id THEN
      l_covered := g_mailed;
    END IF;
    afh_notification_list_pkg.start_event(p_ticket_id,
      CASE WHEN p_dedupe_mail = 'Y' AND g_mailed_ticket = p_ticket_id THEN 'Y' ELSE 'N' END);
    g_mailed        := apex_t_number();
    g_mailed_ticket := p_ticket_id;
    raise_mail(p_event_code, p_ticket_id, p_target_user_id, p_task_id, p_summary, p_notify_actor,
               l_actor, l_personal, l_link, l_covered, l_counts);
    audit_raise(p_ticket_id, p_event_code, l_counts);
  END raise_event;

  -- ------------------------------------------------------------------ in-app
  -- Read receipts are not material changes: no audit event.
  PROCEDURE mark_read(p_notification_id IN NUMBER) IS
    l_user  NUMBER := current_user;
    l_owner NUMBER;
  BEGIN
    SELECT n.recipient_user_id INTO l_owner
      FROM afh_notifications n
     WHERE n.notification_id = p_notification_id AND n.channel_code = 'IN_APP';
    IF l_owner <> l_user THEN
      afh_security_pkg.raise_error(afh_security_pkg.c_err_auth_002, 'This notification belongs to another user.');
    END IF;
    UPDATE afh_notifications n
       SET n.state_code = 'READ', n.read_at = SYSTIMESTAMP
     WHERE n.notification_id = p_notification_id AND n.state_code = 'NEW';
  EXCEPTION
    WHEN NO_DATA_FOUND THEN
      afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001, 'The notification does not exist.');
  END mark_read;

  PROCEDURE mark_all_read IS
    l_user NUMBER := current_user;
  BEGIN
    UPDATE afh_notifications n
       SET n.state_code = 'READ', n.read_at = SYSTIMESTAMP
     WHERE n.recipient_user_id = l_user AND n.channel_code = 'IN_APP' AND n.state_code = 'NEW';
  END mark_all_read;

  FUNCTION unread_count(p_user_id IN NUMBER DEFAULT NULL) RETURN NUMBER IS
    l_cnt NUMBER;
  BEGIN
    SELECT COUNT(*) INTO l_cnt
      FROM afh_notifications n
     WHERE n.recipient_user_id = COALESCE(p_user_id, afh_security_pkg.current_user_id)
       AND n.channel_code = 'IN_APP' AND n.state_code = 'NEW';
    RETURN l_cnt;
  END unread_count;

  -- ------------------------------------------------------------------ templates and rendering
  PROCEDURE render(
    p_event_code   IN  VARCHAR2,
    p_channel_code IN  VARCHAR2,
    p_ticket_id    IN  NUMBER,
    p_recipient_id IN  NUMBER,
    p_summary      IN  VARCHAR2,
    o_subject      OUT VARCHAR2,
    o_body         OUT CLOB) IS
  BEGIN
    afh_notification_int_pkg.render_core(
      p_event_code, p_channel_code, p_ticket_id, p_recipient_id, p_summary, NULL, o_subject, o_body);
  END render;

  FUNCTION ticket_link(p_ticket_id IN NUMBER) RETURN VARCHAR2 IS
  BEGIN
    RETURN afh_notification_int_pkg.ticket_link(p_ticket_id);
  END ticket_link;

  -- Recipients as audit facts: 'reporter,assignee,...' for the seven to_* flags.
  FUNCTION recipients_text(p_rep IN VARCHAR2, p_asg IN VARCHAR2, p_own IN VARCHAR2, p_tgt IN VARCHAR2,
                           p_fol IN VARCHAR2, p_act IN VARCHAR2, p_lst IN VARCHAR2) RETURN VARCHAR2 IS
  BEGIN
    RETURN LTRIM(CASE WHEN p_rep = 'Y' THEN ',reporter' END || CASE WHEN p_asg = 'Y' THEN ',assignee' END
              || CASE WHEN p_own = 'Y' THEN ',owner' END    || CASE WHEN p_tgt = 'Y' THEN ',target' END
              || CASE WHEN p_fol = 'Y' THEN ',followers' END || CASE WHEN p_act = 'Y' THEN ',actor' END
              || CASE WHEN p_lst = 'Y' THEN ',app_list' END, ',');
  END recipients_text;

  PROCEDURE upsert_template(
    p_event_code       IN VARCHAR2,
    p_channel_code     IN VARCHAR2,
    p_subject_template IN VARCHAR2,
    p_body_template    IN CLOB,
    p_is_active        IN VARCHAR2 DEFAULT 'Y',
    p_description      IN VARCHAR2 DEFAULT NULL,
    p_to_reporter      IN VARCHAR2 DEFAULT NULL,
    p_to_assignee      IN VARCHAR2 DEFAULT NULL,
    p_to_owner         IN VARCHAR2 DEFAULT NULL,
    p_to_target        IN VARCHAR2 DEFAULT NULL,
    p_to_followers     IN VARCHAR2 DEFAULT NULL,
    p_to_actor         IN VARCHAR2 DEFAULT NULL,
    p_to_app_list      IN VARCHAR2 DEFAULT NULL) IS
    l_id     NUMBER;
    l_before CLOB;
    l_t      afh_notification_templates%ROWTYPE;
  BEGIN
    afh_security_pkg.assert_admin;
    IF p_event_code IS NULL OR NOT REGEXP_LIKE(p_event_code, '^[A-Z][A-Z0-9_]{0,29}$')
       OR p_channel_code NOT IN ('IN_APP', 'EMAIL', 'DIGEST')
       OR p_subject_template IS NULL OR p_body_template IS NULL THEN
      afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001,
        'A template needs an uppercase event code, a valid channel, a subject, and a body.');
    END IF;
    assert_yn(p_is_active, 'Active flag');
    IF p_to_reporter  IS NOT NULL THEN assert_yn(p_to_reporter,  'Reporter');  END IF;
    IF p_to_assignee  IS NOT NULL THEN assert_yn(p_to_assignee,  'Assignee');  END IF;
    IF p_to_owner     IS NOT NULL THEN assert_yn(p_to_owner,     'Owner');     END IF;
    IF p_to_target    IS NOT NULL THEN assert_yn(p_to_target,    'Addressed person'); END IF;
    IF p_to_followers IS NOT NULL THEN assert_yn(p_to_followers, 'Followers'); END IF;
    IF p_to_actor     IS NOT NULL THEN assert_yn(p_to_actor,     'Person who acted'); END IF;
    IF p_to_app_list  IS NOT NULL THEN assert_yn(p_to_app_list,  'Distribution list'); END IF;
    BEGIN
      SELECT * INTO l_t
        FROM afh_notification_templates t
       WHERE t.event_code = p_event_code AND t.channel_code = p_channel_code;
      l_id := l_t.notification_template_id;
      l_before := afh_audit_pkg.json_obj(apex_t_varchar2('subject_template', 'is_active', 'recipients'),
                    apex_t_varchar2(l_t.subject_template, l_t.is_active,
                      recipients_text(l_t.to_reporter, l_t.to_assignee, l_t.to_owner,
                                      l_t.to_target, l_t.to_followers, l_t.to_actor, l_t.to_app_list)));
      UPDATE afh_notification_templates t
         SET t.subject_template = p_subject_template, t.body_template = p_body_template,
             t.is_active = p_is_active, t.description = p_description,
             t.to_reporter  = NVL(p_to_reporter,  t.to_reporter),
             t.to_assignee  = NVL(p_to_assignee,  t.to_assignee),
             t.to_owner     = NVL(p_to_owner,     t.to_owner),
             t.to_target    = NVL(p_to_target,    t.to_target),
             t.to_followers = NVL(p_to_followers, t.to_followers),
             t.to_actor     = NVL(p_to_actor,     t.to_actor),
             t.to_app_list  = NVL(p_to_app_list,  t.to_app_list)
       WHERE t.notification_template_id = l_id;
    EXCEPTION
      WHEN NO_DATA_FOUND THEN
        INSERT INTO afh_notification_templates (event_code, channel_code, subject_template, body_template, is_active, description)
        VALUES (p_event_code, p_channel_code, p_subject_template, p_body_template, p_is_active, p_description)
        RETURNING notification_template_id INTO l_id;
        UPDATE afh_notification_templates t
           SET t.to_reporter  = NVL(p_to_reporter,  t.to_reporter),
               t.to_assignee  = NVL(p_to_assignee,  t.to_assignee),
               t.to_owner     = NVL(p_to_owner,     t.to_owner),
               t.to_target    = NVL(p_to_target,    t.to_target),
               t.to_followers = NVL(p_to_followers, t.to_followers),
               t.to_actor     = NVL(p_to_actor,     t.to_actor),
               t.to_app_list  = NVL(p_to_app_list,  t.to_app_list)
         WHERE t.notification_template_id = l_id;
    END;
    SELECT * INTO l_t FROM afh_notification_templates t WHERE t.notification_template_id = l_id;
    afh_audit_pkg.log_event(
      p_entity_type  => afh_audit_pkg.c_entity_template, p_entity_id => l_id,
      p_event_code   => 'TEMPLATE_CHANGED', p_before_facts => l_before,
      p_after_facts  => afh_audit_pkg.json_obj(
        apex_t_varchar2('event_code', 'channel_code', 'subject_template', 'is_active', 'recipients'),
        apex_t_varchar2(p_event_code, p_channel_code, p_subject_template, p_is_active,
                        recipients_text(l_t.to_reporter, l_t.to_assignee, l_t.to_owner,
                                        l_t.to_target, l_t.to_followers, l_t.to_actor, l_t.to_app_list))),
      p_summary      => 'Template ' || p_event_code || '/' || p_channel_code || ' saved', p_is_public => 'N');
  END upsert_template;

  -- ------------------------------------------------------------------ delivery (jobs)
  -- Session failure (no APEX, wrong FEEDBACK_APP_ID) leaves the rows QUEUED and
  -- writes one MAIL/FAILED integration event per run: a configuration problem,
  -- not a delivery attempt, so it never counts against a row's retries.
  FUNCTION open_mail_session RETURN BOOLEAN IS
    l_app_id NUMBER := afh_security_pkg.config_number('FEEDBACK_APP_ID');
  BEGIN
    apex_session.create_session(p_app_id => l_app_id, p_page_id => 1, p_username => 'AFH_MAILER');
    RETURN TRUE;
  EXCEPTION
    WHEN OTHERS THEN
      afh_audit_pkg.log_integration_event(
        p_event_code => 'MAIL', p_result_code => 'FAILED',
        p_safe_detail => 'Mail worker could not open an APEX session for FEEDBACK_APP_ID ' || l_app_id
                      || ': ' || SUBSTR(SQLERRM, 1, 200));
      afh_notification_int_pkg.batch_commit;
      RETURN FALSE;
  END open_mail_session;

  PROCEDURE process_mail_queue(p_max_rows IN PLS_INTEGER DEFAULT 200) IS
    l_ids     apex_t_number;
    l_unpushed BOOLEAN := FALSE;
    l_max     PLS_INTEGER := GREATEST(NVL(p_max_rows, 200), 1);
    -- Y/N for the query below: 19c does not accept a PL/SQL BOOLEAN inside SQL (Release 1.0.87)
    l_enabled_yn VARCHAR2(1) := afh_security_pkg.config_yn('MAIL_ENABLED', 'N');
    l_enabled BOOLEAN := l_enabled_yn = 'Y';
    l_retries PLS_INTEGER := afh_security_pkg.config_number('MAIL_MAX_RETRIES', c_max_retries);
    l_stale   PLS_INTEGER;
  BEGIN
    IF l_enabled THEN
      afh_notification_int_pkg.reconcile_relay;      -- verdicts for earlier SENT rows first
      l_stale := afh_notification_int_pkg.skip_stale;   -- old, never-tried mail is not sent late
      afh_notification_int_pkg.batch_commit;
      l_unpushed := afh_notification_int_pkg.has_unpushed_mail;
    END IF;
    -- a failed attempt waits before the next one: 15 s, then 60 s, then 240 s
    SELECT n.notification_id BULK COLLECT INTO l_ids
      FROM afh_notifications n
     WHERE n.channel_code = 'EMAIL' AND n.state_code = 'QUEUED'
       AND (n.last_attempt_at IS NULL OR l_enabled_yn = 'N'
            OR n.last_attempt_at <= SYSTIMESTAMP
                 - NUMTODSINTERVAL(afh_notification_int_pkg.retry_wait_seconds(n.delivery_attempts), 'SECOND'))
     ORDER BY n.notification_id
     FETCH FIRST l_max ROWS ONLY;
    IF l_ids.COUNT = 0 AND NOT l_unpushed THEN
      RETURN;
    END IF;
    IF NOT l_enabled THEN
      FOR i IN 1 .. l_ids.COUNT LOOP
        afh_notification_int_pkg.mark_skipped_disabled(l_ids(i));
        afh_notification_int_pkg.batch_commit;
      END LOOP;
      RETURN;
    END IF;
    IF NOT open_mail_session THEN
      RETURN;
    END IF;
    BEGIN
      FOR i IN 1 .. l_ids.COUNT LOOP
        afh_notification_int_pkg.deliver_one(l_ids(i), l_retries);
        afh_notification_int_pkg.batch_commit;
      END LOOP;
      afh_notification_int_pkg.push_apex_queue;   -- after the commit, or APEX would not see the mail
      afh_notification_int_pkg.batch_commit;
      apex_session.delete_session;
    EXCEPTION
      WHEN OTHERS THEN
        apex_session.delete_session;
        RAISE;
    END;
  END process_mail_queue;

  PROCEDURE send_now IS
    l_error VARCHAR2(200 CHAR);
  BEGIN
    process_mail_queue;
  EXCEPTION
    WHEN OTHERS THEN
      l_error := SUBSTR(SQLERRM, 1, 200);
      ROLLBACK;
      afh_audit_pkg.log_integration_event(
        p_event_code => 'MAIL', p_result_code => 'FAILED',
        p_safe_detail => 'Immediate send failed; the mail worker will retry: ' || l_error);
      afh_notification_int_pkg.batch_commit;
  END send_now;

  PROCEDURE send_digests(p_frequency IN VARCHAR2) IS
  BEGIN
    IF p_frequency NOT IN (c_preset_daily, c_preset_weekly) THEN
      afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001, 'Digest frequency must be DAILY or WEEKLY.');
    END IF;
    FOR r IN (SELECT DISTINCT n.recipient_user_id
                FROM afh_notifications n
               WHERE n.channel_code = 'DIGEST' AND n.state_code = 'NEW'
                 AND n.digest_frequency = p_frequency
               ORDER BY n.recipient_user_id) LOOP
      afh_notification_int_pkg.digest_for_user(r.recipient_user_id, p_frequency);
      afh_notification_int_pkg.batch_commit;
    END LOOP;
  END send_digests;

  PROCEDURE requeue(p_notification_id IN NUMBER) IS
    l_state VARCHAR2(30 CHAR);
  BEGIN
    afh_security_pkg.assert_admin;
    SELECT state_code INTO l_state FROM afh_notifications WHERE notification_id = p_notification_id AND channel_code = 'EMAIL' FOR UPDATE;
    IF l_state <> 'FAILED' THEN
      afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001, 'Only failed e-mails can be requeued.');
    END IF;
    UPDATE afh_notifications
       SET state_code = 'QUEUED', delivery_attempts = 0, error_code = NULL, error_detail = NULL
     WHERE notification_id = p_notification_id;
    afh_notification_int_pkg.request_send;
    afh_audit_pkg.log_event(
      p_entity_type => afh_audit_pkg.c_entity_notification,
      p_entity_id   => p_notification_id,
      p_event_code  => 'NOTIFICATION_REQUEUED',
      p_summary     => 'E-mail notification requeued by an administrator',
      p_is_public   => 'N');
  EXCEPTION WHEN NO_DATA_FOUND THEN
    afh_security_pkg.raise_error(afh_security_pkg.c_err_val_001, 'Unknown e-mail notification.');
  END requeue;
END afh_notification_pkg;
/
