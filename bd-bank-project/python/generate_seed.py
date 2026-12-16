import pandas as pd
import hashlib
import random
import os
from datetime import datetime, timedelta
from concurrent.futures import ProcessPoolExecutor

# --- Пути (относительные, работают у всех) ---
CURRENT_DIR = os.path.dirname(os.path.abspath(__file__))
PROJECT_ROOT = os.path.dirname(CURRENT_DIR)
CSV_PATH = os.path.join(PROJECT_ROOT, "data", "Base.csv")
OUTPUT_PATH = os.path.join(PROJECT_ROOT, "sql", "seed.sql")

# --- Настройки ---
CHUNK_SIZE = 50_000  # Сколько строк CSV обрабатывать за раз
MAX_WORKERS = min(os.cpu_count() or 2, 4)  # Кол-во ядер CPU (не больше 4)


def process_chunk(args):
    """
    Воркер для многопоточной генерации SQL.
    Работает в отдельном процессе (обход GIL).
    Принимает (chunk, chunk_idx), возвращает готовую SQL-строку.
    """
    chunk, chunk_idx = args

    # Фильтр: убираем заявителей младше 18 и старше 100 (CHECK-ограничение БД)
    chunk = chunk[
    (chunk['customer_age'] >= 18) & (chunk['customer_age'] <= 100) &
    (chunk['days_since_request'] >= 0) & (chunk['days_since_request'] <= 78)
    ].copy()

    if chunk.empty:
        return ""

    # Генерируем ID и вспомогательные поля
    start_id = chunk_idx * CHUNK_SIZE + 1
    chunk["borrower_id"] = range(start_id, start_id + len(chunk))
    chunk["application_id"] = range(start_id, start_id + len(chunk))

    # Хэш email (для демонстрации обезличивания ПДн)
    chunk["email_hash"] = chunk["borrower_id"].apply(
        lambda x: hashlib.sha256(f"user_{x}@test.com".encode()).hexdigest()
    )

    # Случайный zip_id из диапазона 1-1000
    chunk["zip_id"] = [random.randint(1, 1000) for _ in range(len(chunk))]

    # Дата заявки = сегодня минус days_since_request
    base_date = datetime.now()
    chunk["application_dt"] = (
        base_date - pd.to_timedelta(chunk["days_since_request"], unit="D")
    ).dt.strftime("%Y-%m-%d")

    # --- Собираем SQL-блоки для каждой таблицы ---
    sql_parts = []

    # 1. borrower (заёмщики)
    borrower_rows = []
    for _, row in chunk.iterrows():
        age = int(row["customer_age"])
        bid = row["borrower_id"]
        created = base_date.strftime("%Y-%m-%d %H:%M:%S")
        borrower_rows.append(f"({bid}, {age}, '{created}')")

    sql_parts.append("INSERT INTO borrower (borrower_id, customer_age, created_at) VALUES\n")
    sql_parts.append(",\n".join(borrower_rows) + ";\n\n")

    # 2. geo_zip (справочник почтовых индексов, только в первом чанке)
    if chunk_idx == 0:
        zip_rows = []
        for i in range(1, 1001):
            zip_code = f"{10000 + i:05d}"
            apps = random.randint(10, 5000)
            zip_rows.append(f"({i}, '{zip_code}', {apps})")

        sql_parts.append("INSERT INTO geo_zip (zip_id, zip_code, applications_in_zip_4w) VALUES\n")
        sql_parts.append(",\n".join(zip_rows) + ";\n\n")

    # 3. contact_info (контактная информация)
    contact_rows = []
    for _, row in chunk.iterrows():
        bid = row["borrower_id"]
        sim = row["name_email_similarity"]
        email = row["email_hash"]
        contact_rows.append(f"({bid}, {bid}, {sim}, '{email}')")

    sql_parts.append("INSERT INTO contact_info (contact_id, borrower_id, name_email_similarity, email_hash) VALUES\n")
    sql_parts.append(",\n".join(contact_rows) + ";\n\n")

    # 4. address_history (история адресов)
    address_rows = []
    for _, row in chunk.iterrows():
        bid = row["borrower_id"]
        curr = int(row["current_address_months_count"])
        # prev_address_months_count может быть NULL в CSV
        prev_val = row["prev_address_months_count"]
        prev = "NULL" if pd.isna(prev_val) else int(prev_val)
        address_rows.append(f"({bid}, {bid}, {curr}, {prev})")

    sql_parts.append("INSERT INTO address_history (address_id, borrower_id, current_address_months_count, prev_address_months_count) VALUES\n")
    sql_parts.append(",\n".join(address_rows) + ";\n\n")

    # 5. financial_profile (финансовый профиль)
    finance_rows = []
    for _, row in chunk.iterrows():
        bid = row["borrower_id"]
        # income_ratio генерируем случайно (0.1 - 0.9), чтобы обойти триггер
        income = round(random.uniform(0.1, 0.9), 4)
        balc = row["intended_balcon_amount"]
        finance_rows.append(f"({bid}, {bid}, {income}, {balc})")

    sql_parts.append("INSERT INTO financial_profile (profile_id, borrower_id, income_ratio, intended_balcon_amount) VALUES\n")
    sql_parts.append(",\n".join(finance_rows) + ";\n\n")

    # 6. loan_application (заявки на кредит)
    application_rows = []
    for _, row in chunk.iterrows():
        aid = row["application_id"]
        bid = row["borrower_id"]
        zid = row["zip_id"]
        ptype = row["payment_type"]
        days = row["days_since_request"]
        dt = row["application_dt"]
        application_rows.append(f"({aid}, {bid}, {zid}, '{ptype}', {days}, '{dt}')")

    sql_parts.append("INSERT INTO loan_application (application_id, borrower_id, zip_id, payment_type, days_since_request, application_dt) VALUES\n")
    sql_parts.append(",\n".join(application_rows) + ";\n\n")

    # 7. application_status (статус заявки + fraud_bool)
    status_rows = []
    for _, row in chunk.iterrows():
        aid = row["application_id"]
        is_fraud = row["fraud_bool"]

        # Если мошенник — риск HIGH и решение DECLINE
        if is_fraud:
            risk = "HIGH"
            decision = "DECLINE"
            bool_val = "TRUE"
        else:
            risk = random.choice(["LOW", "MEDIUM"])
            decision = random.choice(["APPROVE", "REVIEW"])
            bool_val = "FALSE"

        status_rows.append(f"({aid}, {aid}, {bool_val}, '{risk}', '{decision}')")

    sql_parts.append("INSERT INTO application_status (status_id, application_id, fraud_bool, risk_level, decision) VALUES\n")
    sql_parts.append(",\n".join(status_rows) + ";\n\n")

    # 8. loan_contract (кредитные договоры)
    # Маленькие суммы (1к-10к), чтобы обойти триггер trg_check_loan_amount_limit
    contract_rows = []
    for _, row in chunk.iterrows():
        aid = row["application_id"]
        amount = round(random.uniform(1000.0, 10000.0), 2)
        rate = round(random.uniform(5.0, 25.0), 2)
        status = random.choice(["ACTIVE", "CLOSED", "OVERDUE"])
        dt = row["application_dt"]
        contract_rows.append(f"({aid}, {aid}, {amount}, {rate}, '{dt}', '{status}')")

    sql_parts.append("INSERT INTO loan_contract (contract_id, application_id, loan_amount, interest_rate, contract_dt, status) VALUES\n")
    sql_parts.append(",\n".join(contract_rows) + ";\n\n")

    return "".join(sql_parts)


