-- Constraints for AFH_NOTIFICATIONS
DECLARE
  l_cnt PLS_INTEGER;
BEGIN
  SELECT COUNT(*) INTO l_cnt FROM user_constraints WHERE constraint_name = 'AFH_NOTIFICATIONS_FK1';
  IF l_cnt = 0 THEN
    EXECUTE IMMEDIATE q'[ALTER TABLE afh_notifications ADD CONSTRAINT AFH_NOTIFICATIONS_FK1 FOREIGN KEY (recipient_user_id) REFERENCES afh_users (user_id)]';
  END IF;
END;
/
DECLARE
  l_cnt PLS_INTEGER;
BEGIN
  SELECT COUNT(*) INTO l_cnt FROM user_constraints WHERE constraint_name = 'AFH_NOTIFICATIONS_FK2';
  IF l_cnt = 0 THEN
    EXECUTE IMMEDIATE q'[ALTER TABLE afh_notifications ADD CONSTRAINT AFH_NOTIFICATIONS_FK2 FOREIGN KEY (ticket_id) REFERENCES afh_tickets (ticket_id)]';
  END IF;
END;
/
DECLARE
  l_cnt PLS_INTEGER;
BEGIN
  SELECT COUNT(*) INTO l_cnt FROM user_constraints WHERE constraint_name = 'AFH_NOTIFICATIONS_FK3';
  IF l_cnt = 0 THEN
    EXECUTE IMMEDIATE q'[ALTER TABLE afh_notifications ADD CONSTRAINT AFH_NOTIFICATIONS_FK3 FOREIGN KEY (actor_user_id) REFERENCES afh_users (user_id)]';
  END IF;
END;
/
DECLARE
  l_cnt PLS_INTEGER;
BEGIN
  SELECT COUNT(*) INTO l_cnt FROM user_constraints WHERE constraint_name = 'AFH_NOTIFICATIONS_FK4';
  IF l_cnt = 0 THEN
    EXECUTE IMMEDIATE q'[ALTER TABLE afh_notifications ADD CONSTRAINT AFH_NOTIFICATIONS_FK4 FOREIGN KEY (task_id) REFERENCES afh_tasks (task_id)]';
  END IF;
END;
/
DECLARE
  l_cnt PLS_INTEGER;
BEGIN
  SELECT COUNT(*) INTO l_cnt FROM user_constraints WHERE constraint_name = 'AFH_NOTIFICATIONS_CK1';
  IF l_cnt = 0 THEN
    EXECUTE IMMEDIATE q'[ALTER TABLE afh_notifications ADD CONSTRAINT AFH_NOTIFICATIONS_CK1 CHECK (channel_code IN ('IN_APP','EMAIL','DIGEST'))]';
  END IF;
END;
/
DECLARE
  l_cnt PLS_INTEGER;
BEGIN
  -- SKIPPED (an e-mail that was not created, with skip_reason) added in Release 1.0.77: an
  -- older CK2 without it is replaced.
  SELECT COUNT(*) INTO l_cnt FROM user_constraints
   WHERE constraint_name = 'AFH_NOTIFICATIONS_CK2' AND search_condition_vc LIKE '%''SKIPPED''%';
  IF l_cnt = 0 THEN
    SELECT COUNT(*) INTO l_cnt FROM user_constraints WHERE constraint_name = 'AFH_NOTIFICATIONS_CK2';
    IF l_cnt > 0 THEN
      EXECUTE IMMEDIATE 'ALTER TABLE afh_notifications DROP CONSTRAINT AFH_NOTIFICATIONS_CK2';
    END IF;
    EXECUTE IMMEDIATE q'[ALTER TABLE afh_notifications ADD CONSTRAINT AFH_NOTIFICATIONS_CK2 CHECK (state_code IN ('NEW','READ','QUEUED','SENT','FAILED','SKIPPED','SKIPPED_DISABLED','DIGESTED','CANCELLED'))]';
  END IF;
END;
/
DECLARE
  l_cnt PLS_INTEGER;
BEGIN
  SELECT COUNT(*) INTO l_cnt FROM user_constraints WHERE constraint_name = 'AFH_NOTIFICATIONS_CK3';
  IF l_cnt = 0 THEN
    EXECUTE IMMEDIATE q'[ALTER TABLE afh_notifications ADD CONSTRAINT AFH_NOTIFICATIONS_CK3 CHECK (digest_frequency IS NULL OR digest_frequency IN ('DAILY','WEEKLY'))]';
  END IF;
END;
/
DECLARE
  l_cnt PLS_INTEGER;
BEGIN
  -- Added in Release 1.0.89: only an e-mail may go to an address instead of a Hub user.
  SELECT COUNT(*) INTO l_cnt FROM user_constraints WHERE constraint_name = 'AFH_NOTIFICATIONS_CK4';
  IF l_cnt = 0 THEN
    EXECUTE IMMEDIATE q'[ALTER TABLE afh_notifications ADD CONSTRAINT AFH_NOTIFICATIONS_CK4 CHECK (
      recipient_user_id IS NOT NULL OR (recipient_email IS NOT NULL AND channel_code = 'EMAIL'))]';
  END IF;
END;
/
