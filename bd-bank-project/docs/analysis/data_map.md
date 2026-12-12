# Карта данных и описание предметной области

## 1. Описание предметной области

Предметная область — **розничное кредитование и кредитный скоринг (риск-менеджмент банка)**.
Датасет описывает заявки физических лиц на потребительский кредит (или кредитную карту)
и содержит признаки, используемые для оценки вероятности мошенничества и кредитного риска.

Автоматизируются процессы: приём заявки, сбор анкетных и поведенческих данных заявителя,
расчёт скорингового балла, принятие решения о выдаче кредита, формирование кредитного
договора и последующий мониторинг качества портфеля.

Пользователи системы:
- **кредитные операторы** — вводят и сопровождают заявки;
- **кредитные аналитики** — исследуют портфель, строят отчёты;
- **кредитный комитет** — принимает решения по крупным/спорным заявкам;
- **служба безопасности / фрод-аналитики** — работают с признаком мошенничества;
- **администратор БД** — управляет доступом и производительностью.

На основе данных принимаются решения: одобрить/отклонить заявку, установить лимит и ставку,
отнести заёмщика к уровню риска (LOW/MEDIUM/HIGH), выявить подозрительные заявки (fraud),
пересмотреть условия по договорам с высоким риском. Данные используются для регуляторной
и внутренней отчётности по качеству кредитного портфеля.

---

## 2. Выделение сущностей и атрибутов (минимум 8)

Исходный датасет денормализован (одна широкая таблица). Ниже — нормализованная схема.

### 2.1. `borrower` — Заёмщик (физическое лицо)
- **Назначение:** анкетные данные заявителя. Содержит ПДн (возраст — квазиидентификатор).
- **PK:** `borrower_id` (`BIGSERIAL`)
- **Атрибуты:**
  - `customer_age` (`SMALLINT`, NOT NULL, CHECK 18..100)
  - `created_at` (`TIMESTAMPTZ`, DEFAULT now())
- **Обязательные:** `customer_age`
- **Уникальные:** нет (в исходнике нет ID клиента — он генерируется)

### 2.2. `contact_info` — Контактные данные
- **Назначение:** признаки, связанные с email/именем (используются в антифроде).
- **PK:** `contact_id` (`BIGSERIAL`)
- **FK:** `borrower_id` → `borrower`
- **Атрибуты:**
  - `name_email_similarity` (`NUMERIC(6,5)`, NOT NULL, CHECK 0..1)
  - `email_hash` (`VARCHAR(64)`, UNIQUE) — хэш email (ПДн, хранится обезличенно)
- **Обязательные:** `name_email_similarity`
- **Уникальные:** `email_hash`

### 2.3. `address_history` — История адресов
- **Назначение:** сколько месяцев заявитель проживает по текущему/предыдущему адресу
  (прокси стабильности).
- **PK:** `address_id` (`BIGSERIAL`)
- **FK:** `borrower_id` → `borrower`
- **Атрибуты:**
  - `current_address_months_count` (`INTEGER`, NOT NULL, CHECK >= -1)
  - `prev_address_months_count` (`INTEGER`, CHECK >= -1)
- **Обязательные:** `current_address_months_count`
- **Примечание:** `-1` = нет данных

### 2.4. `geo_zip` — Геоданные (ZIP-код)
- **Назначение:** справочник ZIP-кодов и агрегированной активности по ним.
- **PK:** `zip_id` (`BIGSERIAL`)
- **Атрибуты:**
  - `zip_code` (`VARCHAR(10)`, UNIQUE, NOT NULL)
  - `applications_in_zip_4w` (`INTEGER`, NOT NULL, CHECK > 0)
- **Уникальные:** `zip_code`
- **Примечание:** квазиидентификатор (геолокация → ПДн), в аналитике используется агрегированно

### 2.5. `financial_profile` — Финансовый профиль
- **Назначение:** доход и финансовые метрики заявителя на момент заявки.
- **PK:** `profile_id` (`BIGSERIAL`)
- **FK:** `borrower_id` → `borrower`
- **Атрибуты:**
  - `income_ratio` (`NUMERIC(5,4)`, NOT NULL, CHECK 0..1)
  - `intended_balcon_amount` (`NUMERIC(12,4)`, NOT NULL) — «желаемый баланс/сумма»
