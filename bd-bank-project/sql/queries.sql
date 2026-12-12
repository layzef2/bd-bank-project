-- Q1
WITH txn_per_applicant AS (
    SELECT aa.applicant_id,
           SUM(t.amount) AS total_txn_amount
    FROM   account_application aa
    JOIN   account             a ON a.application_id = aa.application_id
    JOIN   transaction         t ON t.account_id     = a.account_id
    WHERE  t.occurred_at >= (CURRENT_DATE - INTERVAL '1 year')
    GROUP BY aa.applicant_id
),
balance_per_applicant AS (
    SELECT aa.applicant_id,
           SUM(a.balance) AS total_balance
    FROM   account_application aa
    JOIN   account             a ON a.application_id = aa.application_id
    WHERE  a.status = 'ACTIVE'
    GROUP BY aa.applicant_id
)
SELECT ap.applicant_id,
       t.total_txn_amount,
       COALESCE(b.total_balance, 0) AS total_balance
FROM   txn_per_applicant t
JOIN   applicant         ap ON ap.applicant_id = t.applicant_id
LEFT JOIN balance_per_applicant b ON b.applicant_id = t.applicant_id
ORDER BY t.total_txn_amount DESC
LIMIT 5;

-- Q2
WITH account_view AS (
    SELECT a.account_id,
           aa.applicant_id,
           a.balance,
           a.status,
           AVG(a.balance) OVER () AS avg_balance_all,
           RANK() OVER (ORDER BY a.balance) AS balance_rank
    FROM   account a
    JOIN   account_application aa ON aa.application_id = a.application_id
    WHERE  a.status = 'ACTIVE'
)
SELECT account_id, applicant_id, balance,
       ROUND(avg_balance_all::numeric, 2) AS avg_balance_all,
       ROUND((balance / avg_balance_all)::numeric, 4) AS ratio_to_avg,
       balance_rank
FROM   account_view
WHERE  balance < 0.80 * avg_balance_all
ORDER BY ratio_to_avg;

-- Q3
SELECT aa.payment_type,
       vs.decision,
       COUNT(*)                                 AS applications,
       ROUND(AVG(fp.income_quantile)::numeric, 4) AS avg_income_quantile,
       ROUND(100.0 * SUM(CASE WHEN vs.fraud_bool THEN 1 ELSE 0 END)
             / COUNT(*), 2)                     AS fraud_rate_pct
FROM   account_application aa
JOIN   verification_status vs ON vs.application_id = aa.application_id
JOIN   financial_profile   fp ON fp.applicant_id   = aa.applicant_id
GROUP BY aa.payment_type, vs.decision
ORDER BY aa.payment_type, vs.decision;

-- Q4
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
)
SELECT ab.age_bucket,
       vs.risk_level,
       COUNT(*)                                          AS cnt,
       ROUND(AVG(fp.income_quantile)::numeric, 4)        AS avg_income_quantile,
       ROUND(AVG(fp.intended_balcon_amount)::numeric, 2) AS avg_intended_amount
FROM   age_bucket ab
JOIN   account_application  aa ON aa.applicant_id   = ab.applicant_id
JOIN   verification_status  vs ON vs.application_id = aa.application_id
JOIN   financial_profile    fp ON fp.applicant_id   = ab.applicant_id
GROUP BY ab.age_bucket, vs.risk_level
ORDER BY ab.age_bucket, vs.risk_level;

-- Q5
SELECT ap.applicant_id,
       g.applications_in_zip_4w,
       vs.risk_level,
       vs.decision,
       aa.application_dt
FROM   account_application aa
JOIN   applicant           ap ON ap.applicant_id   = aa.applicant_id
JOIN   geo_zip             g  ON g.zip_id          = aa.zip_id
JOIN   verification_status vs ON vs.application_id = aa.application_id
WHERE  vs.risk_level = 'HIGH'
  AND  g.applications_in_zip_4w > (
         SELECT AVG(applications_in_zip_4w) FROM geo_zip
       )
ORDER BY g.applications_in_zip_4w DESC, aa.application_dt DESC;

-- Q6
SELECT date_trunc('month', aa.application_dt)::date AS month,
       COUNT(*)                                          AS total,
       SUM(CASE WHEN vs.decision = 'APPROVE' THEN 1 ELSE 0 END) AS approved,
       ROUND(100.0 * SUM(CASE WHEN vs.decision = 'APPROVE' THEN 1 ELSE 0 END)
             / COUNT(*), 2)                              AS approve_rate_pct,
       LAG(ROUND(100.0 * SUM(CASE WHEN vs.decision='APPROVE' THEN 1 ELSE 0 END)
                 / COUNT(*), 2))
           OVER (ORDER BY date_trunc('month', aa.application_dt)) AS prev_rate
