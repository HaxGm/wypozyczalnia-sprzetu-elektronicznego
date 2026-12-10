-- =====================================================================
-- Wypożyczalnia sprzętu elektronicznego: zapytania sprawdzające
-- działanie bazy (etap 03.12).
--
-- Uruchomienie (po załadowaniu 01_schema.sql i 02_data.sql):
--   psql -d wypozyczalnia -a -f sql/03_queries.sql > docs/03_results.txt 2>&1
--
-- "Dzisiaj" w danych to 26.11.2026 (stała TODAY z generatora),
-- dlatego zamiast CURRENT_DATE używamy DATE '2026-11-26'.
--
-- Data zwrotu jest zapisywana osobno dla każdej pozycji
-- (rental_items.return_date). Wypożyczenie jest w toku, dopóki któraś
-- jego nieanulowana pozycja ma return_date = NULL.
-- =====================================================================


-- Q1. Liczba rekordów w tabelach
--     Oczekiwane: customers 200, equipment 150, rentals 1000,
--                 rental_items 1724, payments 3038
SELECT 'customers' AS tabela, count(*) FROM customers
UNION ALL SELECT 'equipment', count(*) FROM equipment
UNION ALL SELECT 'rentals', count(*) FROM rentals
UNION ALL SELECT 'rental_items', count(*) FROM rental_items
UNION ALL SELECT 'payments', count(*) FROM payments;

-- Q2. Ten sam egzemplarz wypożyczony dwa razy jednocześnie
--     (okres pozycji: od wypożyczenia do zwrotu TEJ pozycji)
--     Oczekiwane: 0 wierszy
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


-- Q3. ON DELETE RESTRICT: usunięcie klienta, który ma wypożyczenia
--     Oczekiwane: ERROR: update or delete ... violates foreign key constraint
BEGIN;
DELETE FROM customers WHERE customer_id = (SELECT min(customer_id) FROM rentals);
ROLLBACK;

-- Q4. Wypożyczenia w toku po terminie: kto przetrzymuje sprzęt
--     (liczymy tylko pozycje, które jeszcze nie wróciły)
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

-- Q5. Przychód miesięcznie: opłaty za wypożyczenie i kary
SELECT to_char(date_trunc('month', payment_date), 'YYYY-MM') AS miesiac,
       sum(amount) FILTER (WHERE type = 'rental_fee') AS oplaty,
       sum(amount) FILTER (WHERE type = 'penalty')    AS kary
FROM payments
GROUP BY 1
ORDER BY 1;

-- Q6. Liczba pozycji i przychód wg kategorii sprzętu
SELECT e.category AS kategoria,
       count(*) AS pozycje,
       sum(ri.daily_rate * (r.due_date - r.rental_date::date)) AS przychod
FROM rental_items ri
JOIN rentals r USING (rental_id)
JOIN equipment e USING (equipment_id)
WHERE NOT ri.is_cancelled AND NOT r.is_cancelled
GROUP BY e.category
ORDER BY przychod DESC;

-- Q7. TOP 5 najczęściej wypożyczanych modeli
SELECT e.manufacturer AS producent, e.name AS model, count(*) AS ile_razy
FROM rental_items ri
JOIN equipment e USING (equipment_id)
WHERE NOT ri.is_cancelled
GROUP BY e.manufacturer, e.name
ORDER BY ile_razy DESC
LIMIT 5;

-- Q8. TOP 10 klientów wg wydanej kwoty (opłaty + kary, bez kaucji)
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

-- Q9. Klienci firmowi i prywatni: liczba klientów i wypożyczeń
SELECT CASE WHEN c.nip IS NULL THEN 'prywatni' ELSE 'firmy' END AS grupa,
       count(DISTINCT c.customer_id) AS klienci,
       count(r.rental_id) AS wypozyczenia
FROM customers c
LEFT JOIN rentals r USING (customer_id)
GROUP BY 1;

-- Q10. Aktualny stan sprzętu wg kategorii
SELECT category AS kategoria,
       count(*) FILTER (WHERE status = 'available')   AS dostepne,
       count(*) FILTER (WHERE status = 'rented')      AS wypozyczone,
       count(*) FILTER (WHERE status = 'maintenance') AS serwis,
       count(*) FILTER (WHERE status = 'retired')     AS wycofane
FROM equipment
GROUP BY category
ORDER BY category;

