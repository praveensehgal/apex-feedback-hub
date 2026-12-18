-- AFH_V_TEMPLATES: notification templates with event labels (Page 65, admin only).
-- Authorization is enforced on the page; the view carries no restricted data.
CREATE OR REPLACE FORCE VIEW afh_v_templates AS
SELECT t.notification_template_id,
       t.event_code,
       afh_notification_int_pkg.event_label(t.event_code) AS event_label,
       t.channel_code,
       t.subject_template,
       t.body_template,
       t.is_active,
       t.description,
       t.to_reporter,
       t.to_assignee,
       t.to_owner,
       t.to_target,
       t.to_followers,
       t.to_actor,
       t.to_app_list,
       -- EMAIL rows: who gets the mail, for the list on page 65 (Release 1.0.77)
       CASE WHEN t.channel_code = 'EMAIL' AND t.event_code <> 'DIGEST' THEN
         NVL(LTRIM(CASE WHEN t.to_reporter  = 'Y' THEN ', Reporter' END
                || CASE WHEN t.to_assignee  = 'Y' THEN ', Assignee' END
                || CASE WHEN t.to_owner     = 'Y' THEN ', Owner' END
                || CASE WHEN t.to_target    = 'Y' THEN ', Addressed person' END
                || CASE WHEN t.to_followers = 'Y' THEN ', Followers' END
                || CASE WHEN t.to_app_list  = 'Y' THEN ', Distribution list' END, ', '), 'Nobody')
         || CASE WHEN t.to_actor = 'Y' THEN ' (even the person who acted)' END
       END AS recipients_label,
       CASE WHEN t.last_updated_by = t.created_by THEN 'N' ELSE 'Y' END AS is_customized_yn,
       t.created_by,
       t.creation_date,
       t.last_updated_by,
       t.last_update_date
  FROM afh_notification_templates t;

COMMENT ON TABLE afh_v_templates IS 'Notification templates per event and channel with a human event label, who gets the mail (EMAIL rows), and a flag showing whether an administrator has customized the row since install.';
