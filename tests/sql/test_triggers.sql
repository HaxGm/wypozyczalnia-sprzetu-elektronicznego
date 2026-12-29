-- Testy po wczytaniu 01_schema.sql, 02_data.sql, 03_functions.sql i 04_triggers.sql.
-- psql -d wypozyczalnia -v ON_ERROR_STOP=1 -f tests/sql/test_triggers.sql
-- Rekordy testowe mają ujemne ID, więc nie przesuwają sekwencji tabel.

\set ON_ERROR_STOP on
BEGIN;
SET LOCAL plpgsql.check_asserts = on;

-- Wykonuje polecenie i sprawdza, że trigger je odrzucił z podanym fragmentem komunikatu.
CREATE FUNCTION pg_temp.expect_error(p_sql text, p_message text)
RETURNS void
LANGUAGE plpgsql
AS $$
BEGIN
    BEGIN
        EXECUTE p_sql;
    EXCEPTION WHEN OTHERS THEN
        IF SQLSTATE <> '23514' OR strpos(SQLERRM, p_message) = 0 THEN
            RAISE EXCEPTION 'Oczekiwano błędu "%", otrzymano % %', p_message, SQLSTATE, SQLERRM;
        END IF;
        RETURN;
    END;
    RAISE EXCEPTION 'Oczekiwano błędu "%", a polecenie się wykonało: %', p_message, p_sql;
END;
$$;

DO $$
BEGIN
    ASSERT (SELECT count(*) FROM pg_trigger
            WHERE NOT tgisinternal
              AND tgname IN ('rentals_check', 'rentals_propagate', 'rental_items_check',
                             'rental_items_equipment_status', 'equipment_check',
                             'payments_check')) = 6,
        'Najpierw wczytaj sql/04_triggers.sql.';

    -- Dane generatora spełniają reguły pilnowane przez triggery.
    ASSERT NOT EXISTS (
        SELECT 1 FROM public.equipment AS e
        WHERE (e.status = 'rented') <> EXISTS (
            SELECT 1 FROM public.rental_items AS ri
            WHERE ri.equipment_id = e.equipment_id
              AND NOT ri.is_cancelled AND ri.return_date IS NULL)
    ), 'Status rented powinien mieć dokładnie sprzęt z otwartą pozycją.';
    ASSERT NOT EXISTS (
        SELECT 1 FROM public.rental_items AS ri
        JOIN public.rentals AS r USING (rental_id)
        WHERE r.is_cancelled AND NOT ri.is_cancelled
    ), 'Anulowane wypożyczenie powinno mieć tylko anulowane pozycje.';
    ASSERT NOT EXISTS (
        SELECT 1 FROM public.rentals AS r
        JOIN public.customers AS c USING (customer_id)
        WHERE r.rental_date::date < c.registration_date
    ), 'Wypożyczenie nie może poprzedzać rejestracji klienta.';
    ASSERT NOT EXISTS (
        SELECT 1 FROM public.payments AS p
        JOIN public.rentals AS r USING (rental_id)
        WHERE r.is_cancelled OR p.payment_date < r.rental_date
    ), 'Płatności dotyczą nieanulowanych wypożyczeń i nie poprzedzają ich.';
END;
$$;
\echo 'OK: dane generatora spełniają reguły triggerów'

INSERT INTO public.customers (
    customer_id, first_name, last_name, address, phone_number, email, registration_date
) VALUES (
    -900001, 'Jan', 'Testowy', 'Adres testowy 1', '123456789',
    'triggers-test@example.invalid', DATE '2025-01-01'
);

INSERT INTO public.equipment (
    equipment_id, name, category, manufacturer, serial_number,
    daily_rate, deposit, status, purchase_date
) VALUES
    (-900001, 'Test 1', '__triggers_test__', 'Test', 'TRIGGERS-TEST-1', 100, 300, 'available', '2024-01-01'),
    (-900002, 'Test 2', '__triggers_test__', 'Test', 'TRIGGERS-TEST-2', 50, 0, 'available', '2024-01-01'),
    (-900003, 'Test 3', '__triggers_test__', 'Test', 'TRIGGERS-TEST-3', 10, 0, 'maintenance', '2024-01-01'),
    (-900004, 'Test 4', '__triggers_test__', 'Test', 'TRIGGERS-TEST-4', 10, 0, 'retired', '2024-01-01'),
    (-900005, 'Test 5', '__triggers_test__', 'Test', 'TRIGGERS-TEST-5', 10, 0, 'available', '2026-12-10'),
    (-900006, 'Test 6', '__triggers_test__', 'Test', 'TRIGGERS-TEST-6', 20, 100, 'available', '2024-01-01'),
    (-900007, 'Test 7', '__triggers_test__', 'Test', 'TRIGGERS-TEST-7', 30, 0, 'available', '2024-01-01'),
    (-900008, 'Test 8', '__triggers_test__', 'Test', 'TRIGGERS-TEST-8', 40, 0, 'available', '2024-01-01');

