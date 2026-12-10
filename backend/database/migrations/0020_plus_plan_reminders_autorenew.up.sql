-- Brings the server in line with the live site's billing (its migrations 020-026):
--   * the new middle plan "Plus"
--   * a record of every automatic switch to Free (plan_expiry_events)
--   * plan-ending reminder e-mails, one per stage per end date (plan_reminder_log)
--   * opt-in automatic renewal with a saved card token (auto_renewals; the token is stored encrypted, never the card number)
ALTER TABLE businesses MODIFY plan ENUM('free','growth','plus','business') NOT NULL DEFAULT 'free';
ALTER TABLE payments   MODIFY plan ENUM('growth','plus','business') NOT NULL;
ALTER TABLE payments   ADD COLUMN auto_renew TINYINT(1) NOT NULL DEFAULT 0 AFTER amount_minor;   -- the owner ticked "renew automatically" for this payment

CREATE TABLE plan_expiry_events (
  id               BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  business_id      CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  previous_plan    VARCHAR(20) NOT NULL,
  previous_expiry  DATETIME(3) NULL,
  switched_at      DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  PRIMARY KEY (id),
  KEY idx_pee_business (business_id, switched_at),
  CONSTRAINT fk_pee_business FOREIGN KEY (business_id) REFERENCES businesses(id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

-- One row per (business, end date, stage): the unique key is what guarantees "never twice". Paying again changes the end date, which starts a fresh set.
CREATE TABLE plan_reminder_log (
  id               BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  business_id      CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  plan_expiry      DATETIME(3) NOT NULL,
  stage            ENUM('d7','d3','d1','ended','free') NOT NULL,
  status           ENUM('sent','failed') NOT NULL,
  attempts         TINYINT UNSIGNED NOT NULL DEFAULT 1,
  last_error       VARCHAR(300) NULL,
  next_attempt_at  DATETIME(3) NULL,
  created_at       DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  updated_at       DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3),
  PRIMARY KEY (id),
  UNIQUE KEY uq_reminder (business_id, plan_expiry, stage),
  CONSTRAINT fk_prl_business FOREIGN KEY (business_id) REFERENCES businesses(id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE auto_renewals (
  business_id         CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  user_id             CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NULL,
  email               VARCHAR(254) NOT NULL,
  authorization_enc   VARCHAR(400) CHARACTER SET ascii NOT NULL,            -- the provider's reusable card token, encrypted with the app key
  card_brand          VARCHAR(30) NULL,
  card_last4          CHAR(4) NULL,
  plan                ENUM('growth','plus','business') NOT NULL,
  cycle               ENUM('monthly','quarterly','yearly') NOT NULL,
  currency            CHAR(3) NOT NULL,
  status              ENUM('active','off') NOT NULL DEFAULT 'active',
  for_expiry          DATETIME(3) NULL,                                       -- the end date the attempts below were made for
  attempts            TINYINT UNSIGNED NOT NULL DEFAULT 0,
  last_attempt_at     DATETIME(3) NULL,
  last_result         ENUM('pending','success','failed','needs_review') NULL,
  last_error          VARCHAR(300) NULL,
  created_at          DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  updated_at          DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3),
  PRIMARY KEY (business_id),
  CONSTRAINT fk_ar_business FOREIGN KEY (business_id) REFERENCES businesses(id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;
