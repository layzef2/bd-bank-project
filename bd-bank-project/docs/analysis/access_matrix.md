# Матрица доступа и требования к защите данных

## 1. Роли пользователей

| Роль (PostgreSQL) | Назначение | Функции |
|---|---|---|
| `credit_operator` | Кредитный оператор | Ввод/сопровождение заявок, контактных данных, адресной истории. Не видит скоринговых решений и сумм договоров. |
| `credit_analyst` | Кредитный аналитик | Анализ портфеля только по обезличенным данным: возрастные бакеты, агрегаты по ZIP, доходные коэффициенты. Работает только через VIEW / MATERIALIZED VIEW. |
| `loan_committee` | Кредитный комитет | Принятие решений по крупным/спорным заявкам. Видит полные суммы договоров, залог, риск-уровень, но не видит ПДн заёмщика в явном виде. |
| `fraud_analyst` | Служба безопасности / фрод-аналитик | Работа с `fraud_bool`, `risk_level`, `decision`; доступ к обезличенным ПДн для антифрод-аналитики. |
| `db_admin` | Администратор БД | Полный DDL/DCL-доступ, обслуживание, бэкапы. Не участвует в бизнес-процессах. |
| `service_etl` | Сервисная учётная запись ETL | Batch-загрузка, чтение/запись служебных таблиц. Не имеет прав на витрины комитета. |

> Требование «минимум 3 роли» перекрыто (6 ролей).

## 2. Матрица доступа

Обозначения: - = запрещено, 0 - только через VIEW / маскирование / агрегат.

| Сущность | Категория данных | Роль | Разрешённые операции | Запрещённые операции | Основание ограничения |
|---|---|---|---|---|---|
| `borrower` | ПДн | credit_operator | SELECT (borrower_id, customer_age), INSERT, UPDATE (customer_age) | DELETE; SELECT прочих полей | 152-ФЗ ст.5 (минимизация), ст.9 (согласие субъекта) |
| `borrower` | ПДн | credit_analyst | 0 SELECT через `v_borrower_age_bucket` | SELECT напрямую; INSERT/UPDATE/DELETE | 152-ФЗ ст.5, внутреннее правило «только обезличенные данные» |
| `borrower` | ПДн | loan_committee | 0 SELECT через `v_borrower_age_bucket` | Прямой SELECT; любые DML | 152-ФЗ ст.5 |
| `borrower` | ПДн | fraud_analyst | 0 SELECT через `v_borrower_fraud` (age bucket + email_hash) | Прямой SELECT; DML | 152-ФЗ ст.5 |
| `contact_info` | ПДн (хэш email) | credit_operator | SELECT (email_hash, name_email_similarity), INSERT, UPDATE | SELECT полного email (не хранится); DELETE | 152-ФЗ ст.5, ст.19 |
| `contact_info` | ПДн (хэш email) | credit_analyst | - | Любые | Минимизация: аналитику не нужен даже хэш |
| `contact_info` | ПДн (хэш email) | fraud_analyst | SELECT (email_hash, name_email_similarity) | DML | Антифрод-правило |
| `address_history` | ПДн | credit_operator | SELECT, INSERT, UPDATE | DELETE | 152-ФЗ |
| `address_history` | ПДн | credit_analyst | 0 SELECT только агрегаты через `mv_risk_portfolio` | Прямой SELECT; DML | Минимизация |
| `geo_zip` | ПДн (гео) | credit_analyst | 0 SELECT `applications_in_zip_4w` через `v_geo_aggregate` | SELECT `zip_code`; DML | 152-ФЗ ст.5 (агрегация) |
| `geo_zip` | ПДн (гео) | fraud_analyst | SELECT (все поля) | DML | Антифрод |
| `financial_profile` | Коммерческая тайна | credit_operator | - | Любые | Не входит в функции оператора |
| `financial_profile` | Коммерческая тайна | credit_analyst | 0 SELECT агрегаты (`AVG(income_ratio)`) через матвью | Прямой SELECT строк; DML | Внутреннее правило «скоринговая методология - тайна» |
| `financial_profile` | Коммерческая тайна | loan_committee | SELECT | INSERT/UPDATE/DELETE | Банковская тайна (ст.26 395-1) |
| `loan_application` | Открытые | credit_operator | SELECT, INSERT, UPDATE | DELETE | Бизнес-процесс |
| `loan_application` | Открытые | credit_analyst | SELECT | INSERT/UPDATE/DELETE | Аналитика |
| `application_status` | Коммерческая тайна (антифрод) | credit_operator | - | SELECT/DML | Не входит в функции |
| `application_status` | Коммерческая тайна (антифрод) | loan_committee | SELECT | DML | Принятие решений |
| `application_status` | Коммерческая тайна (антифрод) | fraud_analyst | SELECT, UPDATE (`fraud_bool`) | DELETE | Антифрод |
| `loan_contract` | Коммерческая тайна | credit_operator | - | Любые | Не входит в функции |
| `loan_contract` | Коммерческая тайна | loan_committee | SELECT | INSERT/UPDATE/DELETE (создаётся сервисом) | Банковская тайна |
| `loan_contract` | Коммерческая тайна | credit_analyst | 0 SELECT агрегаты (сумма, средняя ставка) через матвью | Прямой SELECT строк | Минимизация |
| `collateral` | Коммерческая тайна | loan_committee | SELECT | DML | Банковская тайна |
| `audit_log` | Служебная | db_admin | SELECT | INSERT/UPDATE/DELETE | Журнал только на запись триггером |
| `audit_log` | Служебная | все бизнес-роли | - | Любые | Защита журнала от подмены |

## 3. Требования к защите данных

### 3.1. Обезличивание при выгрузке для аналитиков

- `customer_age` → возрастные бакеты (18–25, 26–35, 36–45, 46–55, 56+) через VIEW.
- `zip_code` → только `applications_in_zip_4w` (агрегат), сам код скрыт.
- `email_hash` → аналитику недоступен; фрод-аналитику - только хэш, без исходного email.
- Суммы (`loan_amount`, `collateral_value`) → аналитику только агрегаты `SUM/AVG` по группам ≥ 10 заёмщиков (k-анонимность).

### 3.2. Журналирование

- Таблица `audit_log` (JSONB `old_data` / `new_data`).
- Триггеры AFTER INSERT/UPDATE/DELETE на: `borrower`, `contact_info`, `address_history`, `financial_profile`, `application_status`, `loan_contract`, `collateral`.
- Логируются: `db_user`, `changed_at`, `table_name`, `operation`, `old_data`, `new_data`.
- Доступ к `audit_log` - только `db_admin` на чтение; запись - только триггер.

### 3.3. Шифрование

- В покое: `financial_profile.income_ratio`, `intended_balcon_amount`, `loan_contract.loan_amount`, `collateral.collateral_value` - TDE/pgcrypto на уровне кластера.
- В канале: SSL/TLS (`sslmode=verify-full`).
- `email_hash` - sha256 с солью на стороне приложения.

### 3.4. Резервное копирование и сроки хранения

- Полный бэкап - ежедневно, WAL-архив - непрерывно (PITR).
- ПДн заёмщиков - не дольше срока действия договора + 5 лет (152-ФЗ ст.5 ч.7, 115-ФЗ).
- `audit_log` - не менее 3 лет (внутренний регламент).
- Удаление ПДн - по запросу субъекта с фиксацией в `audit_log`.