DO $$
BEGIN
    PERFORM pg_temp.expect_error($q$
        INSERT INTO public.rentals (rental_id, customer_id, rental_date, due_date)
        VALUES (-900099, -900001, '2024-12-31 10:00', '2025-01-02')
    $q$, 'nie był zarejestrowany');
    PERFORM pg_temp.expect_error($q$
        INSERT INTO public.equipment (equipment_id, name, category, manufacturer, serial_number, daily_rate, status, purchase_date)
        VALUES (-900099, 'X', '__triggers_test__', 'Test', 'TRIGGERS-TEST-X', 1, 'rented', '2024-01-01')
    $q$, 'Status rented nadawany');
END;
$$;
\echo 'OK: rejestracja klienta i status nowego sprzętu'

INSERT INTO public.rentals (rental_id, customer_id, rental_date, due_date)
VALUES
    (-900001, -900001, '2026-12-10 10:00', '2026-12-13'),
    (-900002, -900001, '2026-12-10 10:00', '2026-12-13'),
    (-900003, -900001, '2026-12-01 10:00', '2026-12-05'),
    (-900004, -900001, '2026-12-06 10:00', '2026-12-07'),
    (-900005, -900001, '2026-12-08 10:00', '2026-12-09');

-- Stawka i kaucja pochodzą z cennika, nawet jeśli podano inne.
INSERT INTO public.rental_items (rental_item_id, rental_id, equipment_id, daily_rate, deposit)
VALUES (-900001, -900001, -900001, 1, 1);
INSERT INTO public.rental_items (rental_item_id, rental_id, equipment_id)
VALUES (-900002, -900001, -900002);

DO $$
BEGIN
    ASSERT (SELECT ri.daily_rate = 100 AND ri.deposit = 300 AND ri.penalty IS NULL
            FROM public.rental_items AS ri WHERE ri.rental_item_id = -900001);
    ASSERT (SELECT ri.daily_rate = 50 AND ri.deposit = 0
            FROM public.rental_items AS ri WHERE ri.rental_item_id = -900002);
    ASSERT (SELECT array_agg(e.status ORDER BY e.equipment_id DESC)
            FROM public.equipment AS e WHERE e.equipment_id IN (-900001, -900002))
        = ARRAY['rented', 'rented']::equipment_status[];

    PERFORM pg_temp.expect_error(
        'INSERT INTO public.rental_items (rental_item_id, rental_id, equipment_id) VALUES (-900099, -900002, -900001)',
        'niedostępny (status rented)');
    PERFORM pg_temp.expect_error(
        'INSERT INTO public.rental_items (rental_item_id, rental_id, equipment_id) VALUES (-900099, -900002, -900003)',
        'niedostępny (status maintenance)');
    PERFORM pg_temp.expect_error(
        'INSERT INTO public.rental_items (rental_item_id, rental_id, equipment_id) VALUES (-900099, -900002, -900004)',
        'niedostępny (status retired)');
    PERFORM pg_temp.expect_error(
        'INSERT INTO public.rental_items (rental_item_id, rental_id, equipment_id) VALUES (-900099, -900002, -900005)',
        'został kupiony 2026-12-10');
    PERFORM pg_temp.expect_error($q$
        INSERT INTO public.rental_items (rental_item_id, rental_id, equipment_id, return_date, penalty)
        VALUES (-900099, -900002, -900006, '2026-12-11 10:00', 0)
    $q$, 'Nowa pozycja nie może być');
    PERFORM pg_temp.expect_error(
        'INSERT INTO public.rental_items (rental_item_id, rental_id, equipment_id, is_cancelled) VALUES (-900099, -900002, -900006, true)',
        'Nowa pozycja nie może być');
END;
$$;
\echo 'OK: dodawanie pozycji, cennik, dostępność i data zakupu'

-- Egzemplarz -900007: zwrócony 8.12 o 10:00 i od razu wypożyczony ponownie.
INSERT INTO public.rental_items (rental_item_id, rental_id, equipment_id)
VALUES (-900003, -900003, -900007);
UPDATE public.rental_items SET return_date = '2026-12-08 10:00' WHERE rental_item_id = -900003;

DO $$
BEGIN
    ASSERT (SELECT ri.penalty = 135 FROM public.rental_items AS ri WHERE ri.rental_item_id = -900003),
        'Zwrot 3 dni po terminie: 3 × 30 × 1,5 = 135.';
    PERFORM pg_temp.expect_error(
        'INSERT INTO public.rental_items (rental_item_id, rental_id, equipment_id) VALUES (-900099, -900004, -900007)',
        'jest w tym czasie w wypożyczeniu -900003');
