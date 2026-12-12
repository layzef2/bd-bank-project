-- Расширения (для GIN по JSONB и pgcrypto для хэширования на стороне СУБД)
CREATE EXTENSION IF NOT EXISTS pgcrypto;
-- btree_gin позволяет строить GIN по скалярным полям вместе с jsonb
CREATE EXTENSION IF NOT EXISTS btree_gin;

-- 0. Схема
CREATE SCHEMA IF NOT EXISTS baf;
SET search_path = baf, public;

-- 1. БАЗОВЫЕ ТАБЛИЦЫ (9 бизнес-таблиц + audit_log = 10)

-- 1.1. applicant — заявитель (ПДн)
-- customer_age в датасете BAF диапазон [10..90], шаг 10 лет.
-- Возраст — квазиидентификатор, доступ аналитика — только через бакеты (VIEW).
CREATE TABLE applicant (
    applicant_id    BIGSERIAL    PRIMARY KEY,
    customer_age    SMALLINT     NOT NULL
        CONSTRAINT chk_applicant_age CHECK (customer_age BETWEEN 10 AND 90),
    created_at      TIMESTAMPTZ  NOT NULL DEFAULT now()
);
COMMENT ON TABLE  applicant IS 'Заявитель (ПДн: возраст — квазиидентификатор)';
COMMENT ON COLUMN applicant.customer_age IS 'Возраст из CSV, 10..90; для аналитика — только бакеты';

-- 1.2. contact_info — контактные данные (ПДн, email хранится хэшем)
CREATE TABLE contact_info (
    contact_id            BIGSERIAL    PRIMARY KEY,
    applicant_id          BIGINT       NOT NULL
        REFERENCES applicant(applicant_id) ON DELETE CASCADE,
    name_email_similarity NUMERIC(6,5) NOT NULL
        CONSTRAINT chk_ci_similarity CHECK (name_email_similarity BETWEEN 0 AND 1),
    email_hash            VARCHAR(64)  NOT NULL
        CONSTRAINT uq_ci_email_hash UNIQUE
);
COMMENT ON TABLE  contact_info IS 'Контактные данные; email только в виде sha256-хэша (ПДн)';
COMMENT ON COLUMN contact_info.email_hash IS 'sha256(email+salt); уникален, ПДн — обезличен';

CREATE INDEX ix_ci_applicant ON contact_info (applicant_id);

-- 1.3. address_history — история адресов (ПДн, квазиидентификаторы)
-- -1 в исходнике означает "нет данных".
CREATE TABLE address_history (
    address_id                  BIGSERIAL PRIMARY KEY,
    applicant_id                BIGINT    NOT NULL
        REFERENCES applicant(applicant_id) ON DELETE CASCADE,
    current_address_months_count INTEGER  NOT NULL
        CONSTRAINT chk_ah_current CHECK (current_address_months_count >= -1),
    prev_address_months_count    INTEGER
        CONSTRAINT chk_ah_prev    CHECK (prev_address_months_count  >= -1)
);
COMMENT ON TABLE address_history IS 'История адресов; -1 = нет данных';

CREATE INDEX ix_ah_applicant ON address_history (applicant_id);

-- 1.4. geo_zip — геоданные (ПДн-гео + агрегат активности)
[06.12.2026 17:13] Михаил: CREATE TABLE geo_zip (
    zip_id                  BIGSERIAL   PRIMARY KEY,
    zip_code                VARCHAR(10) NOT NULL
        CONSTRAINT uq_geo_zip UNIQUE,
    applications_in_zip_4w  INTEGER     NOT NULL
        CONSTRAINT chk_geo_activity CHECK (applications_in_zip_4w > 0)
);
COMMENT ON TABLE geo_zip IS 'ZIP-код (ПДн-гео) + агрегированная активность за 4 недели';
COMMENT ON COLUMN geo_zip.applications_in_zip_4w IS 'Агрегат — открытые данные при достаточной агрегации';