FROM   account_application aa
JOIN   verification_status vs ON vs.application_id = aa.application_id
GROUP BY date_trunc('month', aa.application_dt)
ORDER BY month;

-- Q7
SELECT g.zip_code,
       g.applications_in_zip_4w,
       COUNT(*)                                          AS apps,
       ROUND(AVG(fp.income_quantile)::numeric, 4)        AS avg_income_quantile,
       ROUND(100.0 * SUM(CASE WHEN vs.fraud_bool THEN 1 ELSE 0 END)
             / COUNT(*), 2)                              AS fraud_rate_pct
FROM   account_application aa
JOIN   geo_zip             g  ON g.zip_id          = aa.zip_id
JOIN   verification_status vs ON vs.application_id = aa.application_id
JOIN   financial_profile   fp ON fp.applicant_id   = aa.applicant_id
GROUP BY g.zip_code, g.applications_in_zip_4w
HAVING COUNT(*) >= 10
ORDER BY fraud_rate_pct DESC
LIMIT 10;

-- Q8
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
           COUNT(t.transaction_id)                AS txn_cnt,
           COALESCE(SUM(t.amount), 0)             AS total_txn_amount,
           COALESCE(AVG(t.amount), 0)             AS avg_txn_amount
    FROM   account a
    LEFT JOIN transaction t ON t.account_id = a.account_id
    GROUP BY a.application_id
),
status_agg AS (
    SELECT aa.applicant_id,
           MAX(vs.risk_level)     AS max_risk_level,
           BOOL_OR(vs.fraud_bool) AS has_fraud_flag,
           MAX(vs.risk_score)     AS max_risk_score
    FROM   account_application aa
    JOIN   verification_status vs ON vs.application_id = aa.application_id
    GROUP BY aa.applicant_id
)
SELECT ap.applicant_id,
       ab.age_bucket,
       COALESCE(fp.income_quantile, 0)     AS income_quantile,
       COALESCE(fp.intended_balcon_amount, 0) AS intended_balcon_amount,
       COALESCE(t.txn_cnt, 0)              AS txn_cnt,
       COALESCE(t.total_txn_amount, 0)     AS total_txn_amount,
       COALESCE(t.avg_txn_amount, 0)       AS avg_txn_amount,
       s.max_risk_level,
       s.max_risk_score,
       COALESCE(s.has_fraud_flag, FALSE)   AS has_fraud_flag
FROM   applicant           ap
JOIN   age_bucket          ab ON ab.applicant_id = ap.applicant_id
LEFT JOIN financial_profile fp ON fp.applicant_id = ap.applicant_id
LEFT JOIN txn_agg           t  ON t.application_id IN (
        SELECT application_id FROM account_application WHERE applicant_id = ap.applicant_id
     )
LEFT JOIN status_agg        s  ON s.applicant_id  = ap.applicant_id
WITH DATA;

-- Уникальный индекс обязателен для REFRESH ... CONCURRENTLY
CREATE UNIQUE INDEX ux_mv_fraud_portfolio_applicant
    ON mv_fraud_portfolio (applicant_id);

-- Индекс под типовой срез: риск + фрод
CREATE INDEX ix_mv_fraud_portfolio_risk
    ON mv_fraud_portfolio (max_risk_level, has_fraud_flag);

-- Регламентное обновление витрины (cron / pg_cron):
REFRESH MATERIALIZED VIEW CONCURRENTLY mv_fraud_portfolio;

-- Q9
WITH behavior AS (
    SELECT aa.applicant_id,
           AVG(ah.current_address_months_count)  AS avg_current_addr_months,
           AVG(ci.name_email_similarity)         AS avg_name_email_sim,
           AVG(ah.prev_address_months_count)     AS avg_prev_addr_months
    FROM   account_application aa
    JOIN   address_history     ah ON ah.applicant_id = aa.applicant_id
    JOIN   contact_info        ci ON ci.applicant_id = aa.applicant_id
    GROUP BY aa.applicant_id
)
SELECT vs.applicant_id,
       vs.max_risk_level,
       b.avg_name_email_sim,
       b.avg_current_addr_months,
       b.avg_prev_addr_months,
       CASE
         WHEN b.avg_name_email_sim < 0.30
           OR b.avg_current_addr_months < 3
           OR b.avg_prev_addr_months = -1 THEN 'HIGH'
         WHEN b.avg_name_email_sim < 0.60 THEN 'MEDIUM'
         ELSE 'LOW'
       END AS calc_risk_level
FROM   (SELECT aa.applicant_id, MAX(vs.risk_level) AS max_risk_level
        FROM account_application aa
        JOIN verification_status vs ON vs.application_id = aa.application_id
        GROUP BY aa.applicant_id) vs
JOIN   behavior b ON b.applicant_id = vs.applicant_id
ORDER BY vs.applicant_id;