END;
$$;

INSERT INTO public.rental_items (rental_item_id, rental_id, equipment_id)
VALUES (-900004, -900005, -900007);

DO $$
BEGIN
    PERFORM pg_temp.expect_error(
        'UPDATE public.rental_items SET return_date = ''2026-12-09 10:00'' WHERE rental_item_id = -900003',
        'jest w tym czasie w wypożyczeniu -900005');
    PERFORM pg_temp.expect_error(
        'UPDATE public.rentals SET rental_date = ''2026-12-07 10:00'' WHERE rental_id = -900005',
        'jest w tym czasie w wypożyczeniu -900003');
END;
$$;
\echo 'OK: ten sam egzemplarz nie jest wypożyczony dwa razy jednocześnie'

-- Częściowy zwrot: wraca tylko -900001, ręcznie wpisana kara jest nadpisywana.
UPDATE public.rental_items
SET return_date = '2026-12-14 12:00', penalty = 999, return_notes = 'Rysa na obudowie'
WHERE rental_item_id = -900001;

DO $$
BEGIN
    ASSERT (SELECT ri.penalty = 150 FROM public.rental_items AS ri WHERE ri.rental_item_id = -900001);
    ASSERT (SELECT e.status = 'available' FROM public.equipment AS e WHERE e.equipment_id = -900001);
    ASSERT (SELECT e.status = 'rented' FROM public.equipment AS e WHERE e.equipment_id = -900002);

    PERFORM pg_temp.expect_error(
        'UPDATE public.rental_items SET return_date = ''2026-12-09 12:00'' WHERE rental_item_id = -900002',
        'wcześniejsza niż data wypożyczenia');
    PERFORM pg_temp.expect_error(
        'UPDATE public.rental_items SET return_date = NULL, penalty = NULL, return_notes = NULL WHERE rental_item_id = -900001',
        'nie można cofnąć');
    PERFORM pg_temp.expect_error(
        'UPDATE public.rental_items SET daily_rate = 1 WHERE rental_item_id = -900002',
        'Nie można zmienić');
    PERFORM pg_temp.expect_error(
        'UPDATE public.rental_items SET equipment_id = -900006 WHERE rental_item_id = -900002',
        'Nie można zmienić');
    PERFORM pg_temp.expect_error(
        'UPDATE public.rental_items SET is_cancelled = true WHERE rental_item_id = -900001',
        'jest zwrócona');
    PERFORM pg_temp.expect_error(
        'UPDATE public.rentals SET is_cancelled = true WHERE rental_id = -900001',
        'część sprzętu została już zwrócona');
END;
$$;

-- Poprawka daty zwrotu i zmiana terminu przeliczają karę.
UPDATE public.rental_items SET return_date = '2026-12-16 08:00' WHERE rental_item_id = -900001;
DO $$
BEGIN
    ASSERT (SELECT ri.penalty = 450 FROM public.rental_items AS ri WHERE ri.rental_item_id = -900001);
END;
$$;
UPDATE public.rentals SET due_date = '2026-12-15' WHERE rental_id = -900001;
DO $$
BEGIN
    ASSERT (SELECT ri.penalty = 150 FROM public.rental_items AS ri WHERE ri.rental_item_id = -900001);
    ASSERT (SELECT ri.penalty IS NULL FROM public.rental_items AS ri WHERE ri.rental_item_id = -900002);
END;
$$;
\echo 'OK: częściowy zwrot, kara, poprawka zwrotu i zmiana terminu'

-- Anulowanie pozycji zwalnia jej sprzęt, anulowanie wypożyczenia anuluje resztę.
INSERT INTO public.rental_items (rental_item_id, rental_id, equipment_id)
VALUES (-900005, -900002, -900006), (-900006, -900002, -900008);
UPDATE public.rental_items SET is_cancelled = true WHERE rental_item_id = -900005;

DO $$
BEGIN
    ASSERT (SELECT e.status = 'available' FROM public.equipment AS e WHERE e.equipment_id = -900006);
    ASSERT (SELECT e.status = 'rented' FROM public.equipment AS e WHERE e.equipment_id = -900008);
    PERFORM pg_temp.expect_error(
        'UPDATE public.rental_items SET is_cancelled = false WHERE rental_item_id = -900005',
        'nie można cofnąć');
    PERFORM pg_temp.expect_error(
        'UPDATE public.rental_items SET return_date = ''2026-12-12 10:00'' WHERE rental_item_id = -900005',
        'jest anulowana, więc nie można jej zwrócić');
