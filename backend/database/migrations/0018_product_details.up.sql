-- Trade-specific facts about an item that the till does not need to know:
--   pharmacy: expiry date and batch number (products only)
--   beauty / professional services: how long it takes and how it is charged (services only)
-- Kept apart from `products` on purpose so the offline sync protocol and the till are untouched.
CREATE TABLE product_details (
  product_id        CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  business_id       CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  expiry_date       DATE NULL,
  batch_no          VARCHAR(60) NULL,
  duration_minutes  SMALLINT UNSIGNED NULL,
  rate_unit         ENUM('fixed','hour','day') NULL,
  updated_at        DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3),
  PRIMARY KEY (product_id),
  KEY idx_pd_expiry (business_id, expiry_date),
  CONSTRAINT fk_pd_business FOREIGN KEY (business_id) REFERENCES businesses(id) ON DELETE RESTRICT,
  CONSTRAINT fk_pd_product FOREIGN KEY (product_id) REFERENCES products(id) ON DELETE RESTRICT,
  CONSTRAINT chk_pd_duration CHECK (duration_minutes IS NULL OR duration_minutes BETWEEN 5 AND 1440)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;
