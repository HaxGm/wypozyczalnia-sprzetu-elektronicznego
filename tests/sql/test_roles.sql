-- Testy po wczytaniu 01_schema.sql, 02_data.sql, 03_functions.sql, 04_triggers.sql i 05_roles.sql.
-- psql -d wypozyczalnia -v ON_ERROR_STOP=1 -f tests/sql/test_roles.sql
-- Uruchom jako superużytkownik: test przełącza się między rolami przez SET ROLE.
-- Rekordy testowe mają ujemne ID, więc nie przesuwają sekwencji tabel.

\set ON_ERROR_STOP on
BEGIN;
SET LOCAL plpgsql.check_asserts = on;

-- Wykonuje polecenie i sprawdza, że zostało odrzucone z powodu braku uprawnień.
CREATE FUNCTION pg_temp.expect_denied(p_sql text)
RETURNS void
LANGUAGE plpgsql
AS $$
BEGIN
    BEGIN
        EXECUTE p_sql;
    EXCEPTION WHEN insufficient_privilege THEN
        RETURN;
    END;
    RAISE EXCEPTION 'Rola % nie powinna móc wykonać: %', current_user, p_sql;
END;
$$;

DO $$
BEGIN
    ASSERT (SELECT count(*) FROM pg_roles
            WHERE rolname IN ('rental_manager', 'rental_employee', 'rental_analyst')) = 3,
        'Najpierw wczytaj sql/05_roles.sql.';
END;
$$;

-- Sprzęt testowy dodaje kierownik: pracownik nie ma do tego prawa.
SET LOCAL ROLE rental_manager;

INSERT INTO public.equipment
    (equipment_id, name, category, manufacturer, serial_number, daily_rate, deposit, purchase_date)
VALUES
    (-1, 'Laptop testowy', 'laptop', 'Test', 'ROLE-TEST-1', 100, 500, DATE '2026-01-01'),
    (-2, 'Dron testowy', 'drone', 'Test', 'ROLE-TEST-2', 200, 800, DATE '2026-01-01');


-- ===== rental_employee: obsługa klienta =====

SET LOCAL ROLE rental_employee;

