import psycopg2
import psycopg2.extras
import pandas as pd
import os
from dotenv import load_dotenv

# Конфиг подключения (поменяй пароль если другой)
load_dotenv()

DB_CONFIG = {
    "dbname": os.getenv("DB_NAME", "baf"),
    "user": os.getenv("DB_USER", "postgres"),
    "host": os.getenv("DB_HOST", "localhost"),
    "port": os.getenv("DB_PORT", "5432")
}

def get_conn():
    return psycopg2.connect(**DB_CONFIG)


# 1. Параметризованный SELECT (защита от SQL-инъекций)
def select_borrower(borrower_id):
    conn = get_conn()
    try:
        with conn.cursor() as cur:
            cur.execute("""
                SELECT b.borrower_id, b.customer_age, fp.income_ratio
                FROM borrower b
                LEFT JOIN financial_profile fp ON fp.borrower_id = b.borrower_id
                WHERE b.borrower_id = %s
            """, (borrower_id,))
            print(f"Заемщик: {cur.fetchone()}")
    finally:
        conn.close()


# 2. Транзакция с rollback (пункт 3 ТЗ)
def insert_with_rollback():
    conn = get_conn()
    try:
        with conn.cursor() as cur:
            # Нарушаем CHECK (age должен быть 18-100)
            cur.execute("INSERT INTO borrower (customer_age) VALUES (10)")
            conn.commit()
    except psycopg2.Error as e:
        conn.rollback()
        print(f"Откат транзакции: {e.diag.message_primary}")
    finally:
        conn.close()


# 3. Выгрузка MATERIALIZED VIEW в CSV (пункт 4 ТЗ)
def export_view_to_csv():
    conn = get_conn()
    try:
        df = pd.read_sql_query("SELECT * FROM mv_fraud_portfolio", conn)
        df.to_csv("fraud_portfolio.csv", index=False)
        print(f"Выгружено {len(df)} строк в fraud_portfolio.csv")
    finally:
        conn.close()


# 4. Batch-загрузка (пункт 5 ТЗ)
def batch_insert():
    conn = get_conn()
    try:
        with conn.cursor() as cur:
            data = [(10000 + i, f'9000{i:03d}', 50) for i in range(100)]
            psycopg2.extras.execute_values(
                cur,
                "INSERT INTO geo_zip (zip_id, zip_code, applications_in_zip_4w) VALUES %s ON CONFLICT DO NOTHING",
                data
            )
            conn.commit()
            print(f"Batch: добавлено {len(data)} записей в geo_zip")
    except psycopg2.Error as e:
        conn.rollback()
        print(f"Ошибка batch: {e}")
    finally:
        conn.close()


# 5. Проверка качества данных (пункт 6 ТЗ)
def check_quality():
    conn = get_conn()
    try:
        df = pd.read_sql_query("SELECT * FROM mv_fraud_portfolio", conn)
        print(f"Строк: {len(df)}, Пропусков: {df.isnull().sum().sum()}, Дублей: {df.duplicated().sum()}")
    finally:
        conn.close()


# 6. Паттерн SCD Type 2 — версионирование (пункт 7 ТЗ)
def scd2_update(borrower_id, new_income):
    conn = get_conn()
    try:
        with conn.cursor() as cur:
            cur.execute("""
                CREATE TABLE IF NOT EXISTS financial_profile_history (
                    id SERIAL PRIMARY KEY, borrower_id BIGINT, income_ratio NUMERIC,
                    valid_from TIMESTAMP DEFAULT NOW(), valid_to TIMESTAMP, is_current BOOLEAN DEFAULT TRUE
                )
            """)
            cur.execute("UPDATE financial_profile_history SET valid_to = NOW(), is_current = FALSE WHERE borrower_id = %s AND is_current = TRUE", (borrower_id,))
            cur.execute("INSERT INTO financial_profile_history (borrower_id, income_ratio, is_current) VALUES (%s, %s, TRUE)", (borrower_id, new_income))
            conn.commit()
            print(f"SCD2: новая версия income_ratio={new_income} для borrower_id={borrower_id}")
    except psycopg2.Error as e:
        conn.rollback()
        print(f"Ошибка SCD2: {e}")
    finally:
        conn.close()


if __name__ == "__main__":
    print("=== Этап 6: Python-доступ к БД ===\n")
    
    conn = get_conn()
    with conn.cursor() as cur:
        cur.execute("SELECT borrower_id FROM borrower LIMIT 1")
        test_id = cur.fetchone()[0]
    conn.close()
    
    print("1. Параметризованный SELECT:")
    select_borrower(test_id)
    
    print("\n2. Транзакция с rollback:")
    insert_with_rollback()
    
    print("\n3. Выгрузка VIEW в CSV:")
    export_view_to_csv()
    
    print("\n4. Batch-загрузка:")
    batch_insert()
    
    print("\n5. Проверка качества данных:")
    check_quality()
    
    print("\n6. Паттерн SCD Type 2:")
    scd2_update(test_id, 0.75)