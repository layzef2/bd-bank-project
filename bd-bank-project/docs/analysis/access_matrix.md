# Матрица доступа и требования к защите данных

## 1. Список ролей пользователей (минимум 4)

| Роль | Функции в системе |
|---|---|
| `credit_analyst` | Аналитик. Строит отчёты по портфелю, исследует тренды. Работает **только с обезличенными/агрегированными данными**. Нет доступа к прямой идентификации заёмщика. |
| `credit_operator` | Оператор. Оформляет и сопровождает заявки, вводит/обновляет данные заёмщика в рамках своей зоны ответственности. Не видит скоринговую методологию (`fraud_bool`, `risk_level`). |
| `loan_committee` | Кредитный комитет. Принимает решения по крупным/спорным заявкам. Видит финансовый профиль и суммы кредита, но **не видит признак фрода** (антифрод-методология — отдельная зона). |
| `fraud_officer` | Служба безопасности / фрод-аналитик. Работает с `application_status.fraud_bool`, выявляет мошеннические схемы. Не видит полные ПДн в явном виде (только через представления с бакетами). |
| `db_admin` | Администратор БД. Управляет ролями, индексами, производительностью, бэкапами. **Не должен** использовать привилегии суперпользователя для чтения бизнес-данных без журналирования. |

## 2. Матрица доступа

| Сущность | Категория данных | Роль | Разрешённые операции | Запрещённые операции | Основание ограничения |
|---|---|---|---|---|---|
| `borrower` | ПДн | `credit_analyst` | SELECT (через VIEW с бакетами) | SELECT (сырые ПДн), INSERT, UPDATE, DELETE | 152-ФЗ ст. 5 (минимизация), внутренняя политика |
| `borrower` | ПДн | `credit_operator` | SELECT, INSERT, UPDATE | DELETE | 152-ФЗ, должностная инструкция |
| `borrower` | ПДн | `loan_committee` | SELECT (через VIEW) | INSERT, UPDATE, DELETE | принцип минимальных привилегий |
| `borrower` | ПДн | `fraud_officer` | SELECT (через VIEW) | INSERT, UPDATE, DELETE | 152-ФЗ |
| `contact_info` | ПДн | `credit_analyst` | SELECT (только `name_email_similarity`) | SELECT `email_hash`, любые DML | 152-ФЗ |
| `contact_info` | ПДн | `credit_operator` | SELECT, INSERT, UPDATE | DELETE | 152-ФЗ |
| `address_history` | ПДн | `credit_analyst` | SELECT (бакеты месяцев) | SELECT сырых, DML | 152-ФЗ |
| `geo_zip` | ПДн (агрегат) | `credit_analyst` | SELECT | INSERT, UPDATE, DELETE | 152-ФЗ |
| `financial_profile` | Коммерческая тайна | `credit_analyst` | SELECT | INSERT, UPDATE, DELETE | внутренняя политика |
| `financial_profile` | Коммерческая тайна | `credit_operator` | SELECT, INSERT, UPDATE | DELETE | должностная инструкция |
| `financial_profile` | Коммерческая тайна | `loan_committee` | SELECT | INSERT, UPDATE, DELETE | принцип минимальных привилегий |
| `financial_profile` | Коммерческая тайна | `fraud_officer` | — | все | не требуется для функций роли |
| `loan_application` | Открытые | `credit_analyst` | SELECT | DML | — |
| `loan_application` | Открытые | `credit_operator` | SELECT, INSERT, UPDATE | DELETE | — |
| `loan_application` | Открытые | `loan_committee` | SELECT | DML | — |
| `application_status` | Коммерческая тайна | `fraud_officer` | SELECT, UPDATE (`fraud_bool`, `risk_level`) | DELETE | антифрод-политика |
| `application_status` | Коммерческая тайна | `loan_committee` | SELECT (`decision`, `risk_level`) | SELECT `fraud_bool` | разделение зон ответственности |
| `application_status` | Коммерческая тайна | `credit_analyst` | SELECT (агрегированно через MV) | SELECT сырых | внутренняя политика |
| `loan_contract` | Коммерческая тайна | `loan_committee` | SELECT | INSERT, UPDATE, DELETE | банковская тайна |
| `loan_contract` | Коммерческая тайна | `credit_analyst` | SELECT (агрегаты) | SELECT сырых | внутренняя политика |
| `collateral` | Коммерческая тайна | `loan_committee` | SELECT | DML | банковская тайна |
| `audit_log` | Служебная | `db_admin` | SELECT | INSERT, UPDATE, DELETE | аудит неизменяем |

