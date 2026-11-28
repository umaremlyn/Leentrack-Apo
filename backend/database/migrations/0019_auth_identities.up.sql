-- "Sign in with Google": which outside identity belongs to which user. The provider's own stable id (`sub`) is what identifies the person,
-- never the e-mail address alone (an e-mail can change hands; the Google account id cannot).
CREATE TABLE auth_identities (
  id          BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  user_id     CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  provider    VARCHAR(20) CHARACTER SET ascii NOT NULL,
  subject     VARCHAR(100) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  email       VARCHAR(254) NULL,
  created_at  DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  last_used_at DATETIME(3) NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_identity (provider, subject),
  KEY idx_identity_user (user_id),
  CONSTRAINT fk_identity_user FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;
