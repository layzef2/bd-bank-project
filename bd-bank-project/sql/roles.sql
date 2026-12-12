SET search_path = baf, public;

-- Отзыв прав по умолчанию и доступ к схеме baf
REVOKE ALL ON SCHEMA baf FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA baf FROM PUBLIC;

GRANT USAGE ON SCHEMA baf TO
    account_operator, fraud_analyst, risk_committee, data_scientist, service_etl, db_admin;

-- account_operator (возраст — через v_applicant_anon, без customer_age и DELETE)
GRANT SELECT (applicant_id, created_at) ON applicant TO account_operator;
GRANT INSERT, UPDATE ON applicant TO account_operator;
GRANT SELECT ON v_applicant_anon, geo_zip TO account_operator;
GRANT SELECT, INSERT, UPDATE ON contact_info, address_history, account_application TO account_operator;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA baf TO account_operator;

-- fraud_analyst
GRANT SELECT ON
    geo_zip, contact_info, address_history, financial_profile,
    account_application, verification_status, account, transaction, v_applicant_fraud
TO fraud_analyst;
GRANT UPDATE (fraud_bool) ON verification_status TO fraud_analyst;
GRANT EXECUTE ON FUNCTION calculate_applicant_risk(BIGINT) TO fraud_analyst;

-- risk_committee
GRANT SELECT ON
    financial_profile, verification_status, account, v_applicant_anon, mv_fraud_portfolio
TO risk_committee;
GRANT EXECUTE ON FUNCTION calculate_applicant_risk(BIGINT) TO risk_committee;

-- data_scientist
GRANT SELECT ON v_applicant_anon, v_geo_aggregate, mv_fraud_portfolio, account_application
TO data_scientist;

-- service_etl
GRANT INSERT, UPDATE ON
    applicant, contact_info, address_history, geo_zip, financial_profile,
    account_application, verification_status, account, transaction
TO service_etl;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA baf TO service_etl;

-- db_admin (полный доступ к таблицам, но audit_log только на чтение)
GRANT ALL ON
    applicant, contact_info, address_history, geo_zip, financial_profile,
    account_application, verification_status, account, transaction,
    v_applicant_anon, v_geo_aggregate, v_applicant_fraud, mv_fraud_portfolio
TO db_admin;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA baf TO db_admin;
GRANT SELECT ON audit_log TO db_admin;
