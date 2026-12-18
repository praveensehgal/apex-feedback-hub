-- AFH_V_MAIL_LOG: every e-mail notification with its state and, for a mail that was not sent,
-- the reason (Page 67, Release 1.0.77). No bodies, and no addresses of Hub users; a mail to an
-- application's distribution list (no Hub user, Release 1.0.89) shows the list address the
-- administrator configured.
CREATE OR REPLACE FORCE VIEW afh_v_mail_log AS
SELECT n.notification_id,
       n.creation_date,
       n.ticket_id,
       t.ticket_no,
       n.event_code,
       afh_notification_int_pkg.event_label(n.event_code)        AS event_label,
       n.recipient_user_id,
       CASE WHEN n.recipient_user_id IS NULL
            THEN 'Distribution list: ' || n.recipient_email
            ELSE u.display_name END                               AS recipient_name,
       n.actor_user_id,
       a.display_name                                            AS actor_name,
       n.state_code,
       CASE n.state_code
         WHEN 'QUEUED'           THEN 'Waiting to send'
         WHEN 'SENT'             THEN 'Sent'
         WHEN 'FAILED'           THEN 'Failed'
         WHEN 'SKIPPED'          THEN 'Not sent'
         WHEN 'SKIPPED_DISABLED' THEN 'Not sent: mail switched off'
         WHEN 'CANCELLED'        THEN 'Cancelled'
         ELSE INITCAP(n.state_code)
       END                                                       AS state_label,
       n.skip_reason,
       CASE WHEN n.skip_reason IS NOT NULL
            THEN afh_notification_int_pkg.skip_reason_label(n.skip_reason) END AS skip_reason_label,
       n.subject,
       n.delivery_attempts,
       n.sent_at,
       n.error_code
  FROM afh_notifications n
  LEFT JOIN afh_users u ON u.user_id = n.recipient_user_id
  LEFT JOIN afh_users a ON a.user_id = n.actor_user_id
  LEFT JOIN afh_tickets t ON t.ticket_id = n.ticket_id
 WHERE n.channel_code = 'EMAIL';
COMMENT ON TABLE afh_v_mail_log IS 'E-mail notifications with state and the reason a mail was not sent (Page 67)';
