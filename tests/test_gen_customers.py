"""Testy klientów."""

import re
from datetime import date

import pytest

from common import BUSINESS_START, COLUMNS, TODAY, reset_random
from gen_customers import BUSINESS_SHARE, _email, generate_customers

TEXT_LIMITS = {"first_name": 50, "last_name": 50, "address": 200, "phone_number": 20, "email": 100}
PHONE_RE = re.compile(r"\+?\d{9,15}")  # reguła z docs/SCHEMA.md
EMAIL_RE = re.compile(r"[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}", re.IGNORECASE)
NIP_WEIGHTS = (6, 5, 7, 2, 3, 4, 5, 6, 7)


def nip_is_valid(nip: str) -> bool:
    """10 cyfr i poprawna cyfra kontrolna (suma ważona mod 11)."""
    if not re.fullmatch(r"\d{10}", nip):
        return False
    checksum = sum(int(digit) * weight for digit, weight in zip(nip, NIP_WEIGHTS)) % 11
    return checksum == int(nip[9])


@pytest.fixture
def customers():
    return generate_customers(200)


@pytest.mark.parametrize("nip, valid", [
    ("5260250274", True),    # przykładowy poprawny NIP
    ("5260250275", False),   # zła cyfra kontrolna
    ("526025027", False),    # za krótki
    ("526-025-02-74", False),
])
def test_nip_checker(nip, valid):
    assert nip_is_valid(nip) is valid


def test_rows_match_database_contract(customers):
    assert len(customers) == 200
    for c in customers:
        assert set(c) == set(COLUMNS["customers"]), c["customer_id"]
        for field, limit in TEXT_LIMITS.items():
            assert isinstance(c[field], str), (c["customer_id"], field)
            assert 0 < len(c[field].strip()) <= limit, (c["customer_id"], field)
        assert type(c["registration_date"]) is date, c["customer_id"]


def test_ids_follow_registration_date(customers):
    assert [c["customer_id"] for c in customers] == list(range(1, 201))
    dates = [c["registration_date"] for c in customers]
    assert dates == sorted(dates)


def test_customers_register_during_business_lifetime(customers):
    assert all(BUSINESS_START <= c["registration_date"] <= TODAY for c in customers)


def test_phone_numbers(customers):
    phones = [c["phone_number"] for c in customers]
    assert all(PHONE_RE.fullmatch(p) for p in phones)
    assert all(re.fullmatch(r"(\+48)?\d{9}", p) for p in phones)
    assert any(p.startswith("+48") for p in phones)      # oba formaty występują
    assert any(not p.startswith("+") for p in phones)


def test_emails_are_valid_ascii_and_unique(customers):
    emails = [c["email"] for c in customers]
    assert all(EMAIL_RE.fullmatch(e) and e.isascii() for e in emails)
    assert len({e.lower() for e in emails}) == len(emails)


def test_business_customers_have_valid_unique_nip(customers):
    nips = [c["nip"] for c in customers if c["nip"] is not None]
    assert BUSINESS_SHARE / 2 < len(nips) / len(customers) < BUSINESS_SHARE * 2
    assert all(nip_is_valid(nip) for nip in nips)
    assert len(set(nips)) == len(nips)


def test_emails_and_nips_stay_unique_for_many_customers():
    many = generate_customers(2000)
    emails = [c["email"].lower() for c in many]
    nips = [c["nip"] for c in many if c["nip"] is not None]
    assert len(set(emails)) == len(emails)
    assert len(set(nips)) == len(nips)


def test_email_collision_gets_numeric_suffix():
    # przy tym samym stanie losowania _email wybiera ten sam adres, więc drugi musi dostać sufiks
    used: set[str] = set()
    first = _email("Józef", "Żółć", False, used)
    reset_random()
    second = _email("Józef", "Żółć", False, used)
    assert first != second
    assert re.fullmatch(re.escape(first.split("@")[0]) + r"\d{1,3}@" + re.escape(first.split("@")[1]), second)
    assert used == {first, second}


def test_zero_customers():
    assert generate_customers(0) == []


def test_same_seed_reproduces_entire_dataset():
    first = generate_customers(200)
    reset_random()
    assert generate_customers(200) == first
