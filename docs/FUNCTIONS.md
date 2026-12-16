# Funkcje bazy danych

Definicje znajdują się w [`sql/04_functions.sql`](../sql/04_functions.sql).
Funkcje obliczają należności i zwracają raporty. Nie zapisują kar ani płatności
i nie zmieniają statusów sprzętu.

| Funkcja | Co robi |
| --- | --- |
| `calculate_penalty` | Oblicza karę za spóźniony zwrot jednej pozycji. |
| `rental_fee` | Oblicza opłatę za wypożyczenie. |
| `rental_deposit` | Oblicza kaucję za wypożyczenie. |
| `rental_summary` | Zwraca rozliczenie wypożyczenia i liczbę niezwróconych pozycji. |
| `available_equipment` | Wyszukuje dostępny sprzęt. |
| `overdue_rentals` | Wyszukuje niezwrócone wypożyczenia po terminie. |

## Uruchomienie

Przygotuj bazę `wypozyczalnia` według [instrukcji w README](../README.md#uruchomienie).
Do poniższych przykładów potrzebne są tabele z `sql/01_schema.sql` i dane
z `sql/02_data.sql`. Następnie w głównym katalogu projektu wykonaj:

```bash
psql -d wypozyczalnia -v ON_ERROR_STOP=1 -f sql/04_functions.sql
```

Plik można wczytać ponownie, żeby zaktualizować definicje funkcji.
Otwórz konsolę PostgreSQL:

```bash
psql -d wypozyczalnia
```

W tej konsoli możesz wykonywać zapytania `SELECT` z przykładów poniżej.

## `calculate_penalty`

Oblicza karę dla jednej pozycji wypożyczenia:

```text
kara = max(0, dzień zwrotu − termin zwrotu) × stawka dzienna × 1,5
```

| Argument | Typ | Znaczenie |
| --- | --- | --- |
| `p_daily_rate` | `numeric` | Stawka zapisana w `rental_items.daily_rate`. Musi być dodatnią, skończoną liczbą. |
| `p_due_date` | `date` | Termin z `rentals.due_date`. Jest wymagany. |
| `p_return_date` | `timestamp` | Chwila zwrotu z `rental_items.return_date`. `NULL` oznacza brak zwrotu. |

Wynik ma typ `numeric` i jest zaokrąglany do dwóch miejsc po przecinku.
Zwrot w terminie lub wcześniej daje `0`, a brak zwrotu daje `NULL`.
Opóźnienie liczymy według dat kalendarzowych:
zwrot w dniu terminu o 23:59 nie oznacza spóźnienia; zwrot następnego dnia o 00:00
oznacza jeden dzień opóźnienia. Typ `timestamp` nie zawiera strefy czasowej,
tak samo jak kolumny w schemacie.

```sql
SELECT public.calculate_penalty(
    100, DATE '2026-12-10', TIMESTAMP '2026-12-13 12:00:00'
);
-- 450.00
```

Brak stawki lub terminu wywołuje błąd `22004`. Stawka niedodatnia, `NaN`,
nieskończona stawka lub data wywołują błąd `22023`. Funkcja sprawdza
te argumenty również wtedy, gdy data zwrotu jest `NULL`.

## `rental_fee` i `rental_deposit`

Obie funkcje przyjmują identyfikator wypożyczenia (`p_rental_id integer`)
i zwracają kwotę typu `numeric` z dwoma miejscami po przecinku.

`rental_fee` zwraca sumę stawek nieanulowanych pozycji pomnożoną przez planowaną
liczbę dni (`due_date` minus dzień wypożyczenia). Używa stawek z `rental_items`.
Późniejsza zmiana cennika i wcześniejszy zwrot nie zmieniają tej kwoty.

`rental_deposit` zwraca sumę kaucji nieanulowanych pozycji. Jest to kaucja
za całe wypożyczenie, przed odjęciem kwot już zwróconych klientowi.

Przy anulowanym wypożyczeniu lub wypożyczeniu bez nieanulowanych pozycji
zwracają `0.00`. Brak wypożyczenia o podanym ID, także przy argumencie `NULL`,
wywołuje błąd `P0002`.

```sql
SELECT public.rental_fee(1), public.rental_deposit(1);
```

## `rental_summary`

```sql
SELECT * FROM public.rental_summary(1);
```

Przyjmuje `p_rental_id integer` i zwraca jeden wiersz rozliczenia:

| Kolumna | Typ | Znaczenie |
| --- | --- | --- |
| `rental_id` | `integer` | Identyfikator wypożyczenia. |
| `is_cancelled` | `boolean` | Czy całe wypożyczenie jest anulowane. |
| `active_items` | `bigint` | Liczba nieanulowanych pozycji, również już zwróconych. |
| `open_items` | `bigint` | Liczba nieanulowanych pozycji bez daty zwrotu. |
| `rental_fee` | `numeric` | Opłata za cały planowany okres. |
| `deposit` | `numeric` | Kaucja za nieanulowane pozycje, przed odjęciem zwrotów. |
| `penalty` | `numeric` | Suma kar zapisanych przy nieanulowanych pozycjach. |
| `rental_fee_paid` | `numeric` | Suma płatności `rental_fee`. |
| `deposit_paid` | `numeric` | Suma wpłaconych kaucji (`deposit`). |
| `deposit_refunded` | `numeric` | Suma kaucji zwróconych klientowi (`deposit_refund`). |
| `penalty_paid` | `numeric` | Suma płatności `penalty`. |

Kwoty mają dwa miejsca po przecinku. Brak płatności lub naliczonych kar daje
`0.00`. Funkcja sumuje zapisane kary; nie szacuje przyszłej kary za pozycje,
które nadal są u klienta. Częściowy zwrot zmniejsza `open_items`, ale nie zmniejsza
`active_items`, opłaty ani pierwotnej kaucji.

Dla anulowanego wypożyczenia liczby pozycji i należności wynoszą zero.
Kolumny płatności zawsze pokazują faktyczne wpisy w `payments`, także jeśli
wypożyczenie zostało anulowane. Brak wypożyczenia, również przy ID `NULL`,
wywołuje błąd `P0002`.

Kwota kaucji nadal przechowywana przez wypożyczalnię to
`deposit_paid - deposit_refunded`. `deposit_refunded` jest dodatnią kwotą wypłaty
klientowi. Opłaty i kary są wykazane osobno od kaucji.

## `available_equipment`

Przyjmuje kategorię sprzętu (`p_category text`) i zwraca egzemplarze ze statusem
`available`. Brak argumentu lub `NULL` oznacza wszystkie kategorie.
Nieznana kategoria daje pusty wynik.

```sql
SELECT * FROM public.available_equipment();
SELECT * FROM public.available_equipment('laptop');
```

Wynik zawiera `equipment_id` (`integer`), `name`, `category`, `manufacturer`,
`serial_number` (pola `varchar`) oraz `daily_rate` i `deposit` (`numeric`).
Wiersze są uporządkowane według kategorii, producenta, modelu i ID egzemplarza.
Dostępność wynika z bieżącego statusu sprzętu.

## `overdue_rentals`

Przyjmuje datę, na którą liczymy opóźnienie (`p_as_of date`). Bez argumentu
używa dzisiejszej daty (`DEFAULT CURRENT_DATE`). Zwraca nieanulowane wypożyczenia,
które mają przynajmniej jedną nieanulowaną pozycję bez daty zwrotu i termin
wcześniejszy niż `p_as_of`.

```sql
SELECT * FROM public.overdue_rentals();
SELECT * FROM public.overdue_rentals(DATE '2026-11-26');
```

Drugie wywołanie odtwarza Q4 z [`examples.md`](examples.md): dla danych generatora
zwraca 10 wypożyczeń. Wynik zawiera:

| Kolumna | Typ | Znaczenie |
| --- | --- | --- |
| `rental_id` | `integer` | Identyfikator wypożyczenia. |
| `customer_id` | `integer` | Identyfikator klienta. |
| `customer_name` | `text` | Imię i nazwisko klienta. |
| `phone_number` | `varchar` | Telefon klienta. |
| `due_date` | `date` | Termin zwrotu. |
| `days_overdue` | `integer` | Liczba dni od terminu do `p_as_of`. |
| `open_items` | `bigint` | Liczba nieanulowanych pozycji nadal u klienta. |

Największe opóźnienia są wyświetlane jako pierwsze; przy remisie decyduje ID
wypożyczenia. Termin przypadający na `p_as_of` nie jest jeszcze przekroczony.
Jawne `NULL` wywołuje błąd `22004`, a nieskończona data błąd `22023`.

Parametr daty służy obliczeniu opóźnienia. Raport odczytuje bieżące daty zwrotu
w bazie, więc nie odtwarza historii pozycji, które zostały już zwrócone.

## Testy

Po wczytaniu schematu, danych i funkcji uruchom w głównym katalogu projektu:

```bash
psql -d wypozyczalnia -v ON_ERROR_STOP=1 -f tests/sql/test_functions.sql
```

Testy sprawdzają naliczanie kar, rozliczenia częściowych zwrotów i anulowań,
dostępność sprzętu, raport przetrzymań oraz błędne argumenty. Porównują też
wyniki funkcji z danymi generatora. Rekordy tworzone przez testy są wycofywane
przez `ROLLBACK`, a sekwencje tabel pozostają bez zmian.

Ten zestaw testów uruchamiaj przed dodaniem triggerów: sam ustawia statusy
sprzętu i kary w rekordach testowych.
