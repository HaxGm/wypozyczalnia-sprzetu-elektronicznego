"""Wspólne elementy generatorów danych.

## Kontrakt danych

Generatory zwracają rekordy jako listy słowników, a klucze słowników
odpowiadają nazwom kolumn w `COLUMNS`. Funkcje wyższego poziomu mogą
łączyć te listy w krotki lub słowniki. Identyfikatory są nadawane jawnie
od 1. Kwoty mają typ `Decimal`, daty typ `date`, a znaczniki czasu typ
`datetime`.

## Powtarzalność

`SEED` i `TODAY` są stałe. `reset_random` przywraca wspólny stan generatorów
losowych i pozwala otrzymać te same dane przy kolejnych uruchomieniach.

## Zapis SQL

`sql_literal`, `sql_insert` i `sql_setval` przygotowują tekst poleceń SQL
dla tabel opisanych w `COLUMNS`. Kwoty są zaokrąglane przez `money`.
"""

__docformat__ = "google"

import random
from datetime import date, datetime
from decimal import Decimal, ROUND_HALF_UP

from faker import Faker

SEED = 676767
"""Ziarno używane do inicjalizacji generatorów losowych."""

# Stała "dzisiejsza" data, żeby dane nie zmieniały się w zależności od dnia uruchomienia.
TODAY = date(2026, 11, 26)
"""Stała data odniesienia używana we wszystkich generatorach."""

# Firma działa dwa lata; klienci i wypożyczenia nie mogą być wcześniejsze.
BUSINESS_START = date(2024, 11, 26)
"""Data rozpoczęcia działalności firmy."""

fake = Faker("pl_PL")
"""Wspólny generator danych fikcyjnych w lokalizacji polskiej."""

rng = random.Random()
"""Wspólny generator liczb pseudolosowych."""


def reset_random() -> None:
    """Przywraca początkowy stan wspólnych generatorów losowych.

    Notes:
        Czyści pamięć unikalnych wartości Faker, ustawia ziarno `SEED`
        dla `fake` i `rng`, a następnie umożliwia powtarzalne generowanie
        tych samych danych.
    """
    fake.unique.clear()
    fake.seed_instance(SEED)
    rng.seed(SEED)


reset_random()

# Kolumny zgodne z docs/schema.dbml.
COLUMNS = {
    "customers": [
        "customer_id", "first_name", "last_name", "address", "phone_number",
        "email", "nip", "registration_date",
    ],
    "equipment": [
        "equipment_id", "name", "category", "manufacturer", "serial_number",
        "description", "daily_rate", "deposit", "status", "purchase_date",
    ],
    "rentals": [
        "rental_id", "customer_id", "rental_date", "due_date", "is_cancelled",
    ],
    "rental_items": [
        "rental_item_id", "rental_id", "equipment_id", "daily_rate", "deposit",
        "return_date", "penalty", "return_notes", "is_cancelled",
    ],
    "payments": [
        "payment_id", "rental_id", "payment_date", "amount", "method", "type",
    ],
}
"""Nazwy kolumn każdej tabeli w kolejności używanej przy zapisie SQL."""

# Kolumna klucza głównego każdej tabeli (potrzebna do setval).
PRIMARY_KEYS = {table: cols[0] for table, cols in COLUMNS.items()}
"""Nazwa klucza głównego dla każdej tabeli z `COLUMNS`."""

# Wartości typów wyliczeniowych.
PAYMENT_METHODS = ["cash", "card", "bank_transfer", "blik"]
"""Dozwolone sposoby płatności."""

PAYMENT_TYPES = ["rental_fee", "deposit", "deposit_refund", "penalty"]
"""Dozwolone rodzaje płatności."""

# Kara za każdy dzień spóźnienia: daily_rate * PENALTY_MULTIPLIER (na pozycję).
PENALTY_MULTIPLIER = Decimal("1.5")
"""Mnożnik stawki dziennej używany przy naliczaniu kary za spóźnienie."""


