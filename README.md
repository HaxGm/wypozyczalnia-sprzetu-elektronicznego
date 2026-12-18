# Wypożyczalnia sprzętu elektronicznego

Baza danych PostgreSQL dla firmy, która wypożycza laptopy, aparaty, projektory, konsole i drony
klientom prywatnym i firmom. Baza pozwala śledzić, kto ma jaki sprzęt i do kiedy, co jest
przetrzymane po terminie, ile klient zapłacił i ile kaucji trzeba mu zwrócić.

Jak to jest rozwiązane:

- **Jeden rekord w `equipment` to jeden fizyczny egzemplarz** z numerem seryjnym, więc wiadomo,
  który konkretnie egzemplarz jest u klienta, w serwisie albo wycofany.
- **Wypożyczenie (`rentals`) może obejmować kilka egzemplarzy (`rental_items`)**, a każdy z nich
  może wrócić w innym dniu. Data zwrotu i kara za spóźnienie są zapisywane osobno dla każdej pozycji.
- **Stawka i kaucja są kopiowane do pozycji w chwili wypożyczenia**, więc późniejsza zmiana
  cennika nie zmienia rozliczenia starych wypożyczeń.
- **Płatności (`payments`)** rejestrują opłatę, kaucję, zwrot kaucji i karę jako osobne wpisy.
- **Dane testowe** (dwa lata działalności, 200 klientów, 150 egzemplarzy, 1000 wypożyczeń)
  generują skrypty w Pythonie. Generator jest deterministyczny, więc każde uruchomienie daje te same dane.

![Diagram ERD](docs/schema.svg)

Opis tabel i kolumn: [docs/SCHEMA.md](docs/SCHEMA.md). Zasady generowania danych: [docs/DATA.md](docs/DATA.md).
Funkcje, przykłady wywołań i testy SQL: [docs/FUNCTIONS.md](docs/FUNCTIONS.md).
Triggery i reguły, których pilnują: [docs/TRIGGERS.md](docs/TRIGGERS.md).
Role i ich uprawnienia: [docs/ROLES.md](docs/ROLES.md).

## Uruchomienie

Wymagania: Python 3.10 lub nowszy oraz PostgreSQL (sprawdzone na wersji 18).

```bash
# środowisko i zależności (Windows: .venv\Scripts\activate)
python -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt

# testy generatorów
python -m pytest

# ponowne wygenerowanie sql/02_data.sql (opcjonalne, plik jest w repozytorium)
python scripts/generate_data.py

# utworzenie bazy i wczytanie danych
createdb wypozyczalnia
psql -d wypozyczalnia -v ON_ERROR_STOP=1 -f sql/01_schema.sql
psql -d wypozyczalnia -v ON_ERROR_STOP=1 -f sql/02_data.sql

# funkcje, triggery i role (po danych)
psql -d wypozyczalnia -v ON_ERROR_STOP=1 -f sql/03_functions.sql
psql -d wypozyczalnia -v ON_ERROR_STOP=1 -f sql/04_triggers.sql
psql -d wypozyczalnia -v ON_ERROR_STOP=1 -f sql/05_roles.sql

# testy SQL
psql -d wypozyczalnia -v ON_ERROR_STOP=1 -f tests/sql/test_functions.sql
psql -d wypozyczalnia -v ON_ERROR_STOP=1 -f tests/sql/test_triggers.sql
psql -d wypozyczalnia -v ON_ERROR_STOP=1 -f tests/sql/test_roles.sql
```

- Do samego wczytania danych Python nie jest potrzebny, bo `sql/02_data.sql` jest w repozytorium.
- `sql/01_schema.sql` najpierw usuwa istniejące tabele i typy, więc można go uruchamiać wielokrotnie.
