CREATE OR REPLACE PACKAGE BODY afh_notification_int_pkg AS
  -- ---------------------------------------------------------------------------
  -- AFH_NOTIFICATION_INT_PKG body. Helpers for AFH_NOTIFICATION_PKG (spec §19).
  -- No authorization of its own: the public package checks before calling.
  -- COMMIT appears only in batch_commit, which the job entry points call.
  -- ---------------------------------------------------------------------------

  g_batch_commit BOOLEAN := TRUE;
  g_send_job     NUMBER;                 -- last one-off send requested by this session
  g_send_tx      VARCHAR2(100 CHAR);     -- and the transaction that requested it

  c_product_default CONSTANT VARCHAR2(30) := 'APEX Feedback Hub';

  TYPE t_ids IS TABLE OF NUMBER;
  TYPE t_item IS RECORD (
    notification_id NUMBER,
    ticket_no       VARCHAR2(20 CHAR),
    subject         VARCHAR2(500 CHAR));
  TYPE t_items IS TABLE OF t_item;

  -- ------------------------------------------------------------------ events
  FUNCTION is_known_event(p_event_code IN VARCHAR2) RETURN BOOLEAN IS
  BEGIN
    RETURN p_event_code IN (
      afh_notification_pkg.c_ev_new_ticket,    afh_notification_pkg.c_ev_assignment,
      afh_notification_pkg.c_ev_mention,       afh_notification_pkg.c_ev_comment,
      afh_notification_pkg.c_ev_info_request,  afh_notification_pkg.c_ev_info_response,
      afh_notification_pkg.c_ev_status_change, afh_notification_pkg.c_ev_priority,
      afh_notification_pkg.c_ev_release,       afh_notification_pkg.c_ev_ready_test,
      afh_notification_pkg.c_ev_test_request,  afh_notification_pkg.c_ev_test_outcome,
      afh_notification_pkg.c_ev_resolution,    afh_notification_pkg.c_ev_closure,
      afh_notification_pkg.c_ev_reopened,      afh_notification_pkg.c_ev_merge,
      afh_notification_pkg.c_ev_rejection);
  END is_known_event;

  FUNCTION event_label(p_event_code IN VARCHAR2) RETURN VARCHAR2 IS
  BEGIN
    RETURN CASE p_event_code
      WHEN 'NEW_TICKET'      THEN 'New ticket'
      WHEN 'ASSIGNMENT'      THEN 'Assigned to you'
      WHEN 'MENTION'         THEN 'You were mentioned'
      WHEN 'COMMENT'         THEN 'New comment'
      WHEN 'INFO_REQUEST'    THEN 'Information requested'
      WHEN 'INFO_RESPONSE'   THEN 'Information provided'
      WHEN 'STATUS_CHANGE'   THEN 'Status changed'
      WHEN 'PRIORITY_CHANGE' THEN 'Priority changed'
      WHEN 'RELEASE_CHANGE'  THEN 'Target release changed'
      WHEN 'READY_TEST'      THEN 'Ready for testing'
      WHEN 'TEST_REQUEST'    THEN 'Test requested'
      WHEN 'TEST_OUTCOME'    THEN 'Test outcome recorded'
      WHEN 'RESOLUTION'      THEN 'Resolved'
      WHEN 'REJECTION'       THEN 'Rejected'
      WHEN 'CLOSURE'         THEN 'Closed'
      WHEN 'REOPENED'        THEN 'Reopened'
      WHEN 'DUPLICATE_MERGE' THEN 'Merged as duplicate'
      WHEN 'DIGEST'          THEN 'Digest'
      ELSE INITCAP(REPLACE(p_event_code, '_', ' '))
    END;
  END event_label;

  FUNCTION mail_text(p_label IN VARCHAR2, p_text IN VARCHAR2, p_fallback IN VARCHAR2, p_tail IN VARCHAR2 DEFAULT NULL)
    RETURN VARCHAR2 IS
    l_text VARCHAR2(32767) := TRIM(p_text);
  BEGIN
    IF l_text IS NULL THEN
      RETURN p_fallback;
    END IF;
    RETURN p_label || ': ' || SUBSTR(l_text, 1, c_mail_text_max)
        || CASE WHEN LENGTH(l_text) > c_mail_text_max
                THEN '...' || CASE WHEN p_tail IS NOT NULL THEN CHR(10) || p_tail END END;
  END mail_text;

  -- ------------------------------------------------------------------ decision core
  -- Rule 3 / rule 4: a per-event override (per application when p_application_id
  -- is given, global when NULL). TRUE when a row decided the channels.
  FUNCTION apply_override(
    p_user_id        IN     NUMBER,
    p_application_id IN     NUMBER,
    p_event_code     IN     VARCHAR2,
    p_forced_in_app  IN     BOOLEAN,
    o_in_app         IN OUT VARCHAR2,
    o_email          IN OUT VARCHAR2) RETURN BOOLEAN IS
    l_email  afh_notification_prefs.email_enabled%TYPE;
    l_in_app afh_notification_prefs.in_app_enabled%TYPE;
  BEGIN
    IF afh_security_pkg.notify_prefs_enabled_yn = 'N' THEN
      RETURN FALSE;                                    -- overrides ignored while preferences are off
    END IF;
    SELECT p.email_enabled, p.in_app_enabled
      INTO l_email, l_in_app
      FROM afh_notification_prefs p
     WHERE p.user_id = p_user_id
       AND p.event_code = p_event_code
       AND ((p_application_id IS NULL AND p.application_id IS NULL)
            OR p.application_id = p_application_id);
    o_email  := l_email;
    o_in_app := CASE WHEN p_forced_in_app THEN 'Y' ELSE l_in_app END;
    RETURN TRUE;
  EXCEPTION
    WHEN NO_DATA_FOUND THEN RETURN FALSE;
  END apply_override;

  -- Rules 5-7: preset semantics (spec §19.1 table).
  --   IMMEDIATE : email Y            in_app Y  digest NONE
  --   IMPORTANT : email important?   in_app Y  digest NONE
  --   DAILY     : email direct?      in_app Y  digest DAILY  (NONE for direct events)
  --   WEEKLY    : email direct?      in_app Y  digest WEEKLY (NONE for direct events)
  --   IN_APP    : email N            in_app Y  digest NONE
  PROCEDURE apply_preset(
    p_preset_code IN     VARCHAR2,
    p_event_code  IN     VARCHAR2,
    o_in_app      IN OUT VARCHAR2,
    o_email       IN OUT VARCHAR2,
    o_digest      IN OUT VARCHAR2) IS
    l_important BOOLEAN := afh_notification_pkg.is_important_event(p_event_code);
    l_direct    BOOLEAN := afh_notification_pkg.is_direct_event(p_event_code);
  BEGIN
    o_in_app := 'Y';
    o_digest := 'NONE';
    CASE p_preset_code
      WHEN afh_notification_pkg.c_preset_immediate THEN
        o_email := 'Y';
      WHEN afh_notification_pkg.c_preset_important THEN
        o_email := CASE WHEN l_important THEN 'Y' ELSE 'N' END;
      WHEN afh_notification_pkg.c_preset_daily THEN
        o_email  := CASE WHEN l_direct THEN 'Y' ELSE 'N' END;
        o_digest := CASE WHEN l_direct THEN 'NONE' ELSE 'DAILY' END;
      WHEN afh_notification_pkg.c_preset_weekly THEN
        o_email  := CASE WHEN l_direct THEN 'Y' ELSE 'N' END;
        o_digest := CASE WHEN l_direct THEN 'NONE' ELSE 'WEEKLY' END;
      ELSE  -- IN_APP and any unknown value degrade to the quietest preset
        o_email := 'N';
    END CASE;
  END apply_preset;

  -- Decision table (spec §19.1), first deciding rule wins:
  --   1 direct task        -> in_app Y (fixed for every later rule)
  --   2 per-ticket mute    -> email N, digest NONE, in_app N unless rule 1  -> return
  --   3 app+event override -> email/in_app from the row, digest NONE        -> return
  --   4 event override     -> same, global row                              -> return
  --   5-7 preset           -> per-app preset, global preset, config default
  PROCEDURE resolve_core(
    p_user_id        IN  NUMBER,
    p_application_id IN  NUMBER,
    p_ticket_id      IN  NUMBER,
    p_event_code     IN  VARCHAR2,
    p_is_direct_task IN  VARCHAR2,
    o_in_app         OUT VARCHAR2,
    o_email          OUT VARCHAR2,
    o_digest         OUT VARCHAR2) IS
    l_forced BOOLEAN := (p_is_direct_task = 'Y');
  BEGIN
    o_in_app := CASE WHEN l_forced THEN 'Y' ELSE 'N' END;
    o_email  := 'N';
    o_digest := 'NONE';
    IF p_ticket_id IS NOT NULL
       AND afh_notification_pkg.is_muted(p_ticket_id, p_user_id) THEN
      RETURN;
    END IF;
    IF p_application_id IS NOT NULL
       AND apply_override(p_user_id, p_application_id, p_event_code, l_forced, o_in_app, o_email) THEN
      RETURN;
    END IF;
    IF apply_override(p_user_id, NULL, p_event_code, l_forced, o_in_app, o_email) THEN
      RETURN;
    END IF;
    apply_preset(afh_notification_pkg.effective_preset(p_application_id, p_user_id),
                 p_event_code, o_in_app, o_email, o_digest);
  END resolve_core;

  FUNCTION email_skip_reason(
    p_user_id        IN NUMBER,
    p_application_id IN NUMBER,
    p_ticket_id      IN NUMBER,
    p_event_code     IN VARCHAR2,
    p_by_role        IN VARCHAR2,
    p_is_direct      IN VARCHAR2 DEFAULT 'N') RETURN VARCHAR2 IS
    l_in_app VARCHAR2(1);
    l_email  VARCHAR2(1);
    l_digest VARCHAR2(30);
    l_preset VARCHAR2(30);
  BEGIN
    IF p_ticket_id IS NOT NULL AND NVL(p_is_direct, 'N') = 'N'
       AND afh_notification_pkg.is_muted(p_ticket_id, p_user_id) THEN
      RETURN c_skip_muted;
    END IF;
    -- An explicit choice for this event wins: per application first, then global.
    IF (p_application_id IS NOT NULL
        AND apply_override(p_user_id, p_application_id, p_event_code, FALSE, l_in_app, l_email))
       OR apply_override(p_user_id, NULL, p_event_code, FALSE, l_in_app, l_email) THEN
      RETURN CASE WHEN l_email = 'Y' THEN NULL ELSE c_skip_turned_off END;
    END IF;
    l_preset := afh_notification_pkg.effective_preset(p_application_id, p_user_id);
    IF p_by_role = 'Y' THEN
      RETURN CASE WHEN l_preset = afh_notification_pkg.c_preset_in_app THEN c_skip_in_app_only END;
    END IF;
    apply_preset(l_preset, p_event_code, l_in_app, l_email, l_digest);
    RETURN CASE WHEN l_email = 'Y' THEN NULL ELSE c_skip_preset END;
  END email_skip_reason;

  FUNCTION skip_reason_label(p_reason IN VARCHAR2) RETURN VARCHAR2 IS
  BEGIN
    RETURN CASE p_reason
      WHEN c_skip_actor       THEN 'The person who acted'
      WHEN c_skip_template    THEN 'Template inactive'
      WHEN c_skip_muted       THEN 'Ticket muted'
      WHEN c_skip_turned_off  THEN 'Turned off by the recipient'
      WHEN c_skip_in_app_only THEN 'Recipient chose In-app only'
      WHEN c_skip_preset      THEN 'Not in the recipient''s preset'
      WHEN c_skip_no_address  THEN 'No e-mail address'
      WHEN c_skip_stale       THEN 'Too old to send'
      WHEN c_skip_covered     THEN 'Sent as the specific mail'
      ELSE p_reason
    END;
  END skip_reason_label;

  FUNCTION channel_decision(
    p_user_id        IN NUMBER,
    p_application_id IN NUMBER,
    p_event_code     IN VARCHAR2,
    p_channel_code   IN VARCHAR2) RETURN VARCHAR2 IS
    l_in_app VARCHAR2(1);
    l_email  VARCHAR2(1);
    l_digest VARCHAR2(30);
  BEGIN
    resolve_core(p_user_id, p_application_id, NULL, p_event_code, 'N', l_in_app, l_email, l_digest);
    RETURN CASE p_channel_code
             WHEN c_channel_in_app THEN l_in_app
             WHEN c_channel_email  THEN l_email
             WHEN c_channel_digest THEN l_digest
           END;
  END channel_decision;

  -- ------------------------------------------------------------------ links and names
  FUNCTION product_name RETURN VARCHAR2 IS
  BEGIN
    RETURN COALESCE(afh_security_pkg.config_value('PRODUCT_NAME'), c_product_default);
  END product_name;

  FUNCTION ticket_link(p_ticket_id IN NUMBER) RETURN VARCHAR2 IS
    l_base   VARCHAR2(2000 CHAR) := TRIM(afh_security_pkg.config_value('BASE_URL'));
    l_app_id VARCHAR2(30 CHAR)   := TRIM(afh_security_pkg.config_value('FEEDBACK_APP_ID'));
    l_hub    afh_applications.hub_app_id%TYPE;
    l_no     afh_tickets.ticket_no%TYPE;
  BEGIN
    IF l_base IS NULL OR p_ticket_id IS NULL THEN
      RETURN NULL;
    END IF;
    -- the Hub the ticket's host users open (Release 1.0.77), else the installation's Hub
    SELECT t.ticket_no, a.hub_app_id INTO l_no, l_hub
      FROM afh_tickets t JOIN afh_applications a ON a.application_id = t.application_id
     WHERE t.ticket_id = p_ticket_id;
    l_app_id := COALESCE(TO_CHAR(l_hub), l_app_id);
    IF l_app_id IS NULL THEN
      RETURN NULL;
    END IF;
    -- Page 11 (Open Ticket) accepts the number without a checksum and redirects to page 10
    -- with one. Page 10 itself refuses URL values without a checksum, and a mail built by a
    -- job has no APEX session to compute one.
    RETURN RTRIM(l_base, '/') || '/f?p=' || l_app_id || ':11::::11:P11_TICKET_NO:' || l_no;
  EXCEPTION
    WHEN NO_DATA_FOUND THEN RETURN NULL;
  END ticket_link;

  -- CHR(38) keeps the SQL*Plus/SQLcl substitution character out of the source so
  -- the installer can run with DEFINE ON. Result: f?p=[amp]APP_ID.:10:[amp]SESSION.::NO::P10_TICKET_NO:<no>
  FUNCTION in_app_link(p_ticket_no IN VARCHAR2) RETURN VARCHAR2 IS
    l_amp CONSTANT VARCHAR2(1) := CHR(38);
  BEGIN
    RETURN 'f?p=' || l_amp || 'APP_ID.:10:' || l_amp || 'SESSION.::NO::P10_TICKET_NO:' || p_ticket_no;
  END in_app_link;

  -- Done here, not in the page: APEX substitutes [amp]APP_ID. inside a page process's own
  -- source, so a REPLACE written there no longer finds the token (Jira JF-162).
  FUNCTION resolve_link(p_link IN VARCHAR2, p_app_id IN VARCHAR2, p_session IN VARCHAR2) RETURN VARCHAR2 IS
    l_amp CONSTANT VARCHAR2(1) := CHR(38);
  BEGIN
    IF p_link IS NULL OR p_app_id IS NULL THEN
      RETURN p_link;
    END IF;
    RETURN REPLACE(REPLACE(p_link, l_amp || 'APP_ID.', p_app_id), l_amp || 'SESSION.', p_session);
  END resolve_link;

  -- ------------------------------------------------------------------ rendering
  FUNCTION load_template(
    p_event_code   IN  VARCHAR2,
    p_channel_code IN  VARCHAR2,
    o_subject      OUT VARCHAR2,
    o_body         OUT CLOB) RETURN BOOLEAN IS
  BEGIN
    SELECT t.subject_template, t.body_template
      INTO o_subject, o_body
      FROM afh_notification_templates t
     WHERE t.event_code = p_event_code
       AND t.channel_code = p_channel_code
       AND t.is_active = 'Y';
    RETURN TRUE;
  EXCEPTION
    WHEN NO_DATA_FOUND THEN RETURN FALSE;
  END load_template;

  -- Built-in plain template used when no active row exists for (event, channel).
  PROCEDURE fallback_template(
    p_event_code   IN  VARCHAR2,
    p_channel_code IN  VARCHAR2,
    o_subject      OUT VARCHAR2,
    o_body         OUT CLOB) IS
    l_label VARCHAR2(255 CHAR) := event_label(p_event_code);
  BEGIN
    IF p_event_code = c_ev_digest THEN
      o_subject := '[#PRODUCT_NAME#] Your feedback digest';
      o_body    := 'Hello #RECIPIENT#,' || CHR(10) || CHR(10)
                || 'Recent activity on tickets you follow:' || CHR(10) || CHR(10)
                || '#ITEMS#' || CHR(10) || CHR(10) || '-- #PRODUCT_NAME#';
    ELSIF p_channel_code = c_channel_email THEN
      o_subject := '[#PRODUCT_NAME# #ENVIRONMENT#] #TICKET_NO# - ' || l_label;
      o_body    := 'Hello #RECIPIENT#,' || CHR(10) || CHR(10)
                || l_label || ': #TICKET_NO# #TITLE# (#APPLICATION#, status #STATUS#).' || CHR(10)
                || 'Environment: #ENVIRONMENT#' || CHR(10)
                || 'By: #ACTOR#' || CHR(10) || '#SUMMARY#' || CHR(10) || CHR(10)
                || 'Open the ticket:' || CHR(10) || '#LINK#' || CHR(10) || CHR(10)
                || '-- #PRODUCT_NAME#';
    ELSE
      o_subject := l_label || ': #TICKET_NO# #TITLE#';
      o_body    := '#ACTOR# - #SUMMARY#';
    END IF;
  END fallback_template;

  FUNCTION user_display(p_user_id IN NUMBER) RETURN VARCHAR2 IS
    l_name VARCHAR2(255 CHAR);
  BEGIN
    IF p_user_id IS NULL THEN
      RETURN 'System';
    END IF;
    SELECT COALESCE(u.display_name, u.subject_display) INTO l_name
      FROM afh_users u WHERE u.user_id = p_user_id;
    RETURN l_name;
  EXCEPTION
    WHEN NO_DATA_FOUND THEN RETURN 'System';
  END user_display;

  -- Placeholder values that come from the ticket row (all empty when no ticket).
  PROCEDURE ticket_facts(
    p_ticket_id IN NUMBER,
    p_names     IN OUT NOCOPY apex_t_varchar2,
    p_values    IN OUT NOCOPY apex_t_varchar2) IS
    l_no     afh_tickets.ticket_no%TYPE;
    l_title  afh_tickets.title%TYPE;
    l_status VARCHAR2(255 CHAR);
    l_app    afh_applications.display_name%TYPE;
    l_env    afh_environments.env_code%TYPE;
    l_link   VARCHAR2(2000 CHAR);
    l_asg    NUMBER;
  BEGIN
    IF p_ticket_id IS NOT NULL THEN
      SELECT t.ticket_no, t.title,
             COALESCE(s.label, INITCAP(REPLACE(t.status_code, '_', ' '))),
             a.display_name, e.env_code, t.assignee_user_id
        INTO l_no, l_title, l_status, l_app, l_env, l_asg
        FROM afh_tickets t
        JOIN afh_applications a ON a.application_id = t.application_id
        LEFT JOIN afh_environments e ON e.environment_id = t.environment_id
        LEFT JOIN afh_workflow_statuses s ON s.status_code = t.status_code
       WHERE t.ticket_id = p_ticket_id;
      l_link := ticket_link(p_ticket_id);
    END IF;
    apex_string.push(p_names, 'TICKET_NO');   apex_string.push(p_values, l_no);
    apex_string.push(p_names, 'TITLE');       apex_string.push(p_values, l_title);
    apex_string.push(p_names, 'STATUS');      apex_string.push(p_values, l_status);
    apex_string.push(p_names, 'APPLICATION'); apex_string.push(p_values, l_app);
    apex_string.push(p_names, 'ENVIRONMENT'); apex_string.push(p_values, l_env);
    apex_string.push(p_names, 'LINK');        apex_string.push(p_values, COALESCE(l_link, c_link_unavailable));
    apex_string.push(p_names, 'ASSIGNEE');    apex_string.push(p_values, CASE WHEN l_asg IS NULL THEN 'nobody yet' ELSE user_display(l_asg) END);
  END ticket_facts;

  -- Placeholder values that describe the parties and the message.
  -- p_recipient_name replaces the recipient's name (a distribution list has no Hub user).
  PROCEDURE party_facts(
    p_recipient_id IN NUMBER,
    p_summary      IN VARCHAR2,
    p_names        IN OUT NOCOPY apex_t_varchar2,
    p_values       IN OUT NOCOPY apex_t_varchar2,
    p_recipient_name IN VARCHAR2 DEFAULT NULL) IS
  BEGIN
    apex_string.push(p_names, 'ACTOR');        apex_string.push(p_values, user_display(afh_security_pkg.current_user_id));
    apex_string.push(p_names, 'RECIPIENT');    apex_string.push(p_values, COALESCE(p_recipient_name, user_display(p_recipient_id)));
    apex_string.push(p_names, 'PRODUCT_NAME'); apex_string.push(p_values, product_name);
    apex_string.push(p_names, 'SUMMARY');      apex_string.push(p_values, p_summary);
  END party_facts;

  FUNCTION substitute(
    p_text   IN CLOB,
    p_names  IN apex_t_varchar2,
    p_values IN apex_t_varchar2) RETURN CLOB IS
    l_out CLOB := p_text;
  BEGIN
    FOR i IN 1 .. p_names.COUNT LOOP
      l_out := REPLACE(l_out, '#' || p_names(i) || '#', p_values(i));
    END LOOP;
    RETURN l_out;
  END substitute;

  -- For a recipient the Hub is closed to (REPORTER_HUB_ACCESS = N, Release 1.0.86): a template line
  -- holding only #LINK# goes, with the label line right above it when that ends in a colon ("Open
  -- the ticket:"); a #LINK# inside other text goes on its own and the words around it stay. Then the
  -- extra blank lines close up. Works on any admin-edited template.
  FUNCTION without_link(p_body IN CLOB) RETURN CLOB IS
    c_nl  CONSTANT VARCHAR2(1)  := CHR(10);
    c_sp  CONSTANT VARCHAR2(10) := '[ ' || CHR(9) || CHR(13) || ']*';
    c_any CONSTANT VARCHAR2(10) := '[^' || c_nl || ']*';
    l_out CLOB;
  BEGIN
    l_out := REGEXP_REPLACE(p_body, c_any || ':' || c_sp || c_nl || c_sp || '#LINK#' || c_sp || '(' || c_nl || '|$)');
    l_out := REGEXP_REPLACE(l_out, '(^|' || c_nl || ')' || c_sp || '#LINK#' || c_sp || '(' || c_nl || '|$)', '\1');
    l_out := REPLACE(l_out, '#LINK#');
    RETURN REGEXP_REPLACE(l_out, c_nl || '{3,}', c_nl || c_nl);
  END without_link;

  -- Plain-text rendering only: nothing is HTML-escaped because the mail channel is
  -- text. Callers guarantee p_summary carries no restricted facts (spec §19.2).
  PROCEDURE render_core(
    p_event_code   IN  VARCHAR2,
    p_channel_code IN  VARCHAR2,
    p_ticket_id    IN  NUMBER,
    p_recipient_id IN  NUMBER,
    p_summary      IN  VARCHAR2,
    p_items        IN  CLOB,
    o_subject      OUT VARCHAR2,
    o_body         OUT CLOB) IS
    l_subject VARCHAR2(500 CHAR);
    l_body    CLOB;
    l_names   apex_t_varchar2 := apex_t_varchar2();
    l_values  apex_t_varchar2 := apex_t_varchar2();
  BEGIN
    IF NOT load_template(p_event_code, p_channel_code, l_subject, l_body) THEN
      fallback_template(p_event_code, p_channel_code, l_subject, l_body);
    END IF;
    IF p_channel_code = c_channel_email AND p_recipient_id IS NOT NULL
       AND NOT afh_security_pkg.hub_open_to(p_recipient_id) THEN
      l_body    := without_link(l_body);
      l_subject := RTRIM(REPLACE(l_subject, '#LINK#'));
    END IF;
    ticket_facts(p_ticket_id, l_names, l_values);
    party_facts(p_recipient_id, p_summary, l_names, l_values);
    o_subject := SUBSTR(substitute(l_subject, l_names, l_values), 1, 500);
    o_body    := REPLACE(substitute(l_body, l_names, l_values), '#ITEMS#', p_items);
  END render_core;

  PROCEDURE render_list(
    p_event_code IN  VARCHAR2,
    p_ticket_id  IN  NUMBER,
    p_summary    IN  VARCHAR2,
    o_subject    OUT VARCHAR2,
    o_body       OUT CLOB) IS
    l_subject VARCHAR2(500 CHAR);
    l_body    CLOB;
    l_team    VARCHAR2(300 CHAR);
    l_names   apex_t_varchar2 := apex_t_varchar2();
    l_values  apex_t_varchar2 := apex_t_varchar2();
  BEGIN
    IF NOT load_template(p_event_code, c_channel_email, l_subject, l_body) THEN
      fallback_template(p_event_code, c_channel_email, l_subject, l_body);
    END IF;
    IF afh_security_pkg.config_yn('REPORTER_HUB_ACCESS', 'Y') = 'N' THEN
      l_body    := without_link(l_body);
      l_subject := RTRIM(REPLACE(l_subject, '#LINK#'));
    END IF;
    SELECT a.display_name || ' team' INTO l_team
      FROM afh_tickets t JOIN afh_applications a ON a.application_id = t.application_id
     WHERE t.ticket_id = p_ticket_id;
    ticket_facts(p_ticket_id, l_names, l_values);
    party_facts(NULL, p_summary, l_names, l_values, l_team);
    o_subject := SUBSTR(substitute(l_subject, l_names, l_values), 1, 500);
    o_body    := substitute(l_body, l_names, l_values);
  END render_list;

  -- ------------------------------------------------------------------ delivery
  -- Addresses are stripped before anything reaches the integration-health table.
  FUNCTION safe_error(p_text IN VARCHAR2) RETURN VARCHAR2 IS
  BEGIN
    RETURN SUBSTR(REGEXP_REPLACE(p_text, '[[:alnum:]._%+-]+@[[:alnum:].-]+', '[address]'), 1, 300);
  END safe_error;

  PROCEDURE record_attempt(
    p_notification_id IN NUMBER,
    p_attempts        IN NUMBER,
    p_max_retries     IN PLS_INTEGER,
    p_error           IN VARCHAR2) IS
    l_state afh_notifications.state_code%TYPE :=
      CASE WHEN p_attempts >= p_max_retries THEN 'FAILED' ELSE 'QUEUED' END;
  BEGIN
    UPDATE afh_notifications n
       SET n.delivery_attempts = p_attempts,
           n.last_attempt_at   = SYSTIMESTAMP,
           n.error_code        = afh_security_pkg.c_err_mail_001,
           n.error_detail      = SUBSTR(p_error, 1, 2000),
           n.state_code        = l_state
     WHERE n.notification_id = p_notification_id;
    IF l_state = 'FAILED' THEN
      afh_audit_pkg.log_integration_event(
        p_event_code  => 'MAIL',
        p_result_code => 'FAILED',
        p_safe_detail => 'notification_id=' || p_notification_id
                      || ' attempts=' || p_attempts || ' ' || safe_error(p_error));
    END IF;
  END record_attempt;

  PROCEDURE deliver_one(p_notification_id IN NUMBER, p_max_retries IN PLS_INTEGER) IS
    l_email    afh_users.email%TYPE;
    l_subject  afh_notifications.subject%TYPE;
    l_body     CLOB;
    l_attempts NUMBER;
    l_from     VARCHAR2(320 CHAR) := TRIM(afh_security_pkg.config_value('MAIL_FROM'));
    l_mail_id  NUMBER;
  BEGIN
    -- a distribution-list mail has no Hub user: its address is on the row (Release 1.0.89)
    SELECT COALESCE(u.email, n.recipient_email), n.subject, n.body, n.delivery_attempts
      INTO l_email, l_subject, l_body, l_attempts
      FROM afh_notifications n
      LEFT JOIN afh_users u ON u.user_id = n.recipient_user_id
     WHERE n.notification_id = p_notification_id
       AND n.channel_code = c_channel_email
       AND n.state_code = 'QUEUED'
       FOR UPDATE OF n.notification_id SKIP LOCKED;   -- two senders never take the same row
    BEGIN
      IF l_from IS NULL THEN
        afh_security_pkg.raise_error(afh_security_pkg.c_err_mail_001, 'MAIL_FROM is not configured.');
      END IF;
      IF l_email IS NULL THEN
        afh_security_pkg.raise_error(afh_security_pkg.c_err_mail_001, 'The recipient has no e-mail address.');
      END IF;
      l_mail_id := apex_mail.send(p_to => l_email, p_from => l_from, p_subj => l_subject, p_body => l_body);
      -- SENT means "handed to the APEX mail queue". APEX delivers that queue asynchronously
      -- (its ORACLE_APEX_MAIL_QUEUE job, started by push_apex_queue once this is committed),
      -- so the relay's verdict is read back later by reconcile_relay through apex_mail_id.
      UPDATE afh_notifications n
         SET n.state_code = 'SENT', n.sent_at = SYSTIMESTAMP, n.apex_mail_id = l_mail_id,
             n.delivery_attempts = l_attempts + 1, n.last_attempt_at = SYSTIMESTAMP,
             n.error_code = NULL, n.error_detail = NULL
       WHERE n.notification_id = p_notification_id;
    EXCEPTION
      WHEN OTHERS THEN
        record_attempt(p_notification_id, l_attempts + 1, p_max_retries, SQLERRM);
    END;
  EXCEPTION
    WHEN NO_DATA_FOUND THEN NULL;   -- already handled by another worker run
  END deliver_one;

  -- Relay outcome for e-mails already handed to APEX_MAIL. A row in APEX_MAIL_LOG carrying
  -- mail_send_error means the relay refused the message after APEX's own retries (found
  -- 2026-09-06: the SES sandbox rejected an unverified recipient while the notification read
  -- SENT). Mark it FAILED with that reason so the admin sees it and can requeue it.
  PROCEDURE reconcile_relay(p_max_rows IN PLS_INTEGER DEFAULT 500) IS
  BEGIN
    FOR r IN (SELECT n.notification_id, l.mail_send_error
                FROM afh_notifications n
                JOIN apex_mail_log l ON l.mail_id = n.apex_mail_id
               WHERE n.channel_code = c_channel_email
                 AND n.state_code   = 'SENT'
                 AND n.apex_mail_id IS NOT NULL
                 AND n.sent_at      > SYSTIMESTAMP - INTERVAL '14' DAY
                 AND l.mail_send_error IS NOT NULL
               ORDER BY n.notification_id
               FETCH FIRST GREATEST(NVL(p_max_rows, 500), 1) ROWS ONLY) LOOP
      UPDATE afh_notifications n
         SET n.state_code      = 'FAILED',
             n.error_code      = afh_security_pkg.c_err_mail_001,
             n.error_detail    = SUBSTR(r.mail_send_error, 1, 2000),
             n.last_attempt_at = SYSTIMESTAMP
       WHERE n.notification_id = r.notification_id;
      afh_audit_pkg.log_integration_event(
        p_event_code  => 'MAIL',
        p_result_code => 'FAILED',
        p_safe_detail => 'notification_id=' || r.notification_id || ' relay refused: ' || safe_error(r.mail_send_error));
    END LOOP;
  END reconcile_relay;

  PROCEDURE mark_skipped_disabled(p_notification_id IN NUMBER) IS
  BEGIN
    UPDATE afh_notifications n
       SET n.state_code = 'SKIPPED_DISABLED', n.last_attempt_at = SYSTIMESTAMP
     WHERE n.notification_id = p_notification_id
       AND n.state_code = 'QUEUED';
  END mark_skipped_disabled;

  FUNCTION skip_stale RETURN PLS_INTEGER IS
    l_hours NUMBER := afh_security_pkg.config_number('MAIL_STALE_HOURS', 24);
  BEGIN
    IF NVL(l_hours, 0) <= 0 THEN
      RETURN 0;
    END IF;
    UPDATE afh_notifications n
       SET n.state_code = 'SKIPPED', n.skip_reason = c_skip_stale, n.last_attempt_at = SYSTIMESTAMP
     WHERE n.channel_code = c_channel_email
       AND n.state_code = 'QUEUED'
       AND n.last_attempt_at IS NULL
       AND n.creation_date < SYSTIMESTAMP - NUMTODSINTERVAL(l_hours, 'HOUR');
    RETURN SQL%ROWCOUNT;
  END skip_stale;

  FUNCTION retry_wait_seconds(p_attempts IN NUMBER) RETURN NUMBER IS
  BEGIN
    RETURN CASE WHEN NVL(p_attempts, 0) <= 0 THEN 0 ELSE 15 * POWER(4, LEAST(p_attempts, 6) - 1) END;
  END retry_wait_seconds;

  -- ------------------------------------------------------------------ immediate sending
  FUNCTION send_already_requested RETURN BOOLEAN IS
    l_cnt PLS_INTEGER;
  BEGIN
    IF g_send_job IS NULL OR g_send_tx IS NULL
       OR g_send_tx <> NVL(DBMS_TRANSACTION.local_transaction_id, '-') THEN
      RETURN FALSE;
    END IF;
    -- a rollback to a savepoint keeps the transaction but takes the job with it
    SELECT COUNT(*) INTO l_cnt FROM user_jobs WHERE job = g_send_job;
    RETURN l_cnt > 0;
  END send_already_requested;

  -- DBMS_JOB and not DBMS_SCHEDULER: only DBMS_JOB.SUBMIT belongs to the caller's transaction
  -- (DBMS_SCHEDULER.CREATE_JOB commits). Called dynamically because hardened databases revoke
  -- EXECUTE on it from PUBLIC, and the product must still compile and work there.
  PROCEDURE request_send IS
  BEGIN
    IF afh_security_pkg.config_yn('MAIL_ENABLED', 'N') <> 'Y' OR send_already_requested THEN
      RETURN;
    END IF;
    EXECUTE IMMEDIATE 'BEGIN sys.dbms_job.submit(:job, :what); END;'
      USING OUT g_send_job, IN DBMS_ASSERT.enquote_name($$PLSQL_UNIT_OWNER, FALSE) || '.afh_notification_pkg.send_now;';
    g_send_tx := DBMS_TRANSACTION.local_transaction_id;
  EXCEPTION
    WHEN OTHERS THEN   -- a ticket must never fail to save over this; the timed worker sends the mail
      g_send_job := NULL;
      g_send_tx  := NULL;
  END request_send;

  FUNCTION has_unpushed_mail RETURN BOOLEAN IS
    l_cnt PLS_INTEGER;
  BEGIN
    SELECT COUNT(*) INTO l_cnt
      FROM afh_notifications n
      JOIN apex_mail_queue q ON q.id = n.apex_mail_id
     WHERE n.channel_code = c_channel_email
       AND n.state_code   = 'SENT'
       AND n.sent_at      > SYSTIMESTAMP - INTERVAL '1' DAY
       AND NVL(q.mail_send_count, 0) = 0      -- never attempted: do not burn APEX's own retries
       AND ROWNUM = 1;
    RETURN l_cnt > 0;
  END has_unpushed_mail;

  PROCEDURE push_apex_queue IS
  BEGIN
    IF g_batch_commit THEN
      apex_mail.push_queue;
    END IF;
  EXCEPTION
    WHEN OTHERS THEN   -- the mail is already in the APEX queue; its own job delivers it
      afh_audit_pkg.log_integration_event(
        p_event_code => 'MAIL', p_result_code => 'FAILED',
        p_safe_detail => 'APEX mail queue could not be started: ' || safe_error(SQLERRM));
  END push_apex_queue;

  -- ------------------------------------------------------------------ digests
  PROCEDURE set_rows_state(p_ids IN t_ids, p_state IN VARCHAR2) IS
  BEGIN
    FORALL i IN 1 .. p_ids.COUNT
      UPDATE afh_notifications n
         SET n.state_code = p_state, n.sent_at = SYSTIMESTAMP
       WHERE n.notification_id = p_ids(i)
         AND n.state_code = 'NEW';
  END set_rows_state;

  FUNCTION build_items(p_items IN t_items) RETURN CLOB IS
    l_out CLOB;
  BEGIN
    DBMS_LOB.createtemporary(l_out, TRUE);
    FOR i IN 1 .. p_items.COUNT LOOP
      DBMS_LOB.append(l_out, TO_CLOB(
        COALESCE(p_items(i).ticket_no, '-') || ' - ' || p_items(i).subject || CHR(10)));
    END LOOP;
    RETURN l_out;
  END build_items;

  PROCEDURE digest_for_user(p_user_id IN NUMBER, p_frequency IN VARCHAR2) IS
    l_rows    t_items;
    l_ids     t_ids := t_ids();
    l_email   afh_users.email%TYPE;
    l_subject VARCHAR2(500 CHAR);
    l_body    CLOB;
  BEGIN
    SELECT n.notification_id, t.ticket_no, n.subject
      BULK COLLECT INTO l_rows
      FROM afh_notifications n
      LEFT JOIN afh_tickets t ON t.ticket_id = n.ticket_id
     WHERE n.recipient_user_id = p_user_id
       AND n.channel_code = c_channel_digest
       AND n.state_code = 'NEW'
       AND n.digest_frequency = p_frequency
     ORDER BY n.notification_id;
    IF l_rows.COUNT = 0 THEN
      RETURN;
    END IF;
    l_ids.EXTEND(l_rows.COUNT);
    FOR i IN 1 .. l_rows.COUNT LOOP
      l_ids(i) := l_rows(i).notification_id;
    END LOOP;
    SELECT u.email INTO l_email FROM afh_users u WHERE u.user_id = p_user_id;
    IF l_email IS NULL THEN
      set_rows_state(l_ids, 'CANCELLED');   -- nowhere to send; do not accumulate forever
      RETURN;
    END IF;
    render_core(c_ev_digest, c_channel_email, NULL, p_user_id,
                l_rows.COUNT || ' update(s)', build_items(l_rows), l_subject, l_body);
    INSERT INTO afh_notifications (
      recipient_user_id, ticket_id, event_code, channel_code, state_code,
      subject, body, delivery_attempts, digest_frequency)
    VALUES (
      p_user_id, NULL, c_ev_digest, c_channel_email, 'QUEUED',
      l_subject, l_body, 0, p_frequency);
    request_send;
    set_rows_state(l_ids, 'DIGESTED');
  END digest_for_user;

  -- ------------------------------------------------------------------ commit control
  PROCEDURE batch_commit IS
  BEGIN
    IF g_batch_commit THEN
      COMMIT;   -- documented exception: job entry points commit per row/recipient
    END IF;
  END batch_commit;

  $IF afh_compile_flags.test_mode $THEN
  PROCEDURE set_batch_commit(p_enabled IN BOOLEAN) IS
  BEGIN
    g_batch_commit := p_enabled;
  END set_batch_commit;
  $END
END afh_notification_int_pkg;
/
