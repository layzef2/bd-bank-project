-- Q1. ТОП-5 заёмщиков по объёму чистой прибыли за последний год
--     (CTE + JOIN). Дополнительно — общая сумма непогашенных кредитов.
-- Цель: выделить самых доходных клиентов и оценить их текущую нагрузку
--       для кросс-продаж и пересмотра лимитов.
WITH income_per_borrower AS (
    SELECT la.borrower_id,
           SUM(lc.loan_amount * lc.interest_rate / 100.0) AS interest_income
    FROM   loan_application la
    JOIN   loan_contract    lc ON lc.application_id = la.application_id
    WHERE  lc.contract_dt >= (CURRENT_DATE - INTERVAL '1 year')
      AND  lc.status IN ('ACTIVE','CLOSED')
    GROUP BY la.borrower_id
),
outstanding_per_borrower AS (
    SELECT la.borrower_id,
           SUM(lc.loan_amount) AS outstanding_loans
    FROM   loan_application la
    JOIN   loan_contract    lc ON lc.application_id = la.application_id
    WHERE  lc.status = 'ACTIVE'
    GROUP BY la.borrower_id
)
SELECT b.borrower_id,
       i.interest_income                AS net_profit_last_year,
       COALESCE(o.outstanding_loans, 0) AS outstanding_loans
FROM   income_per_borrower i
JOIN   borrower              b ON b.borrower_id = i.borrower_id
LEFT JOIN outstanding_per_borrower o ON o.borrower_id = i.borrower_id
ORDER BY i.interest_income DESC
LIMIT 5;

-- Q2. Договоры, где залог < 80% от суммы кредита
--     (оконные функции + подзапрос/агрегация).
-- Цель: выявить недостаточно обеспеченные активные договоры и
--       приоритизировать работу с залогом.
WITH collateral_agg AS (
    SELECT c.contract_id,
           SUM(c.collateral_value) AS total_collateral
    FROM   collateral c
    GROUP BY c.contract_id
),
contract_view AS (
    SELECT lc.contract_id,
           la.borrower_id,
           lc.loan_amount,
           COALESCE(ca.total_collateral, 0) AS total_collateral,
           COALESCE(ca.total_collateral, 0) / lc.loan_amount AS coverage_ratio,
           RANK() OVER (
               ORDER BY COALESCE(ca.total_collateral,0)/lc.loan_amount
           ) AS coverage_rank
    FROM   loan_contract lc
    JOIN   loan_application la ON la.application_id = lc.application_id
    LEFT JOIN collateral_agg ca ON ca.contract_id = lc.contract_id
    WHERE  lc.status = 'ACTIVE'
)
SELECT contract_id, borrower_id, loan_amount, total_collateral,
       ROUND(coverage_ratio, 4) AS coverage_ratio, coverage_rank
FROM   contract_view
WHERE  coverage_ratio < 0.80
ORDER BY coverage_ratio;

-- Q3. Распределение решений и средний доход по типу платежа
--     (JOIN + GROUP BY).
-- Цель: понять, какие способы платежа корректнее скорить: где выше доля
--       отказов и фрода — там ужесточить правила/лимиты.
SELECT la.payment_type,
       ast.decision,
       COUNT(*)                                 AS applications,
       ROUND(AVG(fp.income_ratio)::numeric, 4)  AS avg_income_ratio,
       ROUND(100.0 * SUM(CASE WHEN ast.fraud_bool THEN 1 ELSE 0 END)
             / COUNT(*), 2)                     AS fraud_rate_pct
FROM   loan_application   la
JOIN   application_status ast ON ast.application_id = la.application_id
JOIN   financial_profile  fp  ON fp.borrower_id     = la.borrower_id
GROUP BY la.payment_type, ast.decision
ORDER BY la.payment_type, ast.decision;

