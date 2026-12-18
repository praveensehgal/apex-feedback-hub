CREATE OR REPLACE PACKAGE BODY afh_notification_list_pkg AS

  -- The addresses this event mailed, and those the previous event of the same change mailed.
  g_ticket  NUMBER;
  g_sent    apex_t_varchar2 := apex_t_varchar2();
  g_covered apex_t_varchar2 := apex_t_varchar2();

  PROCEDURE start_event(p_ticket_id IN NUMBER, p_dedupe IN VARCHAR2) IS
  BEGIN
    g_covered := CASE WHEN p_dedupe = 'Y' AND g_ticket = p_ticket_id THEN g_sent ELSE apex_t_varchar2() END;
    g_sent    := apex_t_varchar2();
    g_ticket  := p_ticket_id;
  END start_event;

  -- Lower-case addresses that must not get this mail through the list: Hub users already
  -- mailed for this event, the previous event's list addresses, and maybe the person who acted.
  FUNCTION skipped_addresses(p_mailed IN apex_t_number, p_actor IN NUMBER, p_keep_actor IN VARCHAR2)
    RETURN apex_t_varchar2 IS
    l_out apex_t_varchar2;
  BEGIN
    SELECT LOWER(TRIM(u.email)) BULK COLLECT INTO l_out
      FROM afh_users u
     WHERE u.email IS NOT NULL
       AND (u.user_id IN (SELECT m.column_value FROM TABLE(p_mailed) m)
            OR (u.user_id = p_actor AND p_keep_actor = 'N'));
    RETURN l_out MULTISET UNION g_covered;
  END skipped_addresses;

  FUNCTION raise(
    p_event_code IN VARCHAR2,
    p_ticket_id  IN NUMBER,
    p_app_id     IN NUMBER,
    p_summary    IN VARCHAR2,
    p_actor      IN NUMBER,
    p_keep_actor IN VARCHAR2,
    p_task_id    IN NUMBER,
    p_link       IN VARCHAR2,
    p_mailed     IN apex_t_number) RETURN PLS_INTEGER IS
    l_list    apex_t_varchar2 := afh_registry_pkg.mail_list_addresses(p_app_id);
    l_skip    apex_t_varchar2;
    l_subject VARCHAR2(500 CHAR);
    l_body    CLOB;
    l_count   PLS_INTEGER := 0;
  BEGIN
    IF l_list.COUNT = 0 THEN
      RETURN 0;
    END IF;
    l_skip := skipped_addresses(NVL(p_mailed, apex_t_number()), p_actor, p_keep_actor);
    afh_notification_int_pkg.render_list(p_event_code, p_ticket_id, p_summary, l_subject, l_body);
    FOR i IN 1 .. l_list.COUNT LOOP
      IF NOT l_list(i) MEMBER OF l_skip THEN
        INSERT INTO afh_notifications (
          recipient_user_id, recipient_email, ticket_id, event_code, channel_code, state_code,
          subject, body, delivery_attempts, actor_user_id, task_id, link_target)
        VALUES (
          NULL, l_list(i), p_ticket_id, p_event_code, 'EMAIL', 'QUEUED',
          l_subject, l_body, 0, p_actor, p_task_id, p_link);
        g_sent.EXTEND;
        g_sent(g_sent.COUNT) := l_list(i);
        l_count := l_count + 1;
      END IF;
    END LOOP;
    IF l_count > 0 THEN
      afh_notification_int_pkg.request_send;   -- goes out when the caller commits
    END IF;
    RETURN l_count;
  END raise;

END afh_notification_list_pkg;
/
