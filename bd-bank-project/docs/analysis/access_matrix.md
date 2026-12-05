# Матрица доступа и требования к защите данных

**Предметная область:** мошенничество с банковскими счетами (BAF).
**Данные:** заявки на открытие счёта, признаки фрода, финансовая и поведенческая
информация заявителей, транзакционная активность.

## 1. Роли пользователей

| Роль (PostgreSQL) | Назначение | Функции |
|---|---|---|
| `account_operator` | Оператор открытия счетов | Ввод/сопровождение заявок, контактных данных, адресной истории. Не видит фрод-решений и транзакций. |
| `fraud_analyst` | Фрод-аналитик / СБ | Работа с `fraud_bool`, `risk_score`, `decision`, поведенческими признаками. Доступ к обезличенным ПДн. |
| `risk_committee` | Риск-комитет | Просмотр агрегированных отчётов по портфелю, решений по спорным кейсам. Видит суммы и статусы, но не ПДн в явном виде. |
| `data_scientist` | ML-инженер / DS | Обучение моделей: только обезличенные/агрегированные данные через VIEW/матвью. |
| `db_admin` | Администратор БД | Полный DDL/DCL-доступ, обслуживание, бэкапы, чтение `audit_log`. |
| `service_etl` | Сервисная учётная запись ETL | Batch-загрузка, запись в служебные таблицы, не читает витрины комитета. |

> Требование «минимум 3 роли» перекрыто (6 ролей).

## 2. Матрица доступа

Обозначения: ✅ — разрешено, ❌ — запрещено, 👁 — только через VIEW/маскирование/агрегат.

| Сущность | Категория данных | Роль | Разрешённые операции | Запрещённые операции | Основание ограничения |
|---|---|---|---|---|---|
| `applicant` | ПДн | account_operator | SELECT (id, age_bucket), INSERT, UPDATE | DELETE; SELECT полного возраста | 152-ФЗ ст.5 (минимизация), ст.9 |
| `applicant` | ПДн | fraud_analyst | 👁 SELECT через `v_applicant_fraud` (age_bucket) | Прямой SELECT; DML | 152-ФЗ ст.5 |
| `applicant` | ПДн | data_scientist | 👁 SELECT через `v_applicant_anon` | Прямой SELECT; DML | 152-ФЗ ст.5, k-анонимность |
| `applicant` | ПДн | risk_committee | 👁 SELECT через `v_applicant_anon` | Прямой SELECT; DML | 152-ФЗ ст.5 |
| `contact_info` | ПДн (хэш) | account_operator | SELECT (email_hash, similarity), INSERT, UPDATE | SELECT полного email; DELETE | 152-ФЗ ст.5, ст.19 |
| `contact_info` | ПДн (хэш) | fraud_analyst | SELECT (email_hash, similarity) | DML | Антифрод-правило |
| `contact_info` | ПДн (хэш) | data_scientist | 👁 Только `name_email_similarity` через VIEW | SELECT `email_hash` | Минимизация |
| `address_history` | ПДн | account_operator | SELECT, INSERT, UPDATE | DELETE | 152-ФЗ |
| `address_history` | ПДн | fraud_analyst | SELECT | DML | Антифрод |
| `address_history` | ПДн | data_scientist | 👁 Только агрегаты (`AVG months`) через матвью | Прямой SELECT | Минимизация |
| `geo_zip` | ПДн (гео) | fraud_analyst | SELECT (zip_code, activity) | DML | Антифрод |
| `geo_zip` | ПДн (гео) | data_scientist | 👁 SELECT `applications_in_zip_4w` через `v_geo_aggregate` | SELECT `zip_code` | 152-ФЗ ст.5 (агрегация) |
| `financial_profile` | Коммерческая тайна | account_operator | ❌ | Любые | Не входит в функции оператора |
| `financial_profile` | Коммерческая тайна | fraud_analyst | SELECT | DML | Антифрод |
| `financial_profile` | Коммерческая тайна | risk_committee | SELECT | DML | Банковская тайна (395-1 ст.26) |
| `financial_profile` | Коммерческая тайна | data_scientist | 👁 Только агрегаты через матвью | Прямой SELECT строк | Минимизация |
| `account_application` | Открытые | account_operator | SELECT, INSERT, UPDATE | DELETE | Бизнес-процесс |
| `account_application` | Открытые | fraud_analyst | SELECT | DML | Антифрод |
| `account_application` | Открытые | data_scientist | SELECT | DML | Аналитика |
| `verification_status` | Коммерческая тайна | account_operator | ❌ | SELECT/DML | Не входит в функции |
| `verification_status` | Коммерческая тайна | fraud_analyst | SELECT, UPDATE (`fraud_bool`) | DELETE | Антифрод |
| `verification_status` | Коммерческая тайна | risk_committee | SELECT | DML | Принятие решений |
| `account` | Коммерческая тайна | fraud_analyst | SELECT | DML | Банковская тайна |
| `account` | Коммерческая тайна | risk_committee | SELECT | DML | Банковская тайна |
| `transaction` | Коммерческая тайна | fraud_analyst | SELECT | INSERT/UPDATE/DELETE | Антифрод |
| `transaction` | Коммерческая тайна | risk_committee | 👁 Только агрегаты через матвью | Прямой SELECT | Минимизация |
| `audit_log` | Служебная | db_admin | SELECT | INSERT/UPDATE/DELETE | Журнал только для чтения админом |
| `audit_log` | Служебная | все бизнес-роли | ❌ | Любые | Защита журнала от подмены |

## 3. Требования к защите данных

### 3.1. Обезличивание при выгрузке
- `customer_age` → возрастные бакеты (18–25, 26–35, 36–45, 46–55, 56+) через VIEW.
- `zip_code` → только `applications_in_zip_4w` (агрегат); сам код скрыт от DS/комитета.
- `email_hash` → DS/комитету недоступен; фрод-аналитику — только хэш.
- Транзакционные суммы → DS/комитету только агрегаты `SUM/AVG/COUNT` по группам ≥ 10 заёмщиков (k-анонимность).

### 3.2. Журналирование
- Таблица `audit_log` (JSONB `old_data`/`new_data`).
- Триггеры AFTER INSERT/UPDATE/DELETE на: `applicant`, `contact_info`, `address_history`,
  `financial_profile`, `verification_status`, `account`, `transaction`.
- Логируются: `db_user`, `changed_at`, `table_name`, `operation`, `old_data`, `new_data`.
- Чтение `audit_log` — только `db_admin`; запись — только триггер.

### 3.3. Шифрование
- В покое: `financial_profile.*`, `transaction.amount`, `account.balance` — TDE/pgcrypto.
- В канале: SSL/TLS (`sslmode=verify-full`).
- `email_hash` — sha256 с солью на стороне приложения.

### 3.4. Резервное копирование и сроки хранения
- Полный бэкап — ежедневно, WAL-архив — непрерывно (PITR).
- ПДн заявителей — не дольше срока действия счёта + 5 лет (152-ФЗ ст.5 ч.7, 115-ФЗ).
- `audit_log` — не менее 3 лет (внутренний регламент).
- Удаление ПДн — по запросу субъекта с фиксацией в `audit_log`.
