"""Testy wspólnych funkcji zapisu do SQL."""

from datetime import date, datetime
from decimal import Decimal

import pytest

from common import COLUMNS, PRIMARY_KEYS, money, sql_insert, sql_literal, sql_setval


@pytest.mark.parametrize("value, expected", [
    (60, Decimal("60.00")),
    ("2.345", Decimal("2.35")),   # zaokrąglenie „szkolne” (ROUND_HALF_UP)
    (1.005, Decimal("1.01")),     # float przez str, bez błędu reprezentacji
    (Decimal("0.004"), Decimal("0.00")),
])
def test_money_rounds_to_cents(value, expected):
    assert money(value) == expected
    assert money(value).as_tuple().exponent == -2


@pytest.mark.parametrize("value, expected", [
    (None, "NULL"),
    (True, "TRUE"),
    (False, "FALSE"),
    (42, "42"),
    (Decimal("12.50"), "12.50"),
    (date(2025, 1, 2), "'2025-01-02'"),
    (datetime(2025, 1, 2, 3, 4, 5, 678), "'2025-01-02 03:04:05'"),
    ("Kowalski", "'Kowalski'"),
    ("O'Brien", "'O''Brien'"),     # apostrof podwojony, a nie ucięty literał
    ("", "''"),
])
def test_sql_literal(value, expected):
    assert sql_literal(value) == expected


@pytest.mark.parametrize("value", [2.5, [1, 2], object()])
def test_sql_literal_rejects_unknown_types(value):
    with pytest.raises(TypeError):
        sql_literal(value)


def test_sql_insert_uses_table_columns_in_order():
    row = {"payment_id": 1, "rental_id": 2, "payment_date": datetime(2025, 1, 2, 10, 0),
           "amount": Decimal("10.00"), "method": "card", "type": "deposit",
           "_helper": "ignored"}
    sql = sql_insert("payments", [row])
    assert sql == (
        "INSERT INTO payments (payment_id, rental_id, payment_date, amount, method, type) VALUES\n"
        "  (1, 2, '2025-01-02 10:00:00', 10.00, 'card', 'deposit');\n"
    )


def test_sql_insert_writes_null_for_missing_keys():
    sql = sql_insert("customers", [{"customer_id": 1}])
    assert sql.count("NULL") == len(COLUMNS["customers"]) - 1


def test_sql_insert_splits_into_batches():
    rows = [{"customer_id": i} for i in range(1, 6)]
    sql = sql_insert("customers", rows, batch_size=2)
    assert sql.count("INSERT INTO customers") == 3
    assert sql.count("\n  (") == 5


def test_sql_insert_without_rows():
    assert sql_insert("customers", []) == "-- customers: brak danych\n"


@pytest.mark.parametrize("table", COLUMNS)
def test_sql_setval(table):
    sql = sql_setval(table)
    assert f"pg_get_serial_sequence('{table}', '{PRIMARY_KEYS[table]}')" in sql
    assert f"MAX({PRIMARY_KEYS[table]}) FROM {table}" in sql