-- Q4. Возрастные бакеты × уровень риска × средний доход
--     (CTE + JOIN + GROUP BY; обезличенный возраст — соответствует
--      матрице доступа: аналитик не видит точный возраст).
-- Цель: сегментация портфеля по возрасту и риску для продуктовой линейки.
WITH age_bucket AS (
    SELECT borrower_id,
           CASE
             WHEN customer_age BETWEEN 18 AND 25 THEN '18-25'
             WHEN customer_age BETWEEN 26 AND 35 THEN '26-35'
             WHEN customer_age BETWEEN 36 AND 45 THEN '36-45'
             WHEN customer_age BETWEEN 46 AND 55 THEN '46-55'
             ELSE '56+'
           END AS age_bucket
    FROM   borrower
)
SELECT ab.age_bucket,
       ast.risk_level,
       COUNT(*)                                          AS cnt,
       ROUND(AVG(fp.income_ratio)::numeric, 4)           AS avg_income_ratio,
       ROUND(AVG(fp.intended_balcon_amount)::numeric, 2) AS avg_intended_amount
FROM   age_bucket ab
JOIN   loan_application   la  ON la.borrower_id     = ab.borrower_id
JOIN   application_status ast ON ast.application_id = la.application_id
JOIN   financial_profile  fp  ON fp.borrower_id     = ab.borrower_id
GROUP BY ab.age_bucket, ast.risk_level
ORDER BY ab.age_bucket, ast.risk_level;

-- Q5. Заёмщики с высоким риском в ZIP-зонах с активностью выше средней
--     (подзапрос + JOIN).
-- Цель: локализовать зоны всплеска плохих заявок (гео-фрод,
--       скоординированные атаки).
SELECT b.borrower_id,
       g.applications_in_zip_4w,
       ast.risk_level,
       ast.decision,
       la.application_dt
FROM   loan_application   la
JOIN   borrower           b   ON b.borrower_id   = la.borrower_id
JOIN   geo_zip            g   ON g.zip_id        = la.zip_id
JOIN   application_status ast ON ast.application_id = la.application_id
WHERE  ast.risk_level = 'HIGH'
  AND  g.applications_in_zip_4w > (
         SELECT AVG(applications_in_zip_4w) FROM geo_zip
       )
ORDER BY g.applications_in_zip_4w DESC, la.application_dt DESC;

-- Q6. Динамика одобрений по месяцам (оконная функция LAG).
-- Цель: мониторинг approve rate и его тренда — раннее выявление
--       ужесточения/смягчения скоринга.
SELECT date_trunc('month', la.application_dt)::date AS month,
       COUNT(*)                                          AS total,
       SUM(CASE WHEN ast.decision = 'APPROVE' THEN 1 ELSE 0 END) AS approved,
       ROUND(100.0 * SUM(CASE WHEN ast.decision = 'APPROVE' THEN 1 ELSE 0 END)
             / COUNT(*), 2)                              AS approve_rate_pct,
       LAG(ROUND(100.0 * SUM(CASE WHEN ast.decision='APPROVE' THEN 1 ELSE 0 END)
                 / COUNT(*), 2))
           OVER (ORDER BY date_trunc('month', la.application_dt)) AS prev_rate
FROM   loan_application   la
JOIN   application_status ast ON ast.application_id = la.application_id
GROUP BY date_trunc('month', la.application_dt)
ORDER BY month;

-- Q7. ТОП-10 ZIP-агрегатов по среднему доходу и fraud-rate
--     (JOIN + GROUP BY + HAVING). HAVING COUNT(*) >= 10 обеспечивает
--     k-анонимность и соответствует матрице доступа (только агрегаты).
-- Цель: гео-риск-карта.
SELECT g.zip_code,
       g.applications_in_zip_4w,
       COUNT(*)                                          AS apps,
       ROUND(AVG(fp.income_ratio)::numeric, 4)           AS avg_income_ratio,
       ROUND(100.0 * SUM(CASE WHEN ast.fraud_bool THEN 1 ELSE 0 END)
             / COUNT(*), 2)                              AS fraud_rate_pct
