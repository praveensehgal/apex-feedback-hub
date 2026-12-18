CREATE OR REPLACE PACKAGE afh_notification_list_pkg AUTHID DEFINER AS
  -- ---------------------------------------------------------------------------
  -- AFH_NOTIFICATION_LIST_PKG — e-mail to an application's distribution list
  -- (AFH_APPLICATIONS.mail_list, Release 1.0.89). Called by afh_notification_pkg
  -- when an event's EMAIL template has to_app_list = 'Y'. Rows go to the same mail
  -- queue as every other e-mail, with recipient_user_id NULL and the address in
  -- recipient_email. No permission check and no commit: the caller's transaction
  -- owns both, as for every other mail raised by a ticket change.
  -- ---------------------------------------------------------------------------

  -- Called by afh_notification_pkg.raise_event before any mail of an event. p_dedupe = 'Y'
  -- (the previous event on the same ticket was the same change, e.g. Resolved before Status
  -- changed): addresses that event mailed are left out of this one, as Hub users are.
  PROCEDURE start_event(p_ticket_id IN NUMBER, p_dedupe IN VARCHAR2);

  -- Queue one mail per address on the ticket application's list, leaving out any address a
  -- Hub user in p_mailed already gets this mail at, the addresses the previous event of the
  -- same change mailed (start_event), and the address of the person who acted unless
  -- p_keep_actor = 'Y'. Returns the number queued.
  FUNCTION raise(
    p_event_code IN VARCHAR2,
    p_ticket_id  IN NUMBER,
    p_app_id     IN NUMBER,
    p_summary    IN VARCHAR2,
    p_actor      IN NUMBER,
    p_keep_actor IN VARCHAR2,
    p_task_id    IN NUMBER,
    p_link       IN VARCHAR2,
    p_mailed     IN apex_t_number) RETURN PLS_INTEGER;
END afh_notification_list_pkg;
/