-- 1.5. financial_profile — финансовый профиль (коммерческая тайна)
-- income_quantile — доход в квантилях [0..1] (в датасете BAF — именно так).
CREATE TABLE financial_profile (
    profile_id              BIGSERIAL     PRIMARY KEY,
    applicant_id            BIGINT        NOT NULL
        REFERENCES applicant(applicant_id) ON DELETE CASCADE,
    income_quantile         NUMERIC(5,4)  NOT NULL
        CONSTRAINT chk_fp_income CHECK (income_quantile BETWEEN 0 AND 1),
    intended_balcon_amount  NUMERIC(12,4) NOT NULL
        CONSTRAINT chk_fp_balcon CHECK (intended_balcon_amount BETWEEN -100 AND 1000)
);
COMMENT ON TABLE financial_profile IS 'Финансовый профиль; коммерческая тайна (скоринг/антифрод)';

CREATE INDEX ix_fp_applicant ON financial_profile (applicant_id);

-- 1.6. account_application — заявка на открытие счёта (открытые данные)
-- payment_type — 5 анонимизированных типов ('AA','AB','AC','AD','AE').
-- days_since_request — диапазон [0..78] по датасету.
CREATE TABLE account_application (
    application_id      BIGSERIAL    PRIMARY KEY,
    applicant_id        BIGINT       NOT NULL
        REFERENCES applicant(applicant_id) ON DELETE CASCADE,
    zip_id              BIGINT       NOT NULL
        REFERENCES geo_zip(zip_id)         ON DELETE RESTRICT,
    payment_type        CHAR(2)      NOT NULL
        CONSTRAINT chk_aa_payment CHECK (payment_type IN ('AA','AB','AC','AD','AE')),
    days_since_request  NUMERIC(10,6) NOT NULL
        CONSTRAINT chk_aa_days CHECK (days_since_request BETWEEN 0 AND 78),
    application_dt      DATE         NOT NULL DEFAULT CURRENT_DATE
);
COMMENT ON TABLE account_application IS 'Заявка на открытие счёта; открытые данные';

-- Составной индекс под типовой запрос «свежие заявки по типу платежа»
CREATE INDEX ix_aa_payment_dt ON account_application (payment_type, application_dt DESC);
CREATE INDEX ix_aa_applicant  ON account_application (applicant_id);
CREATE INDEX ix_aa_zip        ON account_application (zip_id);

-- 1.7. verification_status — статус верификации / фрод (коммерческая тайна)
-- 1:1 к заявке — FK UNIQUE.
CREATE TABLE verification_status (
    status_id       BIGSERIAL     PRIMARY KEY,
    application_id  BIGINT        NOT NULL
        CONSTRAINT uq_vs_application UNIQUE
        REFERENCES account_application(application_id) ON DELETE CASCADE,
    fraud_bool      BOOLEAN       NOT NULL DEFAULT FALSE,
    risk_level      VARCHAR(6)
        CONSTRAINT chk_vs_risk CHECK (risk_level IN ('LOW','MEDIUM','HIGH')),
    decision        VARCHAR(8)
        CONSTRAINT chk_vs_decision CHECK (decision IN ('APPROVE','DECLINE','REVIEW')),
    risk_score      NUMERIC(4,3)
        CONSTRAINT chk_vs_score CHECK (risk_score BETWEEN 0 AND 1)
);
COMMENT ON TABLE verification_status IS 'Результат скоринга/антифрода; коммерческая тайна';

-- Частичный индекс: частый запрос «все фрод-заявки»
CREATE INDEX ix_vs_fraud_true
    ON verification_status (application_id)
    WHERE fraud_bool = TRUE;
-- Индекс для срезов «риск + фрод»
CREATE INDEX ix_vs_risk_fraud
    ON verification_status (risk_level, fraud_bool);
-- 1.8. account — открытый счёт (банковская тайна)
-- 1:1 к заявке — FK UNIQUE.
CREATE TABLE account (
    account_id      BIGSERIAL     PRIMARY KEY,
    application_id  BIGINT        NOT NULL
        CONSTRAINT uq_acc_application UNIQUE
        REFERENCES account_application(application_id) ON DELETE CASCADE,
    balance         NUMERIC(15,2) NOT NULL DEFAULT 0
        CONSTRAINT chk_acc_balance CHECK (balance >= 0),
    status          VARCHAR(8)    NOT NULL DEFAULT 'ACTIVE'
        CONSTRAINT chk_acc_status CHECK (status IN ('ACTIVE','BLOCKED','CLOSED')),
    opened_dt       DATE          NOT NULL DEFAULT CURRENT_DATE
);
COMMENT ON TABLE account IS 'Банковский счёт; коммерческая/банковская тайна';