def money(value) -> Decimal:
    """Normalizuje kwotę do dwóch miejsc po przecinku.

    Args:
        value: Wartość liczbowa albo tekstowa możliwa do przekazania do
            `Decimal`.

    Returns:
        Kwota typu `Decimal` zaokrąglona metodą `ROUND_HALF_UP`.
    """
    return Decimal(str(value)).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)


def sql_literal(value) -> str:
    """Konwertuje obsługiwaną wartość Pythona na literał SQL.

    Args:
        value: Wartość `None`, logiczna, `int`, `Decimal`, datowa albo
            tekstowa.

    Returns:
        Tekst literału SQL. Tekst jest zabezpieczany przez podwojenie
        apostrofów.

    Raises:
        TypeError: Gdy typ wartości nie jest obsługiwany.
    """
    if value is None:
        return "NULL"
    if isinstance(value, bool):
        return "TRUE" if value else "FALSE"
    if isinstance(value, (int, Decimal)):
        return str(value)
    if isinstance(value, datetime):  # przed date, bo datetime dziedziczy po date
        return "'" + value.replace(microsecond=0).isoformat(sep=" ") + "'"
    if isinstance(value, date):
        return "'" + value.isoformat() + "'"
    if isinstance(value, str):
        return "'" + value.replace("'", "''") + "'"
    raise TypeError(f"Nieobsługiwany typ wartości: {type(value).__name__} ({value!r})")


def sql_insert(table: str, rows: list[dict], batch_size: int = 500) -> str:
    """Tworzy polecenia INSERT dla wierszy jednej tabeli.

    Args:
        table: Nazwa tabeli z `COLUMNS`.
        rows: Rekordy zapisane jako słowniki. Przy zapisie używane są
            wyłącznie kolumny zadeklarowane dla tabeli. Brakujące klucze
            są zapisywane jako SQL `NULL`, a dodatkowe klucze są pomijane.
        batch_size: Maksymalna liczba wierszy w jednym poleceniu INSERT.
            Wartość musi być dodatnia, jeśli lista `rows` nie jest pusta.

    Returns:
        Tekst z jednym lub kilkoma poleceniami INSERT. Dla pustej listy
        zwracany jest komentarz informujący o braku danych.

    Raises:
        KeyError: Gdy `rows` nie jest puste, a `table` nie występuje
            w `COLUMNS`.
        ValueError: Gdy `rows` nie jest puste, a `batch_size` wynosi zero.

    Notes:
        `batch_size` powinien być dodatni. Ujemna wartość nie tworzy
        żadnych poleceń INSERT.
    """
    if not rows:
        return f"-- {table}: brak danych\n"

    columns = COLUMNS[table]
    statements = []
    for start in range(0, len(rows), batch_size):
        batch = rows[start:start + batch_size]
        values = ",\n".join(
            "  (" + ", ".join(sql_literal(row.get(col)) for col in columns) + ")"
            for row in batch
        )
        statements.append(
            f"INSERT INTO {table} ({', '.join(columns)}) VALUES\n{values};\n"
        )
    return "\n".join(statements)


def sql_setval(table: str) -> str:
    """Tworzy polecenie ustawiające sekwencję klucza głównego tabeli.

    Args:
        table: Nazwa tabeli występującej w `PRIMARY_KEYS`.

    Returns:
        Polecenie PostgreSQL `setval`, które ustawia sekwencję na
        maksymalny istniejący identyfikator.

    Raises:
        KeyError: Gdy `table` nie występuje w `PRIMARY_KEYS`.
    """
    pk = PRIMARY_KEYS[table]
    return (
        f"SELECT setval(pg_get_serial_sequence('{table}', '{pk}'), "
        f"COALESCE((SELECT MAX({pk}) FROM {table}), 1), "
        f"(SELECT COUNT(*) > 0 FROM {table}));\n"
    )
