-- Tailoring pack: customer measurement sets, work orders with stages, and deposits/part-payments.
-- Money here is NOT a sale: it is tracked on the order. Orders never touch stock or the sales/dashboard totals.
CREATE TABLE measurement_sets (
  id           CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  business_id  CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  customer_id  CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  label        VARCHAR(60) NOT NULL,
  unit         ENUM('in','cm') NOT NULL DEFAULT 'in',
  fields       TEXT NOT NULL,                 -- JSON object, kept as text on purpose: MySQL's JSON type re-sorts keys and the form's order (Neck, Chest, Waist…) matters
  notes        VARCHAR(500) NULL,
  taken_by     CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NULL,
  deleted_at   DATETIME(3) NULL,
  created_at   DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  updated_at   DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3),
  PRIMARY KEY (id),
  CONSTRAINT chk_meas_fields CHECK (JSON_VALID(fields)),
  KEY idx_meas_customer (business_id, customer_id, deleted_at, created_at),
  CONSTRAINT fk_meas_business FOREIGN KEY (business_id) REFERENCES businesses(id) ON DELETE RESTRICT,
  CONSTRAINT fk_meas_customer FOREIGN KEY (customer_id) REFERENCES customers(id) ON DELETE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE work_orders (
  id                   CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  business_id          CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  outlet_id            CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NULL,
  customer_id          CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  measurement_id       CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NULL,
  order_number         VARCHAR(30) CHARACTER SET ascii NOT NULL,
  title                VARCHAR(200) NOT NULL,
  details              VARCHAR(1000) NULL,
  total_amount         DECIMAL(15,2) NOT NULL,
  due_date             DATE NULL,
  stage                VARCHAR(20) CHARACTER SET ascii NOT NULL DEFAULT 'received',
  collected_at         DATETIME(3) NULL,
  cancelled_at         DATETIME(3) NULL,
  cancel_reason        VARCHAR(300) NULL,
  client_operation_id  CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  created_by           CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NULL,
  created_at           DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  updated_at           DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3),
  PRIMARY KEY (id),
  UNIQUE KEY uq_orders_number (business_id, order_number),
  UNIQUE KEY uq_orders_operation (business_id, client_operation_id),
  KEY idx_orders_stage (business_id, stage, due_date),
  KEY idx_orders_customer (business_id, customer_id),
  CONSTRAINT fk_orders_business FOREIGN KEY (business_id) REFERENCES businesses(id) ON DELETE RESTRICT,
  CONSTRAINT fk_orders_customer FOREIGN KEY (customer_id) REFERENCES customers(id) ON DELETE RESTRICT,
  CONSTRAINT fk_orders_measurement FOREIGN KEY (measurement_id) REFERENCES measurement_sets(id) ON DELETE RESTRICT,
  CONSTRAINT fk_orders_outlet FOREIGN KEY (outlet_id) REFERENCES locations(id) ON DELETE RESTRICT,
  CONSTRAINT chk_orders_total CHECK (total_amount > 0)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE work_order_payments (
  id                   CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  business_id          CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  order_id             CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  amount               DECIMAL(15,2) NOT NULL,
  payment_method       ENUM('cash','bank_transfer','card','mobile_money','other') NOT NULL DEFAULT 'cash',
  note                 VARCHAR(300) NULL,
  client_operation_id  CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  created_by           CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NULL,
  created_at           DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  PRIMARY KEY (id),
  UNIQUE KEY uq_wop_operation (business_id, client_operation_id),
  KEY idx_wop_order (order_id, created_at),
  KEY idx_wop_business_time (business_id, created_at),
  CONSTRAINT fk_wop_business FOREIGN KEY (business_id) REFERENCES businesses(id) ON DELETE RESTRICT,
  CONSTRAINT fk_wop_order FOREIGN KEY (order_id) REFERENCES work_orders(id) ON DELETE RESTRICT,
  CONSTRAINT chk_wop_amount CHECK (amount > 0)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE work_order_events (
  id           BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  business_id  CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  order_id     CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  stage        VARCHAR(20) CHARACTER SET ascii NOT NULL,
  note         VARCHAR(300) NULL,
  created_by   CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NULL,
  created_at   DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  PRIMARY KEY (id),
  KEY idx_woe_order (order_id, id),
  CONSTRAINT fk_woe_order FOREIGN KEY (order_id) REFERENCES work_orders(id) ON DELETE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;