CREATE INDEX ix_acc_status_balance ON account (status, balance);

-- 1.9. transaction — транзакция по счёту (банковская тайна)
CREATE TABLE transaction (
    transaction_id    BIGSERIAL     PRIMARY KEY,
    account_id        BIGINT        NOT NULL
        REFERENCES account(account_id) ON DELETE CASCADE,
    amount            NUMERIC(15,2) NOT NULL
        CONSTRAINT chk_txn_amount CHECK (amount > 0),
    occurred_at       TIMESTAMPTZ   NOT NULL DEFAULT now(),
    is_flagged_fraud  BOOLEAN       NOT NULL DEFAULT FALSE
);
COMMENT ON TABLE transaction IS 'Транзакции по счёту; коммерческая/банковская тайна';

-- BRIN по occurred_at — дешёвый для time-series, идеален для больших таблиц
CREATE INDEX ix_txn_occurred_brin
    ON transaction USING BRIN (occurred_at)
    WITH (pages_per_range = 32);
CREATE INDEX ix_txn_account ON transaction (account_id);
-- Частичный B-tree: частый сценарий «подозрительные транзакции»
CREATE INDEX ix_txn_flagged
    ON transaction (occurred_at)
    WHERE is_flagged_fraud = TRUE;

-- 1.10. audit_log — журнал аудита (служебная, без FK)
-- GIN по jsonb — поиск по содержимому старых/новых данных.
CREATE TABLE audit_log (
    log_id      BIGSERIAL    PRIMARY KEY,
    table_name  VARCHAR(64)  NOT NULL,
    operation   CHAR(6)      NOT NULL
        CONSTRAINT chk_al_op CHECK (operation IN ('INSERT','UPDATE','DELETE')),
    db_user     VARCHAR(64)  NOT NULL DEFAULT current_user,
    changed_at  TIMESTAMPTZ  NOT NULL DEFAULT now(),
    old_data    JSONB,
    new_data    JSONB
);
COMMENT ON TABLE audit_log IS 'Журнал аудита ПДн/коммерческой тайны; пишется триггером';

CREATE INDEX ix_al_changed_brin ON audit_log USING BRIN (changed_at) WITH (pages_per_range = 32);
CREATE INDEX ix_al_table_op     ON audit_log (table_name, operation);
CREATE INDEX ix_al_new_data_gin ON audit_log USING GIN (new_data jsonb_path_ops);
CREATE INDEX ix_al_old_data_gin ON audit_log USING GIN (old_data jsonb_path_ops);

-- 2. ПРЕДСТАВЛЕНИЯ (VIEW) — обезличивание для аналитика / DS
-- 2.1. v_applicant_anon — возрастные бакеты вместо точного возраста
CREATE OR REPLACE VIEW v_applicant_anon AS
SELECT a.applicant_id,
       CASE
         WHEN a.customer_age BETWEEN 10 AND 25 THEN '10-25'
         WHEN a.customer_age BETWEEN 26 AND 35 THEN '26-35'
         WHEN a.customer_age BETWEEN 36 AND 45 THEN '36-45'
         WHEN a.customer_age BETWEEN 46 AND 55 THEN '46-55'
         ELSE '56+'
       END AS age_bucket,
       a.created_at
FROM   applicant a;
COMMENT ON VIEW v_applicant_anon IS 'Обезличенный возраст (бакеты) — для аналитика/DS';
[06.12.2026 17:13] Михаил: -- 2.2. v_geo_aggregate — только агрегат, без zip_code
CREATE OR REPLACE VIEW v_geo_aggregate AS
SELECT g.zip_id,
       g.applications_in_zip_4w
FROM   geo_zip g;
COMMENT ON VIEW v_geo_aggregate IS 'Агрегат по ZIP без раскрытия кода — для аналитика/DS';

