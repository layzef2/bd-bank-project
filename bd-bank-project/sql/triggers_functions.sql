-- 1. Функция расчёта уровня риска заёмщика
CREATE OR REPLACE FUNCTION calculate_borrower_risk(p_borrower_id BIGINT)
RETURNS VARCHAR(6) AS $$
DECLARE
    v_income_ratio  NUMERIC(5,4);
    v_annual_income NUMERIC(15,2);
    v_total_debt    NUMERIC(15,2);
    v_debt_ratio    NUMERIC(10,4);
BEGIN
    -- Актуальный доход заёмщика
    SELECT income_ratio INTO v_income_ratio
    FROM financial_profile
    WHERE borrower_id = p_borrower_id
    ORDER BY profile_id DESC
    LIMIT 1;

    IF v_income_ratio IS NULL OR v_income_ratio = 0 THEN
        RETURN 'HIGH';
    END IF;

    -- Перевод доли дохода (0..1) в годовой доход (условно до 2 млн руб.)
    v_annual_income := v_income_ratio * 2000000;

    -- Сумма активных и просроченных кредитов
    SELECT COALESCE(SUM(lc.loan_amount), 0) INTO v_total_debt
    FROM loan_contract lc
    JOIN loan_application la ON la.application_id = lc.application_id
    WHERE la.borrower_id = p_borrower_id
      AND lc.status IN ('ACTIVE', 'OVERDUE');

    v_debt_ratio := v_total_debt / v_annual_income;

    IF v_debt_ratio > 0.50 THEN
        RETURN 'HIGH';
    ELSIF v_debt_ratio > 0.25 THEN
        RETURN 'MEDIUM';
    ELSE
        RETURN 'LOW';
    END IF;
END;
$$ LANGUAGE plpgsql;

-- 2. Триггер проверки лимита кредита (<= 50% от годового дохода)
CREATE OR REPLACE FUNCTION check_loan_amount_limit()
RETURNS TRIGGER AS $$
DECLARE
    v_borrower_id  BIGINT;
    v_income_ratio NUMERIC(5,4);
    v_max_loan     NUMERIC(15,2);
BEGIN
    SELECT borrower_id INTO v_borrower_id
    FROM loan_application
    WHERE application_id = NEW.application_id;

    SELECT income_ratio INTO v_income_ratio
    FROM financial_profile
    WHERE borrower_id = v_borrower_id
    ORDER BY profile_id DESC
    LIMIT 1;

    IF v_income_ratio IS NULL OR v_income_ratio = 0 THEN
        RAISE EXCEPTION 'Нет данных о доходе заёмщика (ID=%)', v_borrower_id;
    END IF;

    v_max_loan := (v_income_ratio * 2000000) * 0.50;

    IF NEW.loan_amount > v_max_loan THEN
        RAISE EXCEPTION 'Сумма кредита (%) превышает 50%% дохода (лимит: %)',
            NEW.loan_amount, v_max_loan;
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_check_loan_amount_limit ON loan_contract;
CREATE TRIGGER trg_check_loan_amount_limit
BEFORE INSERT OR UPDATE ON loan_contract
FOR EACH ROW EXECUTE FUNCTION check_loan_amount_limit();

-- 3. Универсальный триггер аудита (ПДн и коммерческая тайна)
CREATE OR REPLACE FUNCTION log_audit_changes()
RETURNS TRIGGER AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        INSERT INTO audit_log (table_name, operation, db_user, changed_at, old_data, new_data)
        VALUES (TG_TABLE_NAME, TG_OP, current_user, now(), NULL, to_jsonb(NEW));
        RETURN NEW;
    ELSIF TG_OP = 'UPDATE' THEN
        INSERT INTO audit_log (table_name, operation, db_user, changed_at, old_data, new_data)
        VALUES (TG_TABLE_NAME, TG_OP, current_user, now(), to_jsonb(OLD), to_jsonb(NEW));
        RETURN NEW;
    ELSIF TG_OP = 'DELETE' THEN
        INSERT INTO audit_log (table_name, operation, db_user, changed_at, old_data, new_data)
        VALUES (TG_TABLE_NAME, TG_OP, current_user, now(), to_jsonb(OLD), NULL);
        RETURN OLD;
    END IF;
    RETURN NULL;
END;
$$ LANGUAGE plpgsql;

-- Подключение аудита к таблицам с ПДн
DROP TRIGGER IF EXISTS trg_audit_borrower ON borrower;
CREATE TRIGGER trg_audit_borrower
AFTER INSERT OR UPDATE OR DELETE ON borrower
FOR EACH ROW EXECUTE FUNCTION log_audit_changes();

DROP TRIGGER IF EXISTS trg_audit_contact_info ON contact_info;
CREATE TRIGGER trg_audit_contact_info
AFTER INSERT OR UPDATE OR DELETE ON contact_info
FOR EACH ROW EXECUTE FUNCTION log_audit_changes();

DROP TRIGGER IF EXISTS trg_audit_address_history ON address_history;
CREATE TRIGGER trg_audit_address_history
AFTER INSERT OR UPDATE OR DELETE ON address_history
FOR EACH ROW EXECUTE FUNCTION log_audit_changes();

DROP TRIGGER IF EXISTS trg_audit_geo_zip ON geo_zip;
CREATE TRIGGER trg_audit_geo_zip
AFTER INSERT OR UPDATE OR DELETE ON geo_zip
FOR EACH ROW EXECUTE FUNCTION log_audit_changes();

-- Подключение аудита к таблицам с коммерческой тайной
DROP TRIGGER IF EXISTS trg_audit_financial_profile ON financial_profile;
CREATE TRIGGER trg_audit_financial_profile
AFTER INSERT OR UPDATE OR DELETE ON financial_profile
FOR EACH ROW EXECUTE FUNCTION log_audit_changes();

DROP TRIGGER IF EXISTS trg_audit_application_status ON application_status;
CREATE TRIGGER trg_audit_application_status
AFTER INSERT OR UPDATE OR DELETE ON application_status
FOR EACH ROW EXECUTE FUNCTION log_audit_changes();

DROP TRIGGER IF EXISTS trg_audit_loan_contract ON loan_contract;
CREATE TRIGGER trg_audit_loan_contract
AFTER INSERT OR UPDATE OR DELETE ON loan_contract
FOR EACH ROW EXECUTE FUNCTION log_audit_changes();

DROP TRIGGER IF EXISTS trg_audit_collateral ON collateral;
CREATE TRIGGER trg_audit_collateral
AFTER INSERT OR UPDATE OR DELETE ON collateral
FOR EACH ROW EXECUTE FUNCTION log_audit_changes();