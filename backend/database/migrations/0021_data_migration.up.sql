-- Bookkeeping for the one-off import from the old (Supabase) system. These tables hold NO tenant data of their
-- own beyond a rejected source row's JSON, so they are not part of per-business export/purge.
CREATE TABLE migration_runs (
  id             CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  kind           ENUM('dry-run','import','delta') NOT NULL,
  status         ENUM('running','completed','failed','rolled_back') NOT NULL DEFAULT 'running',
  manifest_sha   CHAR(64) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  summary        JSON NULL,
  started_at     DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  finished_at    DATETIME(3) NULL,
  PRIMARY KEY (id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

-- Every row an import wrote, so a rollback removes exactly those rows and never anything created afterwards.
CREATE TABLE migration_imported (
  run_id        CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  target_table  VARCHAR(40) CHARACTER SET ascii NOT NULL,
  target_key    VARCHAR(80) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  PRIMARY KEY (run_id, target_table, target_key),
  CONSTRAINT fk_mig_imported_run FOREIGN KEY (run_id) REFERENCES migration_runs(id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

-- Source rows that could not be imported, with the reason. Nothing is dropped silently.
CREATE TABLE migration_rejects (
  id            BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  run_id        CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  source_table  VARCHAR(40) CHARACTER SET ascii NOT NULL,
  source_id     VARCHAR(80) CHARACTER SET ascii COLLATE ascii_bin NULL,
  reason        VARCHAR(200) NOT NULL,
  waived        TINYINT(1) NOT NULL DEFAULT 0 COMMENT 'owner explicitly accepted this loss',
  row_json      JSON NULL,
  created_at    DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  PRIMARY KEY (id),
  KEY ix_mig_rejects_run (run_id, source_table),
  CONSTRAINT fk_mig_rejects_run FOREIGN KEY (run_id) REFERENCES migration_runs(id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;
