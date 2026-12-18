CREATE OR REPLACE PACKAGE afh_notification_int_pkg AUTHID DEFINER AS
  -- ---------------------------------------------------------------------------
  -- AFH_NOTIFICATION_INT_PKG — private helpers for AFH_NOTIFICATION_PKG:
  -- channel decision core (SQL-callable for AFH_V_NOTIFICATION_PREFS), template
  -- rendering, mail transport, digest assembly, and batch-commit control.
  -- Not a public API: APEX pages and other packages call AFH_NOTIFICATION_PKG.
  -- Spec §19, WU-12. Split from the main body to respect the 800-line file rule.
  -- ---------------------------------------------------------------------------

  c_channel_in_app CONSTANT VARCHAR2(30) := 'IN_APP';
  c_channel_email  CONSTANT VARCHAR2(30) := 'EMAIL';
  c_channel_digest CONSTANT VARCHAR2(30) := 'DIGEST';
  c_ev_digest      CONSTANT VARCHAR2(30) := 'DIGEST';   -- event code of the digest mail itself

  c_mail_text_max    CONSTANT PLS_INTEGER  := 900;   -- characters of typed text carried in a mail
  c_link_unavailable CONSTANT VARCHAR2(80) := '(link unavailable until BASE_URL is configured)';

  -- Every event code the package accepts (PRD §7.9 list).
  FUNCTION is_known_event(p_event_code IN VARCHAR2) RETURN BOOLEAN;
  -- Human label for an event code ('Assigned to you', 'New comment', ...). SQL-safe.
  FUNCTION event_label(p_event_code IN VARCHAR2) RETURN VARCHAR2;
  -- Text typed by the actor (question, answer, reason, resolution) as a notification summary, shortened
  -- when very long. A placeholder value holds 4000 bytes. p_tail follows a shortened text.
  FUNCTION mail_text(p_label IN VARCHAR2, p_text IN VARCHAR2, p_fallback IN VARCHAR2, p_tail IN VARCHAR2 DEFAULT NULL)
    RETURN VARCHAR2;

  -- ----------------------------------------------------------------- skipped e-mail (Release 1.0.77)
  -- Why an EMAIL row was created in state SKIPPED instead of QUEUED (design 2026-12-11).
  c_skip_actor       CONSTANT VARCHAR2(30) := 'ACTOR';        -- the person who acted, no role kept them
  c_skip_template    CONSTANT VARCHAR2(30) := 'TEMPLATE_OFF'; -- the EMAIL template is inactive
  c_skip_muted       CONSTANT VARCHAR2(30) := 'MUTED';        -- the recipient muted the ticket
  c_skip_turned_off  CONSTANT VARCHAR2(30) := 'TURNED_OFF';   -- the recipient turned this event's mail off
  c_skip_in_app_only CONSTANT VARCHAR2(30) := 'IN_APP_ONLY';  -- the recipient's preset is In-app only
  c_skip_preset      CONSTANT VARCHAR2(30) := 'PRESET';       -- a follower whose preset does not mail this event
  c_skip_no_address  CONSTANT VARCHAR2(30) := 'NO_ADDRESS';   -- the recipient has no e-mail address
  c_skip_stale       CONSTANT VARCHAR2(30) := 'STALE';        -- queued too long ago to send late
  c_skip_covered     CONSTANT VARCHAR2(30) := 'COVERED';      -- the same change was mailed as its specific event

  -- NULL when the e-mail of p_event_code goes to p_user_id, otherwise the skip reason (MUTED,
  -- TURNED_OFF, IN_APP_ONLY, PRESET). p_by_role = 'Y' when a template role (reporter, assignee,
  -- owner, target) names the person: then the preset's event list does not apply, only In-app only.
  -- p_is_direct = 'Y' for a task given to the person (assignment, question, test): mute does not stop it.
  FUNCTION email_skip_reason(
    p_user_id        IN NUMBER,
    p_application_id IN NUMBER,
    p_ticket_id      IN NUMBER,
    p_event_code     IN VARCHAR2,
    p_by_role        IN VARCHAR2,
    p_is_direct      IN VARCHAR2 DEFAULT 'N') RETURN VARCHAR2;

  -- Label of a skip reason for screens ('Template inactive', ...).
  FUNCTION skip_reason_label(p_reason IN VARCHAR2) RETURN VARCHAR2;

  -- ----------------------------------------------------------------- decision core
  -- Spec §19.1 precedence with the application supplied directly (the public
  -- resolve_channels derives it from the ticket). p_ticket_id NULL = no mute lookup.
  PROCEDURE resolve_core(
    p_user_id        IN  NUMBER,
    p_application_id IN  NUMBER,
    p_ticket_id      IN  NUMBER,
    p_event_code     IN  VARCHAR2,
    p_is_direct_task IN  VARCHAR2,
    o_in_app         OUT VARCHAR2,
    o_email          OUT VARCHAR2,
    o_digest         OUT VARCHAR2);
  -- SQL wrapper for views: the decision for one channel ('IN_APP' -> Y/N,
  -- 'EMAIL' -> Y/N, 'DIGEST' -> NONE/DAILY/WEEKLY) for a hypothetical non-direct,
  -- non-muted event of p_event_code in p_application_id (NULL = global scope).
  FUNCTION channel_decision(
    p_user_id        IN NUMBER,
    p_application_id IN NUMBER,
    p_event_code     IN VARCHAR2,
    p_channel_code   IN VARCHAR2) RETURN VARCHAR2;

  -- ----------------------------------------------------------------- rendering
  -- Same contract as afh_notification_pkg.render plus p_items for the DIGEST mail.
  -- p_ticket_id may be NULL (digest): ticket placeholders render empty.
  PROCEDURE render_core(
    p_event_code   IN  VARCHAR2,
    p_channel_code IN  VARCHAR2,
    p_ticket_id    IN  NUMBER,
    p_recipient_id IN  NUMBER,
    p_summary      IN  VARCHAR2,
    p_items        IN  CLOB,
    o_subject      OUT VARCHAR2,
    o_body         OUT CLOB);
  -- The EMAIL template rendered for an application's distribution list (Release 1.0.89): greets
  -- "<application> team", and leaves the ticket link out while REPORTER_HUB_ACCESS = N because
  -- the Hub cannot tell whether the list's members hold a Hub role.
  PROCEDURE render_list(
    p_event_code IN  VARCHAR2,
    p_ticket_id  IN  NUMBER,
    p_summary    IN  VARCHAR2,
    o_subject    OUT VARCHAR2,
    o_body       OUT CLOB);
  FUNCTION ticket_link(p_ticket_id IN NUMBER) RETURN VARCHAR2;
  -- Relative in-app link for afh_notifications.link_target.
  FUNCTION in_app_link(p_ticket_no IN VARCHAR2) RETURN VARCHAR2;
  -- The stored in-app link with its application and session tokens filled in (AFH_V_MY_NOTIFICATIONS).
  -- Unchanged when there is no application id (outside an APEX session).
  FUNCTION resolve_link(p_link IN VARCHAR2, p_app_id IN VARCHAR2, p_session IN VARCHAR2) RETURN VARCHAR2;
  FUNCTION product_name RETURN VARCHAR2;

  -- ----------------------------------------------------------------- delivery
  -- Deliver one QUEUED EMAIL row through APEX_MAIL inside an existing APEX session.
  -- Updates the row to SENT, or records the attempt (QUEUED again / FAILED).
  -- Never raises; the caller commits.
  PROCEDURE deliver_one(p_notification_id IN NUMBER, p_max_retries IN PLS_INTEGER);
  PROCEDURE mark_skipped_disabled(p_notification_id IN NUMBER);
  -- QUEUED rows never tried and older than MAIL_STALE_HOURS become SKIPPED (STALE): mail switched
  -- on after a pause must not deliver yesterday's news. Returns the number of rows.
  FUNCTION skip_stale RETURN PLS_INTEGER;
  -- Seconds to wait before attempt n+1 after n failed attempts: 15, 60, 240 ...
  FUNCTION retry_wait_seconds(p_attempts IN NUMBER) RETURN NUMBER;
  -- Start afh_notification_pkg.send_now when the current transaction commits (a transactional
  -- one-off job: no commit, no send). One request per transaction; nothing while mail is off.
  -- Never raises: without it the timed AFH_JOB_MAIL_WORKER sends the mail.
  PROCEDURE request_send;
  -- TRUE when mail this product committed to the APEX queue has not been attempted yet.
  FUNCTION has_unpushed_mail RETURN BOOLEAN;
  -- Ask APEX to deliver its mail queue now. Call only after the mail is committed: the run
  -- this starts cannot see uncommitted mail, which would then wait for APEX's 5-minute job.
  PROCEDURE push_apex_queue;
  -- SENT e-mails whose APEX_MAIL_LOG row carries a relay error become FAILED (with the reason).
  PROCEDURE reconcile_relay(p_max_rows IN PLS_INTEGER DEFAULT 500);
  -- Build the digest mail for one recipient and mark the NEW DIGEST rows DIGESTED
  -- (or CANCELLED when the user has no e-mail address). Never sends the same row twice.
  PROCEDURE digest_for_user(p_user_id IN NUMBER, p_frequency IN VARCHAR2);

  -- Batch commit used by the job entry points (process_mail_queue, send_digests).
  -- Under test_mode the test suite disables it so the harness can roll back.
  PROCEDURE batch_commit;
  $IF afh_compile_flags.test_mode $THEN
  PROCEDURE set_batch_commit(p_enabled IN BOOLEAN);
  $END
END afh_notification_int_pkg;
/
