"""Generuje kompletny zestaw danych testowych dla bazy wypożyczalni.

## Przepływ

Funkcja `generate_all` uruchamia generatory klientów, sprzętu i wypożyczeń
w kolejności wymaganej przez zależności między rekordami. `render_sql`
przygotowuje transakcyjny skrypt SQL, a `main` zapisuje go do pliku.

## Uruchomienie

Uruchom `python scripts/generate_data.py`, aby zapisać dane do
`sql/02_data.sql`. Ścieżkę można zmienić argumentem `--out`.
"""

__docformat__ = "google"

import argparse
from pathlib import Path

from common import BUSINESS_START, COLUMNS, SEED, TODAY, reset_random, sql_insert, sql_setval
from gen_customers import generate_customers
from gen_equipment import assign_final_statuses, generate_equipment
from gen_rentals import generate_rentals

N_CUSTOMERS = 200
"""Liczba klientów tworzonych przez domyślne uruchomienie."""

N_EQUIPMENT = 150
"""Liczba egzemplarzy sprzętu tworzonych przez domyślne uruchomienie."""

N_RENTALS = 1000
"""Liczba wypożyczeń tworzonych przez domyślne uruchomienie."""

DEFAULT_OUT = Path(__file__).resolve().parent.parent / "sql" / "02_data.sql"
"""Domyślna ścieżka pliku wynikowego."""


def generate_all() -> dict[str, list[dict]]:
    """Generuje rekordy dla wszystkich tabel w kolejności zależności.

    Returns:
        Słownik mapujący nazwy tabel na listy rekordów. Zawiera tabele
        `customers`, `equipment`, `rentals`, `rental_items` i `payments`.

    Notes:
        Przed generowaniem przywracany jest początkowy stan generatorów
        losowych. Przy tych samych stałych i wersjach zależności dane są
        powtarzalne. Końcowe statusy sprzętu są ustawiane po wypożyczeniach.
    """
    reset_random()
    customers = generate_customers(N_CUSTOMERS)
    equipment = generate_equipment(N_EQUIPMENT)
    rentals, items, payments = generate_rentals(customers, equipment, N_RENTALS)
    assign_final_statuses(equipment)
    # generate_rentals ("rented") i assign_final_statuses ("maintenance", "retired")
    # zmieniają statusy bezpośrednio w słownikach equipment, dlatego zapis do pliku
    # jest dopiero po wygenerowaniu wszystkiego.
    return {
        "customers": customers,
        "equipment": equipment,
        "rentals": rentals,
        "rental_items": items,
        "payments": payments,
    }


def render_sql(data: dict[str, list[dict]]) -> str:
    """Renderuje rekordy jako skrypt SQL dla PostgreSQL.

    Args:
        data: Słownik z rekordami tabel zwrócony przez `generate_all`.

    Returns:
        Tekst skryptu zawierający transakcję, polecenia INSERT
        i aktualizacje sekwencji kluczy głównych.

    Notes:
        Tabele są zapisywane w kolejności `COLUMNS`, która uwzględnia
        zależności kluczy obcych. Funkcja nie zapisuje pliku.
    """
    parts = [
        "-- Wygenerowane przez scripts/generate_data.py, nie edytować ręcznie.\n"
        f"-- Ziarno: {SEED}, data odniesienia: {TODAY}\n"
        f"-- Rozpoczęcie działalności: {BUSINESS_START}\n\n"
        "BEGIN;\n"
    ]
    for table in COLUMNS:  # kolejność zgodna z kluczami obcymi
        parts.append(f"\n-- ===== {table} =====\n")
        parts.append(sql_insert(table, data[table]))
    parts.append("\n-- ===== sekwencje =====\n")
    parts.extend(sql_setval(table) for table in COLUMNS)
    parts.append("\nCOMMIT;\n")
    return "".join(parts)


def main() -> None:
    """Uruchamia generowanie danych z argumentami wiersza poleceń.

    Notes:
        Argument `--out` wybiera plik wynikowy. Brak argumentu używa
        `DEFAULT_OUT`. Katalog nadrzędny jest tworzony, jeśli go brakuje.
        Po zapisie wypisywana jest liczba rekordów w każdej tabeli.
    """
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT, help="plik wynikowy")
    args = parser.parse_args()

    data = generate_all()
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(render_sql(data), encoding="utf-8")

    for table, rows in data.items():
        print(f"{table:<13} {len(rows):>6} wierszy")
    print(f"Zapisano: {args.out}")


if __name__ == "__main__":
    main()
