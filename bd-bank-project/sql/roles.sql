-- 1. Обезличенные представления для аналитика (без точного возраста, email_hash, zip_code и fraud_bool)
CREATE OR REPLACE VIEW v_analyst_applications AS
SELECT
    la.application_id,
    CASE
        WHEN b.customer_age BETWEEN 18 AND 25 THEN '18-25'
        WHEN b.customer_age BETWEEN 26 AND 35 THEN '26-35'
        WHEN b.customer_age BETWEEN 36 AND 45 THEN '36-45'
        WHEN b.customer_age BETWEEN 46 AND 60 THEN '46-60'
        ELSE '60+'
    END AS age_group,
    ci.name_email_similarity,
    gz.applications_in_zip_4w,
    la.payment_type,
    la.days_since_request,
    la.application_dt,
    ast.risk_level,
    ast.decision
FROM loan_application la
JOIN borrower b ON b.borrower_id = la.borrower_id
LEFT JOIN contact_info ci ON ci.borrower_id = b.borrower_id
LEFT JOIN geo_zip gz ON gz.zip_id = la.zip_id
LEFT JOIN application_status ast ON ast.application_id = la.application_id;

-- Агрегированная статистика по портфелю
CREATE OR REPLACE VIEW v_analyst_portfolio AS
SELECT
    DATE_TRUNC('month', contract_dt)::DATE AS contract_month,
    status,
    COUNT(*) AS contracts_count,
    SUM(loan_amount) AS total_loan_amount,
    ROUND(AVG(interest_rate), 2) AS avg_interest_rate
FROM loan_contract
GROUP BY DATE_TRUNC('month', contract_dt)::DATE, status;

-- 2. Создание ролей и отзыв прав по умолчанию
CREATE ROLE credit_analyst WITH LOGIN PASSWORD 'analyst_pass';
CREATE ROLE credit_operator WITH LOGIN PASSWORD 'operator_pass';
CREATE ROLE loan_committee WITH LOGIN PASSWORD 'committee_pass';

REVOKE ALL ON SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;

-- 3. Права для credit_analyst (только обезличенные VIEW и открытые поля заявок)
GRANT USAGE ON SCHEMA public TO credit_analyst;
GRANT SELECT ON v_analyst_applications, v_analyst_portfolio, loan_application TO credit_analyst;

-- 4. Права для credit_operator (ввод анкет и заявок, без удаления, договоров и чтения аудита)
GRANT USAGE ON SCHEMA public TO credit_operator;
GRANT SELECT, INSERT, UPDATE ON
    borrower, contact_info, address_history, geo_zip, financial_profile, loan_application
TO credit_operator;
GRANT SELECT ON application_status TO credit_operator;
GRANT INSERT ON audit_log TO credit_operator; -- нужно для работы триггеров аудита
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO credit_operator;

-- 5. Права для loan_committee (полное чтение, решения, договоры, расчёт риска, чтение аудита; без DELETE)
GRANT USAGE ON SCHEMA public TO loan_committee;
GRANT SELECT ON
    borrower, contact_info, address_history, geo_zip, financial_profile,
    loan_application, v_analyst_applications, v_analyst_portfolio
TO loan_committee;
GRANT SELECT, INSERT, UPDATE ON application_status, loan_contract, collateral TO loan_committee;
GRANT SELECT, INSERT ON audit_log TO loan_committee;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO loan_committee;
GRANT EXECUTE ON FUNCTION calculate_borrower_risk(BIGINT) TO loan_committee;