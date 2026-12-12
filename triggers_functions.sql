SET search_path = baf, public;

-- 1. Функция расчёта уровня риска заявителя
CREATE OR REPLACE FUNCTION calculate_applicant_risk(p_applicant_id BIGINT)
RETURNS VARCHAR(6)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = baf, public
AS $$
DECLARE
    v_income_quantile NUMERIC(5,4);
    v_annual_income   NUMERIC(15,2);
    v_total_txns      NUMERIC(15,2);
    v_ratio           NUMERIC(10,4);
BEGIN
    -- Актуальный квантиль дохода заявителя
    SELECT income_quantile INTO v_income_quantile
    FROM financial_profile
    WHERE applicant_id = p_applicant_id
    ORDER BY profile_id DESC
    LIMIT 1;

    IF v_income_quantile IS NULL OR v_income_quantile = 0 THEN
        RETURN 'HIGH';
    END IF;

    -- Перевод квантиля (0..1) в условный годовой доход (до 2 млн руб.)
    v_annual_income := v_income_quantile * 2000000;

    -- Сумма транзакций по активным счетам заявителя
    SELECT COALESCE(SUM(t.amount), 0) INTO v_total_txns
    FROM transaction t
    JOIN account a ON a.account_id = t.account_id
    JOIN account_application aa ON aa.application_id = a.application_id
    WHERE aa.applicant_id = p_applicant_id
      AND a.status = 'ACTIVE';

    v_ratio := v_total_txns / v_annual_income;

    IF v_ratio > 0.50 THEN
        RETURN 'HIGH';
    ELSIF v_ratio > 0.25 THEN
        RETURN 'MEDIUM';
    ELSE
        RETURN 'LOW';
    END IF;
END;
$$;

-- 2. Триггер проверки лимита транзакции (<= 50% от годового дохода)
CREATE OR REPLACE FUNCTION check_transaction_limit()
RETURNS TRIGGER AS $$
DECLARE
    v_applicant_id    BIGINT;
    v_income_quantile NUMERIC(5,4);
    v_max_amount      NUMERIC(15,2);
BEGIN
    SELECT aa.applicant_id INTO v_applicant_id
    FROM account a
    JOIN account_application aa ON aa.application_id = a.application_id
    WHERE a.account_id = NEW.account_id;

    SELECT income_quantile INTO v_income_quantile
    FROM financial_profile
    WHERE applicant_id = v_applicant_id
    ORDER BY profile_id DESC
    LIMIT 1;

    IF v_income_quantile IS NULL OR v_income_quantile = 0 THEN
        RAISE EXCEPTION 'Нет данных о доходе заявителя (ID=%)', v_applicant_id;
    END IF;

    v_max_amount := (v_income_quantile * 2000000) * 0.50;

    IF NEW.amount > v_max_amount THEN
        RAISE EXCEPTION 'Сумма транзакции (%) превышает 50%% дохода (лимит: %)',
            NEW.amount, v_max_amount;
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_check_transaction_limit ON transaction;
CREATE TRIGGER trg_check_transaction_limit
BEFORE INSERT OR UPDATE ON transaction
FOR EACH ROW EXECUTE FUNCTION check_transaction_limit();

-- 3. Универсальный триггер аудита (SECURITY DEFINER: пишет в audit_log без выдачи прав ролям)
CREATE OR REPLACE FUNCTION log_audit_changes()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = baf, public
AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        INSERT INTO audit_log (table_name, operation, db_user, changed_at, old_data, new_data)
        VALUES (TG_TABLE_NAME, TG_OP, session_user, now(), NULL, to_jsonb(NEW));
        RETURN NEW;
    ELSIF TG_OP = 'UPDATE' THEN
        INSERT INTO audit_log (table_name, operation, db_user, changed_at, old_data, new_data)
        VALUES (TG_TABLE_NAME, TG_OP, session_user, now(), to_jsonb(OLD), to_jsonb(NEW));
        RETURN NEW;
    ELSIF TG_OP = 'DELETE' THEN
        INSERT INTO audit_log (table_name, operation, db_user, changed_at, old_data, new_data)
        VALUES (TG_TABLE_NAME, TG_OP, session_user, now(), to_jsonb(OLD), NULL);
        RETURN OLD;
    END IF;
    RETURN NULL;
END;
$$;

-- Аудит таблиц с ПДн
DROP TRIGGER IF EXISTS trg_audit_applicant ON applicant;
CREATE TRIGGER trg_audit_applicant
AFTER INSERT OR UPDATE OR DELETE ON applicant
FOR EACH ROW EXECUTE FUNCTION log_audit_changes();

DROP TRIGGER IF EXISTS trg_audit_contact_info ON contact_info;
CREATE TRIGGER trg_audit_contact_info
AFTER INSERT OR UPDATE OR DELETE ON contact_info
FOR EACH ROW EXECUTE FUNCTION log_audit_changes();

DROP TRIGGER IF EXISTS trg_audit_address_history ON address_history;
CREATE TRIGGER trg_audit_address_history
AFTER INSERT OR UPDATE OR DELETE ON address_history
FOR EACH ROW EXECUTE FUNCTION log_audit_changes();

-- Аудит таблиц с коммерческой и банковской тайной
DROP TRIGGER IF EXISTS trg_audit_financial_profile ON financial_profile;
CREATE TRIGGER trg_audit_financial_profile
AFTER INSERT OR UPDATE OR DELETE ON financial_profile
FOR EACH ROW EXECUTE FUNCTION log_audit_changes();

DROP TRIGGER IF EXISTS trg_audit_verification_status ON verification_status;
CREATE TRIGGER trg_audit_verification_status
AFTER INSERT OR UPDATE OR DELETE ON verification_status
FOR EACH ROW EXECUTE FUNCTION log_audit_changes();

DROP TRIGGER IF EXISTS trg_audit_account ON account;
CREATE TRIGGER trg_audit_account
AFTER INSERT OR UPDATE OR DELETE ON account
FOR EACH ROW EXECUTE FUNCTION log_audit_changes();

DROP TRIGGER IF EXISTS trg_audit_transaction ON transaction;
CREATE TRIGGER trg_audit_transaction
AFTER INSERT OR UPDATE OR DELETE ON transaction
FOR EACH ROW EXECUTE FUNCTION log_audit_changes();