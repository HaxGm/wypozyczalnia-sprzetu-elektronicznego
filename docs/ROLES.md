# Role

Definicje znajdują się w [`sql/05_roles.sql`](../sql/05_roles.sql).

| Rola | Dla kogo | Do czego służy |
| --- | --- | --- |
| `rental_manager` | kierownik | Pełna praca na danych, w tym cennik i usuwanie. |
| `rental_employee` | pracownik | Obsługa klienta: wypożyczenia, zwroty, płatności. |
| `rental_analyst` | analityk | Odczyt danych do raportów, bez danych osobowych. |

## Uruchomienie

```bash
psql -d wypozyczalnia -v ON_ERROR_STOP=1 -f sql/05_roles.sql
psql -d wypozyczalnia -v ON_ERROR_STOP=1 -f tests/sql/test_roles.sql
```

Plik wczytuje się po `sql/04_triggers.sql`, bo nadaje prawa do istniejących tabel i funkcji.
Można go wczytywać wielokrotnie. Po ponownym uruchomieniu `sql/01_schema.sql` trzeba go
wczytać jeszcze raz: role zostają na serwerze, ale uprawnienia znikają razem z tabelami.

## Uprawnienia do tabel

| Tabela | `rental_manager` | `rental_employee` | `rental_analyst` |
| --- | --- | --- | --- |
| `customers` | wszystko | odczyt, dodawanie, zmiana danych klienta | odczyt `customer_id` i `registration_date` |
| `equipment` | wszystko | odczyt, zmiana `status` | odczyt |
| `rentals` | wszystko | odczyt, dodawanie, zmiana `due_date` i `is_cancelled` | odczyt |
| `rental_items` | wszystko | odczyt, dodawanie, zmiana `return_date`, `return_notes`, `is_cancelled` i `penalty` | odczyt |
| `payments` | wszystko | odczyt, dodawanie | odczyt |

„Wszystko” oznacza `SELECT`, `INSERT`, `UPDATE` i `DELETE`. Żadna z ról nie może zmieniać
struktury bazy, np. usunąć tabeli.

## Uprawnienia do funkcji

PostgreSQL domyślnie pozwala każdemu wywołać każdą funkcję, dlatego skrypt najpierw odbiera
to prawo (`REVOKE ... FROM PUBLIC`). Kierownik i pracownik mogą wywołać wszystkie funkcje.
Analityk nie może wywołać `overdue_rentals`, bo zwraca ona nazwiska i telefony klientów.

## Dlaczego pracownik może zmieniać `status` i `penalty`

Triggery działają z prawami osoby, która wywołała zmianę:

- dodanie i zwrot pozycji zmienia `equipment.status`,
- zmiana `rentals.due_date` przelicza `rental_items.penalty`.

Bez tych praw pracownik nie mógłby wypożyczyć sprzętu ani zmienić terminu po częściowym zwrocie.
Danych nadal pilnują triggery: ręcznie wpisana kara jest nadpisywana wyliczoną,
a statusu `rented` nie da się ustawić ręcznie.

## Przykład

Role mają `NOLOGIN`, więc są grupami uprawnień, a nie kontami. Superużytkownik może
wcielić się w rolę przez `SET ROLE`:

```sql
SET ROLE rental_employee;
SELECT count(*) FROM rentals;                -- działa
DELETE FROM payments WHERE payment_id = 1;   -- ERROR: permission denied for table payments
RESET ROLE;
```

## Testy

`tests/sql/test_roles.sql` uruchamia się jako superużytkownik. Sprawdza, że każda rola może
wykonać swoją pracę, a zabronione operacje kończą się błędem braku uprawnień.
Rekordy testowe są wycofywane przez `ROLLBACK`.