FROM   loan_application   la
JOIN   geo_zip            g   ON g.zip_id        = la.zip_id
JOIN   application_status ast ON ast.application_id = la.application_id
JOIN   financial_profile  fp  ON fp.borrower_id     = la.borrower_id
GROUP BY g.zip_code, g.applications_in_zip_4w
HAVING COUNT(*) >= 10
ORDER BY fraud_rate_pct DESC
LIMIT 10;

-- Q8. Витрина данных - MATERIALIZED VIEW mv_risk_portfolio.
--     Объединяет заёмщика (в обезличенном виде), финансовые показатели,
--     кредитную нагрузку и уровень риска. Используется аналитиком
--     и для выгрузки в CSV.
CREATE MATERIALIZED VIEW mv_risk_portfolio AS
WITH age_bucket AS (
    SELECT borrower_id,
           CASE
             WHEN customer_age BETWEEN 18 AND 25 THEN '18-25'
             WHEN customer_age BETWEEN 26 AND 35 THEN '26-35'
             WHEN customer_age BETWEEN 36 AND 45 THEN '36-45'
             WHEN customer_age BETWEEN 46 AND 55 THEN '46-55'
             ELSE '56+'
           END AS age_bucket
    FROM   borrower
),
loan_agg AS (
    SELECT la.borrower_id,
           COUNT(*)                                 AS contracts_cnt,
           SUM(lc.loan_amount)                      AS total_loan_amount,
           ROUND(AVG(lc.interest_rate)::numeric, 2) AS avg_rate
    FROM   loan_application la
    JOIN   loan_contract    lc ON lc.application_id = la.application_id
    GROUP BY la.borrower_id
),
collateral_agg AS (
    SELECT la.borrower_id,
           SUM(c.collateral_value) AS total_collateral
    FROM   loan_application la
    JOIN   loan_contract    lc ON lc.application_id = la.application_id
    JOIN   collateral       c  ON c.contract_id     = lc.contract_id
    GROUP BY la.borrower_id
),
status_agg AS (
    SELECT la.borrower_id,
           MAX(ast.risk_level)     AS max_risk_level,
           BOOL_OR(ast.fraud_bool) AS has_fraud_flag
    FROM   loan_application   la
    JOIN   application_status ast ON ast.application_id = la.application_id
    GROUP BY la.borrower_id
)
SELECT b.borrower_id,
       ab.age_bucket,
       COALESCE(f.income_ratio, 0)      AS income_ratio,
       COALESCE(l.contracts_cnt, 0)     AS contracts_cnt,
       COALESCE(l.total_loan_amount, 0) AS total_loan_amount,
       COALESCE(l.avg_rate, 0)          AS avg_rate,
       COALESCE(c.total_collateral, 0)  AS total_collateral,
       CASE
         WHEN COALESCE(l.total_loan_amount, 0) = 0 THEN 0
         ELSE ROUND(COALESCE(c.total_collateral, 0)
                    / l.total_loan_amount, 4)
       END                              AS coverage_ratio,
       s.max_risk_level,
       COALESCE(s.has_fraud_flag, FALSE) AS has_fraud_flag
FROM   borrower           b
JOIN   age_bucket         ab ON ab.borrower_id = b.borrower_id
LEFT JOIN financial_profile f ON f.borrower_id  = b.borrower_id
LEFT JOIN loan_agg          l ON l.borrower_id  = b.borrower_id
LEFT JOIN collateral_agg    c ON c.borrower_id  = b.borrower_id
LEFT JOIN status_agg        s ON s.borrower_id  = b.borrower_id
WITH DATA;

-- Уникальный индекс обязателен для REFRESH ... CONCURRENTLY
CREATE UNIQUE INDEX ux_mv_risk_portfolio_borrower
    ON mv_risk_portfolio (borrower_id);

-- Индекс под типовой срез аналитика: риск + фрод
CREATE INDEX ix_mv_risk_portfolio_risk
    ON mv_risk_portfolio (max_risk_level, has_fraud_flag);

-- Регламентное обновление витрины (cron / pg_cron):
REFRESH MATERIALIZED VIEW CONCURRENTLY mv_risk_portfolio;