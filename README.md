# 🏦 BD Bank Project

Проект представляет собой систему обработки банковских данных с акцентом на защиту от мошенничества (Fraud Detection). В рамках роли **Разработчика** реализованы этапы генерации тестовых данных, программного доступа к БД (Python) и оптимизации запросов.

## 🚀 Быстрый старт

### 1. Клонирование и подготовка окружения
```bash
git clone <url-твоего-репозитория>
cd bd-bank-project

# Создаём и активируем виртуальное окружение
python3 -m venv venv
source venv/bin/activate

# Устанавливаем зависимости
pip install -r requirements.txt

## 📊 Подготовка данных
Для работы скриптов необходим исходный датасет [Bank Account Fraud (NeurIPS 2022)](https://www.kaggle.com/datasets/sgpjesus/bank-account-fraud-dataset-neurips-2022).

1. Скачайте файл `Base.csv` по ссылке выше (требуется аккаунт Kaggle).
2. Создайте папку `bd-bank-project/data/` в корне проекта: