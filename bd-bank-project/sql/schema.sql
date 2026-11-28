
-- PostgreSQL 14+

BEGIN;

-- 1. Заёмщик (ПДн: возраст)
CREATE TABLE borrower (
    borrower_id     BIGSERIAL PRIMARY KEY,
    customer_age    SMALLINT NOT NULL,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT chk_borrower_age CHECK (customer_age BETWEEN 18 AND 100)
);

-- 2. Контактные данные (ПДн, обезличено)
CREATE TABLE contact_info (
    contact_id              BIGSERIAL PRIMARY KEY,
    borrower_id             BIGINT NOT NULL REFERENCES borrower(borrower_id) ON DELETE CASCADE,
    name_email_similarity   NUMERIC(6,5) NOT NULL,
    email_hash              VARCHAR(64) UNIQUE,
    CONSTRAINT chk_name_email_sim CHECK (name_email_similarity BETWEEN 0 AND 1)
);
CREATE INDEX idx_contact_borrower ON contact_info(borrower_id);

-- 3. История адресов (ПДн)
CREATE TABLE address_history (
    address_id                    BIGSERIAL PRIMARY KEY,
    borrower_id                   BIGINT NOT NULL REFERENCES borrower(borrower_id) ON DELETE CASCADE,
    current_address_months_count  INTEGER NOT NULL,
    prev_address_months_count     INTEGER,
    CONSTRAINT chk_curr_addr CHECK (current_address_months_count >= -1),
    CONSTRAINT chk_prev_addr CHECK (prev_address_months_count IS NULL OR prev_address_months_count >= -1)
);
CREATE INDEX idx_addr_borrower ON address_history(borrower_id);

-- 4. Геоданные ZIP (ПДн/агрегат)
CREATE TABLE geo_zip (
    zip_id                  BIGSERIAL PRIMARY KEY,
    zip_code                VARCHAR(10) NOT NULL UNIQUE,
    applications_in_zip_4w  INTEGER NOT NULL,
    CONSTRAINT chk_zip_apps CHECK (applications_in_zip_4w > 0)
);

-- 5. Финансовый профиль (коммерческая тайна)
CREATE TABLE financial_profile (
    profile_id              BIGSERIAL PRIMARY KEY,
    borrower_id             BIGINT NOT NULL REFERENCES borrower(borrower_id) ON DELETE CASCADE,
    income_ratio            NUMERIC(5,4) NOT NULL,
    intended_balcon_amount  NUMERIC(12,4) NOT NULL,
    CONSTRAINT chk_income CHECK (income_ratio BETWEEN 0 AND 1)
);
CREATE INDEX idx_fin_borrower ON financial_profile(borrower_id);

-- 6. Заявка на кредит
CREATE TABLE loan_application (
    application_id      BIGSERIAL PRIMARY KEY,
    borrower_id         BIGINT NOT NULL REFERENCES borrower(borrower_id),
    zip_id              BIGINT REFERENCES geo_zip(zip_id),
    payment_type        CHAR(2) NOT NULL,
    days_since_request  NUMERIC(10,6) NOT NULL,
    application_dt      DATE NOT NULL DEFAULT CURRENT_DATE,
    CONSTRAINT chk_payment_type CHECK (payment_type IN ('AA','AB','AC','AD','AE')),
    CONSTRAINT chk_days_since CHECK (days_since_request BETWEEN 0 AND 78)
);
CREATE INDEX idx_app_borrower ON loan_application(borrower_id);
CREATE INDEX idx_app_dt ON loan_application(application_dt);

-- 7. Статус заявки (коммерческая тайна)
CREATE TABLE application_status (
    status_id       BIGSERIAL PRIMARY KEY,
    application_id  BIGINT NOT NULL UNIQUE REFERENCES loan_application(application_id) ON DELETE CASCADE,
    fraud_bool      BOOLEAN NOT NULL DEFAULT FALSE,
    risk_level      VARCHAR(6),
    decision        VARCHAR(8),
    CONSTRAINT chk_risk_level CHECK (risk_level IS NULL OR risk_level IN ('LOW','MEDIUM','HIGH')),
    CONSTRAINT chk_decision CHECK (decision IS NULL OR decision IN ('APPROVE','DECLINE','REVIEW'))
);

-- 8. Кредитный договор (коммерческая тайна)
CREATE TABLE loan_contract (
    contract_id     BIGSERIAL PRIMARY KEY,
    application_id  BIGINT NOT NULL UNIQUE REFERENCES loan_application(application_id),
    loan_amount     NUMERIC(15,2) NOT NULL,
    interest_rate   NUMERIC(5,2) NOT NULL,
    contract_dt     DATE NOT NULL,
    status          VARCHAR(10) NOT NULL DEFAULT 'ACTIVE',
    CONSTRAINT chk_loan_amount CHECK (loan_amount > 0),
    CONSTRAINT chk_interest CHECK (interest_rate BETWEEN 0 AND 100),
    CONSTRAINT chk_contract_status CHECK (status IN ('ACTIVE','CLOSED','OVERDUE'))
);
CREATE INDEX idx_contract_dt ON loan_contract(contract_dt);

-- 9. Обеспечение (залог)
CREATE TABLE collateral (
    collateral_id    BIGSERIAL PRIMARY KEY,
    contract_id      BIGINT NOT NULL REFERENCES loan_contract(contract_id) ON DELETE CASCADE,
    collateral_type  VARCHAR(30) NOT NULL,
    collateral_value NUMERIC(15,2) NOT NULL,
    CONSTRAINT chk_coll_value CHECK (collateral_value > 0)
);
CREATE INDEX idx_collateral_contract ON collateral(contract_id);

-- 10. Журнал аудита (служебная)
CREATE TABLE audit_log (
    log_id      BIGSERIAL PRIMARY KEY,
    table_name  VARCHAR(64) NOT NULL,
    operation   CHAR(6) NOT NULL,
    db_user     VARCHAR(64) NOT NULL DEFAULT current_user,
    changed_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    old_data    JSONB,
    new_data    JSONB
);
CREATE INDEX idx_audit_table_time ON audit_log(table_name, changed_at);
CREATE INDEX idx_audit_data_gin ON audit_log USING GIN (new_data);

COMMIT;