## 3. Требования к защите данных

### 3.1. Обезличивание при выгрузке для аналитиков
- `customer_age` → возрастные бакеты (`18-25`, `26-35`, `36-45`, `46-55`, `56+`).
- `zip_code` → не выгружается; используется только `applications_in_zip_4w` как агрегат.
- `email_hash` → не выгружается; для аналитики достаточно `name_email_similarity` в бакетах.
- `prev_address_months_count` / `current_address_months_count` → бакеты
  (`<6`, `6-12`, `13-24`, `25+`, `нет данных`).

### 3.2. Журналирование
- **Какие действия логируются:** `INSERT`, `UPDATE`, `DELETE` по таблицам с ПДн
  (`borrower`, `contact_info`, `address_history`) и коммерческой тайной
  (`financial_profile`, `application_status`, `loan_contract`, `collateral`).
- **Куда логируется:** таблица `audit_log` (заполняется триггером, Этап 4).
- **Что фиксируется:** `table_name`, `operation`, `db_user`, `changed_at`,
  `old_data` (JSONB), `new_data` (JSONB).
- **Доступ к аудиту:** только `db_admin` (SELECT), запись — только через триггер
  (`SECURITY DEFINER`), прямой DML запрещён.

### 3.3. Шифрование
- В покое (at rest): поля `contact_info.email_hash`, `borrower.customer_age`,
  `address_history.*` — рекомендуется шифрование на уровне диска/ФС
  (TDE или LUKS), т.к. это ПДн.
- В канале (in transit): обязательный TLS для всех соединений
  (`sslmode=require` в `db_access.py`).
- Пароли ролей БД — только `SCRAM-SHA-256`.

### 3.4. Резервное копирование и сроки хранения
- Полный бэкап — ежедневно; WAL-архив — непрерывно (PITR).
- Срок хранения ПДн: не дольше, чем требуется для цели обработки;
  после закрытия договора — 5 лет (требование банковского законодательства).
- `audit_log` — хранить не менее 3 лет.
- Бэкапы с ПДн — шифровать, доступ к ним — только `db_admin`.

## 4. Проект ролей PostgreSQL

| Роль | Уровень схемы | Привилегии на таблицы/представления | Обоснование |
|---|---|---|---|
| `credit_analyst` | `USAGE` на `public` | `SELECT` на `v_borrower_anonymized`, `mv_risk_dashboard`; `SELECT` на `loan_application`, `geo_zip` (агрегат) | Аналитик работает только с обезличенными/агрегированными данными, не видит прямых ПДн |
| `credit_operator` | `USAGE` на `public` | `SELECT/INSERT/UPDATE` на `borrower`, `contact_info`, `address_history`, `financial_profile`, `loan_application`; `SELECT` на `application_status` | Оператор оформляет заявки, но не удаляет данные и не видит `fraud_bool` |
| `loan_committee` | `USAGE` на `public` | `SELECT` на `v_borrower_anonymized`, `loan_contract`, `collateral`, `financial_profile`, `application_status` (без `fraud_bool` — через VIEW) | Комитет принимает решения, но не работает с антифрод-методологией |
| `fraud_officer` | `USAGE` на `public` | `SELECT/UPDATE` на `application_status` (`fraud_bool`, `risk_level`); `SELECT` на `v_borrower_anonymized` | Фрод-аналитик работает с признаком фрода, но не видит прямых ПДн |
| `db_admin` | `USAGE`, `CREATE` | `SELECT` на `audit_log`; управление ролями, индексами | Администратор не должен читать бизнес-данные без журналирования |

**Обоснование выбора прав:**
- Принцип минимальных привилегий: каждая роль получает только то, что нужно для её функции.
- Разделение ПДн и коммерческой тайны: ни одна бизнес-роль не видит одновременно
  прямые ПДн и антифрод-методологию.
- Все бизнес-роли работают через `VIEW`/`MATERIALIZED VIEW` с обезличиванием,
  а не с базовыми таблицами.