- **Обязательные:** `income_ratio`, `intended_balcon_amount`

### 2.6. `loan_application` — Заявка на кредит
- **Назначение:** центральная сущность, фиксирует факт обращения и параметры заявки.
- **PK:** `application_id` (`BIGSERIAL`)
- **FK:** `borrower_id` → `borrower`, `zip_id` → `geo_zip`
- **Атрибуты:**
  - `payment_type` (`CHAR(2)`, NOT NULL, CHECK IN ('AA','AB','AC','AD','AE'))
  - `days_since_request` (`NUMERIC(10,6)`, NOT NULL, CHECK 0..78)
  - `application_dt` (`DATE`, NOT NULL DEFAULT CURRENT_DATE)
- **Обязательные:** `payment_type`, `days_since_request`, `application_dt`

### 2.7. `application_status` — Статус/результат заявки
- **Назначение:** результат скоринга и признак фрода.
- **PK:** `status_id` (`BIGSERIAL`)
- **FK:** `application_id` → `loan_application` (UNIQUE, 1:1)
- **Атрибуты:**
  - `fraud_bool` (`BOOLEAN`, NOT NULL DEFAULT FALSE)
  - `risk_level` (`VARCHAR(6)`, CHECK IN ('LOW','MEDIUM','HIGH'))
  - `decision` (`VARCHAR(8)`, CHECK IN ('APPROVE','DECLINE','REVIEW'))
- **Обязательные:** `fraud_bool`
- **Уникальные:** `application_id`

### 2.8. `loan_contract` — Кредитный договор
- **Назначение:** договор по одобренной заявке (синтетические суммы, т.к. в исходнике их нет).
- **PK:** `contract_id` (`BIGSERIAL`)
- **FK:** `application_id` → `loan_application` (UNIQUE)
- **Атрибуты:**
  - `loan_amount` (`NUMERIC(15,2)`, NOT NULL, CHECK > 0)
  - `interest_rate` (`NUMERIC(5,2)`, NOT NULL, CHECK 0..100)
  - `contract_dt` (`DATE`, NOT NULL)
  - `status` (`VARCHAR(10)`, CHECK IN ('ACTIVE','CLOSED','OVERDUE'))
- **Обязательные:** все
- **Уникальные:** `application_id`

### 2.9. `collateral` — Обеспечение (залог)
- **Назначение:** имущество/обеспечение по договору.
- **PK:** `collateral_id` (`BIGSERIAL`)
- **FK:** `contract_id` → `loan_contract`
- **Атрибуты:**
  - `collateral_type` (`VARCHAR(30)`, NOT NULL)
  - `collateral_value` (`NUMERIC(15,2)`, NOT NULL, CHECK > 0)
- **Обязательные:** оба

### 2.10. `audit_log` — Журнал аудита (служебная)
- **Назначение:** журналирование действий с ПДн и коммерческой тайной (требование Этапа 4).
- **PK:** `log_id` (`BIGSERIAL`)
- **Атрибуты:**
  - `table_name` (`VARCHAR(64)`)
  - `operation` (`CHAR(6)`)
  - `db_user` (`VARCHAR(64)` DEFAULT current_user)
  - `changed_at` (`TIMESTAMPTZ` DEFAULT now())
  - `old_data` (`JSONB`)
  - `new_data` (`JSONB`)

**Итого:** 10 таблиц (требование ≥ 8 выполнено).

**Обоснование типов данных:**
- Денежные суммы — `NUMERIC(15,2)` (точность, без ошибок float).
- Доли/квантили (`income_ratio`, `name_email_similarity`) — `NUMERIC(5,4)`/`NUMERIC(6,5)`
  с `CHECK` диапазона, т.к. в исходнике значения строго [0,1].