def generate_seed():
    """Главная функция: читает CSV, генерирует SQL через многопоточность."""
    print(f"Читаю {CSV_PATH}")
    print(f"Генерирую {OUTPUT_PATH}")
    print(f"дер CPU: {MAX_WORKERS} (обход GIL через ProcessPoolExecutor)")

    if not os.path.exists(CSV_PATH):
        print(f"Файл {CSV_PATH} не найден! Положи Base.csv в папку data/")
        return

    os.makedirs(os.path.dirname(OUTPUT_PATH), exist_ok=True)

    with open(OUTPUT_PATH, "w", encoding="utf-8") as f:
        # Шапка SQL-файла
        f.write("-- Сгенерированные тестовые данные (Разработчик)\n")
        f.write("-- Фильтр: customer_age >= 18 AND <= 100\n")
        f.write("SET search_path = public;\n")
        f.write("BEGIN;\n\n")

        # Многопоточная генерация
        with ProcessPoolExecutor(max_workers=MAX_WORKERS) as executor:

            def chunk_generator():
                for idx, chunk in enumerate(pd.read_csv(CSV_PATH, chunksize=CHUNK_SIZE)):
                    yield (chunk, idx)

            print("Запуск многопоточной генерации...")
            for chunk_idx, sql_block in enumerate(
                executor.map(process_chunk, chunk_generator()), 1
            ):
                if sql_block:
                    f.write(sql_block)
                    print(f"  ✅ Чанк #{chunk_idx} записан")

        f.write("\nCOMMIT;\n")

    print(f"\nФайл {OUTPUT_PATH} создан.")


if __name__ == "__main__":
    generate_seed()