DO $$
BEGIN
    INSERT INTO public.customers
        (customer_id, first_name, last_name, address, phone_number, email, registration_date)
    VALUES (-1, 'Jan', 'Testowy', 'ul. Testowa 1, 00-001 Warszawa', '123456789',
            'jan.testowy@example.com', DATE '2026-01-01');
    UPDATE public.customers SET phone_number = '987654321' WHERE customer_id = -1;

    INSERT INTO public.rentals (rental_id, customer_id, rental_date, due_date)
    VALUES (-1, -1, TIMESTAMP '2026-12-01 10:00:00', DATE '2026-12-05'),
           (-2, -1, TIMESTAMP '2026-12-01 10:00:00', DATE '2026-12-05');

    -- Stawkę, kaucję i status sprzętu ustawiają triggery, z prawami pracownika.
    INSERT INTO public.rental_items (rental_item_id, rental_id, equipment_id)
    VALUES (-1, -1, -1), (-2, -2, -2);
    ASSERT (SELECT count(*) FROM public.equipment
            WHERE equipment_id IN (-1, -2) AND status = 'rented') = 2,
        'Wypożyczony sprzęt powinien mieć status rented.';

    INSERT INTO public.payments (payment_id, rental_id, payment_date, amount, method, type)
    VALUES (-1, -1, TIMESTAMP '2026-12-01 10:00:00', 400, 'card', 'rental_fee');

    -- Zwrot dwa dni po terminie: 2 × 100 × 1,5.
    UPDATE public.rental_items
    SET return_date = TIMESTAMP '2026-12-07 12:00:00', return_notes = 'bez uszkodzeń'
    WHERE rental_item_id = -1;
    ASSERT (SELECT penalty FROM public.rental_items WHERE rental_item_id = -1) = 300,
        'Kara za spóźniony zwrot powinna wynosić 300.';

    -- Zmiana terminu przelicza karę: 1 × 100 × 1,5.
    UPDATE public.rentals SET due_date = DATE '2026-12-06' WHERE rental_id = -1;
    ASSERT (SELECT penalty FROM public.rental_items WHERE rental_item_id = -1) = 150,
        'Po zmianie terminu kara powinna wynosić 150.';

    -- Anulowanie wypożyczenia anuluje pozycje i zwalnia sprzęt.
    UPDATE public.rentals SET is_cancelled = true WHERE rental_id = -2;
    ASSERT (SELECT is_cancelled FROM public.rental_items WHERE rental_item_id = -2),
        'Anulowanie wypożyczenia powinno anulować pozycję.';
    ASSERT (SELECT count(*) FROM public.equipment
            WHERE equipment_id IN (-1, -2) AND status = 'available') = 2,
        'Zwrócony i anulowany sprzęt powinien być dostępny.';

    PERFORM * FROM public.rental_summary(-1);
    PERFORM * FROM public.available_equipment('laptop');
    PERFORM * FROM public.overdue_rentals(DATE '2026-11-26');

    -- Bez usuwania danych.
    PERFORM pg_temp.expect_denied('DELETE FROM public.customers WHERE customer_id = -1');
    PERFORM pg_temp.expect_denied('DELETE FROM public.rentals WHERE rental_id = -1');
    PERFORM pg_temp.expect_denied('DELETE FROM public.rental_items WHERE rental_item_id = -1');
    PERFORM pg_temp.expect_denied('DELETE FROM public.payments WHERE payment_id = -1');

    -- Bez zmiany cennika, dodawania sprzętu i poprawiania płatności.
    PERFORM pg_temp.expect_denied('UPDATE public.equipment SET daily_rate = 1 WHERE equipment_id = -1');
    PERFORM pg_temp.expect_denied('UPDATE public.equipment SET deposit = 0 WHERE equipment_id = -1');
    PERFORM pg_temp.expect_denied(
        'INSERT INTO public.equipment (equipment_id, name, category, manufacturer, serial_number, daily_rate, purchase_date)
         VALUES (-3, ''X'', ''laptop'', ''X'', ''ROLE-TEST-3'', 1, DATE ''2026-01-01'')');
    PERFORM pg_temp.expect_denied('UPDATE public.payments SET amount = 1 WHERE payment_id = -1');
END;
$$;


-- ===== rental_analyst: odczyt bez danych osobowych =====

SET LOCAL ROLE rental_analyst;

DO $$
DECLARE
    v_column text;
BEGIN
    PERFORM * FROM public.equipment;
    PERFORM * FROM public.rentals;
    PERFORM * FROM public.rental_items;
    PERFORM * FROM public.payments;
    PERFORM customer_id, registration_date FROM public.customers;
    ASSERT public.rental_fee(-1) = 500, 'Analityk powinien móc policzyć opłatę (5 dni × 100).';
    PERFORM public.rental_deposit(-1);
    PERFORM * FROM public.available_equipment();

    FOREACH v_column IN ARRAY ARRAY['first_name', 'last_name', 'address',
                                    'phone_number', 'email', 'nip'] LOOP
        PERFORM pg_temp.expect_denied(format('SELECT %I FROM public.customers', v_column));
    END LOOP;
    PERFORM pg_temp.expect_denied('SELECT * FROM public.overdue_rentals()');

    PERFORM pg_temp.expect_denied('INSERT INTO public.rentals (rental_id, customer_id, due_date)
                                   VALUES (-3, -1, DATE ''2030-01-01'')');
    PERFORM pg_temp.expect_denied('UPDATE public.equipment SET status = ''retired'' WHERE equipment_id = -1');
    PERFORM pg_temp.expect_denied('DELETE FROM public.payments WHERE payment_id = -1');
END;
$$;


-- ===== rental_manager: pełna praca na danych, bez zmiany struktury =====

SET LOCAL ROLE rental_manager;

DO $$
BEGIN
    UPDATE public.equipment SET daily_rate = 150 WHERE equipment_id = -1;
    UPDATE public.payments SET amount = 450 WHERE payment_id = -1;
    DELETE FROM public.payments WHERE payment_id = -1;
    DELETE FROM public.rentals WHERE rental_id IN (-1, -2);
    DELETE FROM public.equipment WHERE equipment_id IN (-1, -2);
    DELETE FROM public.customers WHERE customer_id = -1;
    PERFORM * FROM public.overdue_rentals(DATE '2026-11-26');

    PERFORM pg_temp.expect_denied('DROP TABLE public.payments');
    PERFORM pg_temp.expect_denied('ALTER TABLE public.customers ADD COLUMN test integer');
    PERFORM pg_temp.expect_denied('TRUNCATE public.payments');
END;
$$;

RESET ROLE;
ROLLBACK;

\echo 'Testy ról: OK'
