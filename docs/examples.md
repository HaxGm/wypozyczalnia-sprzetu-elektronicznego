# Wyniki zapytań sprawdzających — `tests/sql/test_queries.sql`

**Wypożyczalnia sprzętu elektronicznego: zapytania sprawdzające działanie bazy (etap 03.12).**

Uruchomienie (po załadowaniu 01_schema.sql i 02_data.sql):
```powershell
psql -d wypozyczalnia -a -f tests/sql/test_queries.sql > docs/examples.txt 2>&1
```

"Dzisiaj" w danych to 26.11.2026 (stała TODAY z generatora),
dlatego zamiast CURRENT_DATE używamy DATE '2026-11-26'.

Data zwrotu jest zapisywana osobno dla każdej pozycji
(rental_items.return_date). Wypożyczenie jest w toku, dopóki któraś
jego nieanulowana pozycja ma return_date = NULL.

## Podsumowanie

| Test | Opis | Wynik |
|---|---|---|
| [Q1](#q1) | Liczba rekordów w tabelach | 5 wierszy |
| [Q2](#q2) | Ten sam egzemplarz wypożyczony dwa razy jednocześnie | 0 wierszy |
| [Q3](#q3) | ON DELETE RESTRICT: usunięcie klienta, który ma wypożyczenia | ERROR (oczekiwany) |
| [Q4](#q4) | Wypożyczenia w toku po terminie: kto przetrzymuje sprzęt | 10 wierszy |
| [Q5](#q5) | Przychód miesięcznie: opłaty za wypożyczenie i kary | 25 wierszy |
| [Q6](#q6) | Liczba pozycji i przychód wg kategorii sprzętu | 5 wierszy |
| [Q7](#q7) | TOP 5 najczęściej wypożyczanych modeli | 5 wierszy |
| [Q8](#q8) | TOP 10 klientów wg wydanej kwoty (opłaty + kary, bez kaucji) | 10 wierszy |
| [Q9](#q9) | Klienci firmowi i prywatni: liczba klientów i wypożyczeń | 2 wiersze |
| [Q10](#q10) | Aktualny stan sprzętu wg kategorii | 5 wierszy |

---

<a id="q1"></a>

## Q1. Liczba rekordów w tabelach

**Oczekiwane:** customers 200, equipment 150, rentals 1000, rental_items 1724, payments 3038

```sql
SELECT 'customers' AS tabela, count(*) FROM customers
UNION ALL SELECT 'equipment', count(*) FROM equipment
UNION ALL SELECT 'rentals', count(*) FROM rentals
UNION ALL SELECT 'rental_items', count(*) FROM rental_items
UNION ALL SELECT 'payments', count(*) FROM payments;
```

**Wynik:**

```text
    tabela    | count 
--------------+-------
 customers    |   200
 equipment    |   150
 rentals      |  1000
 rental_items |  1724
 payments     |  3038
(5 rows)
```

---

<a id="q2"></a>

## Q2. Ten sam egzemplarz wypożyczony dwa razy jednocześnie

(okres pozycji: od wypożyczenia do zwrotu TEJ pozycji)

**Oczekiwane:** 0 wierszy

```sql
WITH s AS (
    SELECT ri.equipment_id, r.rental_id,
           tsrange(r.rental_date, COALESCE(ri.return_date, 'infinity'), '[)') AS okres
    FROM rental_items ri
    JOIN rentals r USING (rental_id)
    WHERE NOT ri.is_cancelled AND NOT r.is_cancelled
)
SELECT a.equipment_id, a.rental_id AS wypozyczenie_1, b.rental_id AS wypozyczenie_2
FROM s a
JOIN s b ON a.equipment_id = b.equipment_id
        AND a.rental_id < b.rental_id
        AND a.okres && b.okres;
```

**Wynik:**

```text
 equipment_id | wypozyczenie_1 | wypozyczenie_2 
--------------+----------------+----------------
(0 rows)
```

---

<a id="q3"></a>

## Q3. ON DELETE RESTRICT: usunięcie klienta, który ma wypożyczenia

**Oczekiwane:** ERROR: update or delete ... violates foreign key constraint

```sql
BEGIN;
DELETE FROM customers WHERE customer_id = (SELECT min(customer_id) FROM rentals);
```

**Wynik:**

```text
psql:tests/sql/test_queries.sql:39: ERROR:  update or delete on table "customers" violates RESTRICT setting of foreign key constraint "rentals_customer_id_fkey" on table "rentals"
DETAIL:  Key (customer_id)=(1) is referenced from table "rentals".
```

```sql
ROLLBACK;
```

---

<a id="q4"></a>

## Q4. Wypożyczenia w toku po terminie: kto przetrzymuje sprzęt

(liczymy tylko pozycje, które jeszcze nie wróciły)

```sql
SELECT r.rental_id,
       c.first_name || ' ' || c.last_name AS klient,
       c.phone_number,
       r.due_date,
       DATE '2026-11-26' - r.due_date AS dni_po_terminie,
       count(*) AS niezwrocone_pozycje
FROM rentals r
JOIN customers c USING (customer_id)
JOIN rental_items ri USING (rental_id)
WHERE ri.return_date IS NULL
  AND NOT ri.is_cancelled
  AND NOT r.is_cancelled
  AND r.due_date < DATE '2026-11-26'
GROUP BY r.rental_id, c.customer_id
ORDER BY dni_po_terminie DESC;
```

**Wynik:**

```text
 rental_id |     klient      | phone_number |  due_date  | dni_po_terminie | niezwrocone_pozycje 
-----------+-----------------+--------------+------------+-----------------+---------------------
       926 | Marianna Doktór | 663250793    | 2026-10-19 |              38 |                   2
       932 | Norbert Kordus  | 663682022    | 2026-10-19 |              38 |                   1
       946 | Jan Fularczyk   | 781086427    | 2026-10-26 |              31 |                   3
       950 | Mieszko Padło   | 227662542    | 2026-10-27 |              30 |                   1
       967 | Apolonia Thiel  | +48512622136 | 2026-11-06 |              20 |                   1
       969 | Elżbieta Rogacz | +48573925962 | 2026-11-09 |              17 |                   1
       976 | Emil Wziątek    | 792146256    | 2026-11-10 |              16 |                   1
       983 | Igor Czerepak   | 660851786    | 2026-11-18 |               8 |                   1
       991 | Błażej Reich    | +48663613129 | 2026-11-20 |               6 |                   4
       992 | Anastazja Zawal | 787589367    | 2026-11-21 |               5 |                   1
(10 rows)
```

---

<a id="q5"></a>

## Q5. Przychód miesięcznie: opłaty za wypożyczenie i kary

```sql
SELECT to_char(date_trunc('month', payment_date), 'YYYY-MM') AS miesiac,
       sum(amount) FILTER (WHERE type = 'rental_fee') AS oplaty,
       sum(amount) FILTER (WHERE type = 'penalty')    AS kary
FROM payments
GROUP BY 1
ORDER BY 1;
```

**Wynik:**

```text
 miesiac |  oplaty  |   kary   
---------+----------+----------
 2024-11 |  5395.00 |   202.50
 2024-12 | 31305.00 |  9180.00
 2025-01 | 27525.00 | 14092.50
 2025-02 | 26990.00 |  5235.00
 2025-03 | 27985.00 |  9900.00
 2025-04 | 23385.00 |  7777.50
 2025-05 | 43390.00 |  8235.00
 2025-06 | 17975.00 |  4567.50
 2025-07 | 33000.00 | 10477.50
 2025-08 | 37800.00 |  8190.00
 2025-09 | 25250.00 |  7350.00
 2025-10 | 31450.00 |  7657.50
 2025-11 | 27410.00 |  5317.50
 2025-12 | 36895.00 |  8842.50
 2026-01 | 27505.00 |   270.00
 2026-02 | 26740.00 | 15712.50
 2026-03 | 19900.00 |   555.00
 2026-04 | 35355.00 |  4342.50
 2026-05 | 24640.00 | 17182.50
 2026-06 | 21840.00 |  9870.00
 2026-07 | 25805.00 |  9195.00
 2026-08 | 29030.00 |  8010.00
 2026-09 | 20810.00 |  9907.50
 2026-10 | 41580.00 |  6937.50
 2026-11 | 22305.00 | 10440.00
(25 rows)
```

---

<a id="q6"></a>

## Q6. Liczba pozycji i przychód wg kategorii sprzętu

```sql
SELECT e.category AS kategoria,
       count(*) AS pozycje,
       sum(ri.daily_rate * (r.due_date - r.rental_date::date)) AS przychod
FROM rental_items ri
JOIN rentals r USING (rental_id)
JOIN equipment e USING (equipment_id)
WHERE NOT ri.is_cancelled AND NOT r.is_cancelled
GROUP BY e.category
ORDER BY przychod DESC;
```

**Wynik:**

```text
 kategoria | pozycje | przychod  
-----------+---------+-----------
 drone     |     277 | 223640.00
 camera    |     343 | 192970.00
 projector |     324 | 125305.00
 laptop    |     326 |  95300.00
 console   |     316 |  54050.00
(5 rows)
```

---

<a id="q7"></a>

## Q7. TOP 5 najczęściej wypożyczanych modeli

```sql
SELECT e.manufacturer AS producent, e.name AS model, count(*) AS ile_razy
FROM rental_items ri
JOIN equipment e USING (equipment_id)
WHERE NOT ri.is_cancelled
GROUP BY e.manufacturer, e.name
ORDER BY ile_razy DESC
LIMIT 5;
```

**Wynik:**

```text
 producent |           model            | ile_razy 
-----------+----------------------------+----------
 Nintendo  | Switch OLED                |      138
 Epson     | EF-12                      |      136
 Canon     | EOS R6                     |      129
 Lenovo    | ThinkPad T14 Gen 2 (Intel) |      119
 BenQ      | TH685                      |      117
(5 rows)
```

---

<a id="q8"></a>

## Q8. TOP 10 klientów wg wydanej kwoty (opłaty + kary, bez kaucji)

```sql
SELECT c.customer_id,
       c.first_name || ' ' || c.last_name AS klient,
       CASE WHEN c.nip IS NULL THEN 'prywatny' ELSE 'firma' END AS typ,
       sum(p.amount) AS wydane
FROM payments p
JOIN rentals r USING (rental_id)
JOIN customers c USING (customer_id)
WHERE p.type IN ('rental_fee', 'penalty')
GROUP BY c.customer_id
ORDER BY wydane DESC
LIMIT 10;
```

**Wynik:**

```text
 customer_id |       klient        |   typ    |  wydane  
-------------+---------------------+----------+----------
           1 | Melania Wojsa       | prywatny | 34810.00
           2 | Adam Wypchło        | prywatny | 22845.00
           3 | Artur Nazarko       | prywatny | 21365.00
          21 | Piotr Rusnak        | prywatny | 20690.00
           8 | Krystyna Koczara    | firma    | 19905.00
           6 | Sara Flaga          | firma    | 18272.50
          10 | Krzysztof Majerczyk | prywatny | 17910.00
          13 | Kazimierz Piwowarek | prywatny | 17400.00
           4 | Natan Mironiuk      | firma    | 16895.00
          66 | Norbert Kordus      | prywatny | 16277.50
(10 rows)
```

---

<a id="q9"></a>

## Q9. Klienci firmowi i prywatni: liczba klientów i wypożyczeń

```sql
SELECT CASE WHEN c.nip IS NULL THEN 'prywatni' ELSE 'firmy' END AS grupa,
       count(DISTINCT c.customer_id) AS klienci,
       count(r.rental_id) AS wypozyczenia
FROM customers c
LEFT JOIN rentals r USING (customer_id)
GROUP BY 1;
```

**Wynik:**

```text
  grupa   | klienci | wypozyczenia 
----------+---------+--------------
 firmy    |      40 |          213
 prywatni |     160 |          787
(2 rows)
```

---

<a id="q10"></a>

## Q10. Aktualny stan sprzętu wg kategorii

```sql
SELECT category AS kategoria,
       count(*) FILTER (WHERE status = 'available')   AS dostepne,
       count(*) FILTER (WHERE status = 'rented')      AS wypozyczone,
       count(*) FILTER (WHERE status = 'maintenance') AS serwis,
       count(*) FILTER (WHERE status = 'retired')     AS wycofane
FROM equipment
GROUP BY category
ORDER BY category;
```

**Wynik:**

```text
 kategoria | dostepne | wypozyczone | serwis | wycofane 
-----------+----------+-------------+--------+----------
 camera    |       19 |           8 |      1 |        2
 console   |       25 |           4 |      0 |        1
 drone     |       26 |           3 |      1 |        0
 laptop    |       24 |           2 |      3 |        1
 projector |       24 |           3 |      2 |        1
(5 rows)
```