END;
$$;

UPDATE public.rentals SET is_cancelled = true WHERE rental_id = -900002;

DO $$
BEGIN
    ASSERT (SELECT bool_and(ri.is_cancelled AND ri.penalty IS NULL)
            FROM public.rental_items AS ri WHERE ri.rental_id = -900002);
    ASSERT (SELECT e.status = 'available' FROM public.equipment AS e WHERE e.equipment_id = -900008);

    PERFORM pg_temp.expect_error(
        'UPDATE public.rentals SET is_cancelled = false WHERE rental_id = -900002',
        'nie można cofnąć');
    PERFORM pg_temp.expect_error(
        'INSERT INTO public.rental_items (rental_item_id, rental_id, equipment_id) VALUES (-900099, -900002, -900006)',
        'Do anulowanego wypożyczenia');
    PERFORM pg_temp.expect_error($q$
        INSERT INTO public.payments (payment_id, rental_id, payment_date, amount, method, type)
        VALUES (-900099, -900002, '2026-12-10 10:00', 10, 'cash', 'rental_fee')
    $q$, 'anulowanego wypożyczenia');

    -- Kaucję wpłaconą przed anulowaniem można oddać klientowi.
    INSERT INTO public.payments (payment_id, rental_id, payment_date, amount, method, type)
    VALUES (-900002, -900002, '2026-12-10 11:00', 100, 'cash', 'deposit_refund');
    ASSERT (SELECT s.deposit_refunded = 100 FROM public.rental_summary(-900002) AS s);
    PERFORM pg_temp.expect_error(
        'UPDATE public.payments SET type = ''rental_fee'' WHERE payment_id = -900002',
        'anulowanego wypożyczenia');
END;
$$;
\echo 'OK: anulowanie pozycji i całego wypożyczenia'

DO $$
BEGIN
    PERFORM pg_temp.expect_error(
        'UPDATE public.equipment SET status = ''available'' WHERE equipment_id = -900004',
        'Wycofanego egzemplarza');
    PERFORM pg_temp.expect_error(
        'UPDATE public.equipment SET status = ''maintenance'' WHERE equipment_id = -900002',
        'w otwartym wypożyczeniu -900001');
    PERFORM pg_temp.expect_error(
        'UPDATE public.equipment SET status = ''rented'' WHERE equipment_id = -900003',
        'Status rented nadawany');
    PERFORM pg_temp.expect_error(
        'UPDATE public.equipment SET purchase_date = ''2026-12-10'' WHERE equipment_id = -900001',
        'był wypożyczany');

    UPDATE public.equipment SET status = 'available' WHERE equipment_id = -900003;
    UPDATE public.equipment SET status = 'retired' WHERE equipment_id = -900003;
    -- Zmiana cennika nie dotyczy zapisanych pozycji.
    UPDATE public.equipment SET daily_rate = 999, deposit = 999 WHERE equipment_id = -900002;
    ASSERT (SELECT ri.daily_rate = 50 AND ri.deposit = 0
            FROM public.rental_items AS ri WHERE ri.rental_item_id = -900002);
END;
$$;
\echo 'OK: statusy i data zakupu sprzętu'

INSERT INTO public.payments (payment_id, rental_id, payment_date, amount, method, type)
VALUES (-900001, -900001, '2026-12-10 10:00', 150, 'card', 'rental_fee');

DO $$
BEGIN
    PERFORM pg_temp.expect_error($q$
        INSERT INTO public.payments (payment_id, rental_id, payment_date, amount, method, type)
        VALUES (-900099, -900001, '2026-12-10 09:59', 10, 'cash', 'deposit')
    $q$, 'wcześniejsza niż wypożyczenie');
    PERFORM pg_temp.expect_error(
        'UPDATE public.payments SET payment_date = ''2026-12-01 10:00'' WHERE payment_id = -900001',
        'wcześniejsza niż wypożyczenie');
END;
$$;
\echo 'OK: płatności'

-- Usunięcie otwartej pozycji lub całego wypożyczenia zwalnia sprzęt.
DELETE FROM public.rental_items WHERE rental_item_id = -900002;
DELETE FROM public.rentals WHERE rental_id = -900005;

DO $$
BEGIN
    ASSERT (SELECT e.status = 'available' FROM public.equipment AS e WHERE e.equipment_id = -900002);
    ASSERT (SELECT e.status = 'available' FROM public.equipment AS e WHERE e.equipment_id = -900007);
END;
$$;
\echo 'OK: usuwanie pozycji i wypożyczeń'

ROLLBACK;
\echo 'Testy triggerów zakończone. Rekordy testowe zostały wycofane.'
