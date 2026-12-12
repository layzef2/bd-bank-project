CREATE ROLE account_operator  NOLOGIN;
CREATE ROLE fraud_analyst     NOLOGIN;
CREATE ROLE risk_committee    NOLOGIN;
CREATE ROLE data_scientist    NOLOGIN;
CREATE ROLE service_etl       NOLOGIN;
CREATE ROLE db_admin          NOLOGIN;

GRANT USAGE ON SCHEMA public TO account_operator, fraud_analyst,
      risk_committee, data_scientist, service_etl;

-- account_operator
GRANT SELECT (applicant_id, age_bucket) ON applicant        TO account_operator;
GRANT INSERT, UPDATE ON applicant                           TO account_operator;
GRANT SELECT, INSERT, UPDATE ON contact_info, address_history TO account_operator;
GRANT SELECT, INSERT, UPDATE ON account_application         TO account_operator;

-- fraud_analyst
GRANT SELECT ON geo_zip, contact_info, financial_profile,
                verification_status, account, transaction  TO fraud_analyst;
GRANT SELECT ON v_applicant_fraud                           TO fraud_analyst;
GRANT UPDATE (fraud_bool) ON verification_status            TO fraud_analyst;

-- risk_committee
GRANT SELECT ON financial_profile, verification_status, account,
                v_applicant_anon                            TO risk_committee;
GRANT SELECT ON mv_fraud_portfolio                          TO risk_committee;

-- data_scientist: только VIEW/матвью
GRANT SELECT ON v_applicant_anon, v_geo_aggregate           TO data_scientist;
GRANT SELECT ON mv_fraud_portfolio                          TO data_scientist;

-- service_etl
GRANT INSERT, UPDATE ON applicant, contact_info, address_history,
      financial_profile, account_application, verification_status,
      account, transaction                                  TO service_etl;

-- db_admin
GRANT ALL ON ALL TABLES IN SCHEMA public TO db_admin;

-- отзыв публичных прав
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;