- Счётчики месяцев — `INTEGER` с `CHECK >= -1` (в датасете `-1` означает «нет данных»).
- Категориальные короткие коды — `CHAR(2)` + `CHECK IN (...)`, что даёт компактность и валидацию.
- Даты/время — `DATE` / `TIMESTAMPTZ` (учёт часовых поясов для аудита).
- `JSONB` для старых/новых данных в аудите — гибкая схема + возможность GIN-индекса.

---

## 3. Карта данных

| Источник данных | Сущность | Атрибут | Тип данных | Пример значения | Обязательность | Уникальность | Примечание |
|---|---|---|---|---|---|---|---|
| CSV: customer_age | borrower | customer_age | SMALLINT | 40 | Да | Нет | ПДн (квазиидентификатор) |
| CSV: name_email_similarity | contact_info | name_email_similarity | NUMERIC(6,5) | 0.98650 | Да | Нет | открытые (агрегат) |
| сгенерировано | contact_info | email_hash | VARCHAR(64) | a1b2… | Нет | Да | ПДн (обезличено хэшем) |
| CSV: prev_address_months_count | address_history | prev_address_months_count | INTEGER | -1 | Нет | Нет | ПДн (квазиидентификатор) |
| CSV: current_address_months_count | address_history | current_address_months_count | INTEGER | 25 | Да | Нет | ПДн (квазиидентификатор) |
| CSV: zip_count_4w | geo_zip | applications_in_zip_4w | INTEGER | 1059 | Да | Нет | открытые (агрегат) |
| сгенерировано | geo_zip | zip_code | VARCHAR(10) | 101xx | Да | Да | ПДн (геолокация) |
| CSV: income | financial_profile | income_ratio | NUMERIC(5,4) | 0.3 | Да | Нет | коммерческая тайна (скоринг) |
| CSV: intended_balcon_amount | financial_profile | intended_balcon_amount | NUMERIC(12,4) | 102.45 | Да | Нет | коммерческая тайна |
| CSV: payment_type | loan_application | payment_type | CHAR(2) | AA | Да | Нет | открытые |
| CSV: days_since_request | loan_application | days_since_request | NUMERIC(10,6) | 0.00673 | Да | Нет | открытые |
| CSV: fraud_bool | application_status | fraud_bool | BOOLEAN | FALSE | Да | Нет | коммерческая тайна (антифрод) |
| сгенерировано | application_status | risk_level | VARCHAR(6) | HIGH | Нет | Нет | коммерческая тайна |
| сгенерировано | loan_contract | loan_amount | NUMERIC(15,2) | 250000.00 | Да | Нет | коммерческая тайна |
| сгенерировано | collateral | collateral_value | NUMERIC(15,2) | 180000.00 | Да | Нет | коммерческая тайна |

---

## 4. Классификация данных

### Персональные данные (152-ФЗ)
- `borrower.customer_age` — возраст (квазиидентификатор, позволяет косвенно идентифицировать).
- `contact_info.email_hash` — производная от email; несмотря на хэш, относится к ПДн,
  хранится обезличенно; доступ аналитикам — только хэш/агрегаты.
- `address_history.*` — сведения о месте проживания (адресные данные).
- `geo_zip.zip_code` — геолокация, косвенно идентифицирует субъекта.

### Коммерческая тайна / конфиденциальные бизнес-данные
- `financial_profile.income_ratio`, `intended_balcon_amount` — финансовое положение.
- `application_status.fraud_bool`, `risk_level`, `decision` — антифрод и скоринговая методология.
- `loan_contract.loan_amount`, `interest_rate`, `status` — банковская тайна.
- `collateral.collateral_value` — обеспечение.

### Открытые данные
- `loan_application.payment_type`, `days_since_request`, `application_dt`.
- `geo_zip.applications_in_zip_4w` — агрегированная статистика
  (не персональная при достаточной агрегации).
- `contact_info.name_email_similarity` — синтетическая метрика.

---

## 5. Реализация минимизации данных

- Аналитики не видят `customer_age` в явном виде — только возрастные бакеты
  (например, 18–25, 26–35, …), через VIEW.
- `email_hash` вместо email; доступ к полному email не предоставляется ни одной роли,
  кроме сервисной.
- Геоданные аналитикам — только агрегированные (`applications_in_zip_4w`),
  без точного `zip_code`.