-- 2.3. v_applicant_fraud — срез для фрод-аналитика (age bucket + email_hash)
CREATE OR REPLACE VIEW v_applicant_fraud AS
SELECT a.applicant_id,
       CASE
         WHEN a.customer_age BETWEEN 10 AND 25 THEN '10-25'
         WHEN a.customer_age BETWEEN 26 AND 35 THEN '26-35'
         WHEN a.customer_age BETWEEN 36 AND 45 THEN '36-45'
         WHEN a.customer_age BETWEEN 46 AND 55 THEN '46-55'
         ELSE '56+'
       END                              AS age_bucket,
       ci.email_hash,
       ci.name_email_similarity,
       ah.current_address_months_count,
       ah.prev_address_months_count
FROM   applicant       a
LEFT JOIN contact_info  ci ON ci.applicant_id = a.applicant_id
LEFT JOIN address_history ah ON ah.applicant_id = a.applicant_id;
COMMENT ON VIEW v_applicant_fraud IS 'Фрод-срез с обезличенным возрастом; для fraud_analyst';

-- 3. ВИТРИНА (MATERIALIZED VIEW)
CREATE MATERIALIZED VIEW mv_fraud_portfolio AS
WITH age_bucket AS (
    SELECT applicant_id,
           CASE
             WHEN customer_age BETWEEN 10 AND 25 THEN '10-25'
             WHEN customer_age BETWEEN 26 AND 35 THEN '26-35'
             WHEN customer_age BETWEEN 36 AND 45 THEN '36-45'
             WHEN customer_age BETWEEN 46 AND 55 THEN '46-55'
             ELSE '56+'
           END AS age_bucket
    FROM   applicant
),
txn_agg AS (
    SELECT a.application_id,
           COUNT(t.transaction_id)                 AS txn_cnt,
           COALESCE(SUM(t.amount), 0)              AS total_txn_amount,
           COALESCE(AVG(t.amount), 0)              AS avg_txn_amount
    FROM   account a
    LEFT JOIN transaction t ON t.account_id = a.account_id
    GROUP BY a.application_id
),
status_agg AS (
    SELECT aa.applicant_id,
           MAX(vs.risk_level)     AS max_risk_level,
           MAX(vs.risk_score)     AS max_risk_score,
           BOOL_OR(vs.fraud_bool) AS has_fraud_flag
    FROM   account_application aa
    JOIN   verification_status vs ON vs.application_id = aa.application_id
    GROUP BY aa.applicant_id
)
SELECT ap.applicant_id,
       ab.age_bucket,
       COALESCE(fp.income_quantile, 0)          AS income_quantile,
       COALESCE(fp.intended_balcon_amount, 0)   AS intended_balcon_amount,
       COALESCE(t.txn_cnt, 0)                   AS txn_cnt,
       COALESCE(t.total_txn_amount, 0)          AS total_txn_amount,
       COALESCE(t.avg_txn_amount, 0)            AS avg_txn_amount,
       s.max_risk_level,
       s.max_risk_score,
       COALESCE(s.has_fraud_flag, FALSE)        AS has_fraud_flag
FROM   applicant            ap
JOIN   age_bucket           ab ON ab.applicant_id = ap.applicant_id
LEFT JOIN financial_profile fp ON fp.applicant_id = ap.applicant_id
LEFT JOIN txn_agg           t  ON t.application_id IN (
        SELECT application_id FROM account_application WHERE applicant_id = ap.applicant_id
     )
LEFT JOIN status_agg        s  ON s.applicant_id  = ap.applicant_id
WITH DATA;

COMMENT ON MATERIALIZED VIEW mv_fraud_portfolio IS
    'Витрина риск/фрод по заявителю; обезличено, без ПДн в явном виде';

-- Уникальный индекс - обязателен для REFRESH ... CONCURRENTLY
CREATE UNIQUE INDEX ux_mv_fraud_portfolio_applicant
    ON mv_fraud_portfolio (applicant_id);

-- Индекс под типовой срез аналитика/комитета: риск + фрод
CREATE INDEX ix_mv_fraud_portfolio_risk
    ON mv_fraud_portfolio (max_risk_level, has_fraud_flag);
-- 4. ВАЛИДАЦИЯ
-- Перечень таблиц и их счётчиков
-- SELECT relname, n_live_tup
-- FROM   pg_stat_user_tables
-- WHERE  schemaname = 'baf'
-- ORDER BY relname;
--
-- Список индексов по таблицам
-- SELECT tablename, indexname, indexdef
-- FROM   pg_indexes
-- WHERE  schemaname = 'baf'
-- ORDER BY tablename, indexname;