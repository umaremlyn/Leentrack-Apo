DROP TABLE IF EXISTS auto_renewals;
DROP TABLE IF EXISTS plan_reminder_log;
DROP TABLE IF EXISTS plan_expiry_events;
UPDATE businesses SET plan = 'growth' WHERE plan = 'plus';
UPDATE payments SET plan = 'growth' WHERE plan = 'plus';
ALTER TABLE businesses MODIFY plan ENUM('free','growth','business') NOT NULL DEFAULT 'free';
ALTER TABLE payments   MODIFY plan ENUM('growth','business') NOT NULL;
ALTER TABLE payments   DROP COLUMN auto_renew;
