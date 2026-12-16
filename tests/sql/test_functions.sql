-- Testy po wczytaniu 01_schema.sql, 02_data.sql i 03_functions.sql.
-- Działają także po wczytaniu 04_triggers.sql.
-- psql -d wypozyczalnia -v ON_ERROR_STOP=1 -f tests/sql/test_functions.sql
-- Rekordy testowe mają ujemne ID, więc nie przesuwają sekwencji tabel.

\set ON_ERROR_STOP on
BEGIN;
SET LOCAL plpgsql.check_asserts = on;

DO $$
BEGIN
    ASSERT public.calculate_penalty(100, DATE '2026-12-10', TIMESTAMP '2026-12-09 12:00') = 0;
    ASSERT public.calculate_penalty(100, DATE '2026-12-10', TIMESTAMP '2026-12-10 23:59:59') = 0;
    ASSERT public.calculate_penalty(100, DATE '2026-12-10', TIMESTAMP '2026-12-11 00:00') = 150;
    ASSERT public.calculate_penalty(100, DATE '2026-12-10', TIMESTAMP '2026-12-13 12:00') = 450;
    ASSERT public.calculate_penalty(0.01, DATE '2026-12-10', TIMESTAMP '2026-12-11 12:00') = 0.02;
    ASSERT public.calculate_penalty(1.01, DATE '2026-12-10', TIMESTAMP '2026-12-11 12:00') = 1.52;
    ASSERT public.calculate_penalty(100, DATE '2026-12-10', NULL) IS NULL;

    BEGIN
        PERFORM public.calculate_penalty(0, DATE '2026-12-10', NULL);
        RAISE EXCEPTION 'Stawka 0 powinna wywołać błąd.';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM public.calculate_penalty(-1, DATE '2026-12-10', NULL);
        RAISE EXCEPTION 'Ujemna stawka powinna wywołać błąd.';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM public.calculate_penalty('NaN'::numeric, DATE '2026-12-10', NULL);
        RAISE EXCEPTION 'NaN powinna wywołać błąd.';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM public.calculate_penalty('Infinity'::numeric, DATE '2026-12-10', NULL);
        RAISE EXCEPTION 'Nieskończona stawka powinna wywołać błąd.';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM public.calculate_penalty(100, 'infinity'::date, NULL);
        RAISE EXCEPTION 'Nieskończona data powinna wywołać błąd.';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM public.calculate_penalty(100, DATE '2026-12-10', 'infinity'::timestamp);
        RAISE EXCEPTION 'Nieskończona chwila zwrotu powinna wywołać błąd.';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM public.calculate_penalty(NULL, DATE '2026-12-10', NULL);
        RAISE EXCEPTION 'Brak stawki powinien wywołać błąd.';
    EXCEPTION WHEN null_value_not_allowed THEN NULL;
    END;
    BEGIN
        PERFORM public.calculate_penalty(100, NULL, NULL);
        RAISE EXCEPTION 'Brak terminu powinien wywołać błąd.';
    EXCEPTION WHEN null_value_not_allowed THEN NULL;
    END;
END;
$$;
\echo 'OK: obliczanie kary, zaokrąglanie i błędne argumenty'

DO $$
BEGIN
    -- Dane generatora pozwalają sprawdzić obliczenia niezależnie od funkcji SQL.
    ASSERT NOT EXISTS (
        SELECT 1
        FROM public.rental_items AS ri
        JOIN public.rentals AS r USING (rental_id)
        WHERE NOT ri.is_cancelled AND NOT r.is_cancelled
          AND ri.penalty IS DISTINCT FROM
              public.calculate_penalty(ri.daily_rate, r.due_date, ri.return_date)
    ), 'Kara SQL różni się od kary generatora.';

    ASSERT NOT EXISTS (
        SELECT 1
        FROM public.rentals AS r
        CROSS JOIN LATERAL public.rental_summary(r.rental_id) AS s
        WHERE s.rental_fee <> s.rental_fee_paid
           OR s.deposit <> s.deposit_paid
           OR s.penalty <> s.penalty_paid
           OR s.deposit_refunded <> (
               SELECT coalesce(sum(ri.deposit), 0)
               FROM public.rental_items AS ri
               WHERE ri.rental_id = r.rental_id
                 AND NOT ri.is_cancelled AND NOT r.is_cancelled
                 AND ri.return_date IS NOT NULL
           )
    ), 'Rozliczenie różni się od płatności generatora.';

    ASSERT (SELECT array_agg(o.rental_id ORDER BY o.rental_id)
            FROM public.overdue_rentals(DATE '2026-11-26') AS o)
        = ARRAY[926, 932, 946, 950, 967, 969, 976, 983, 991, 992],
        'Raport powinien odtworzyć wynik Q4 z docs/examples.md.';
    ASSERT (SELECT o.days_overdue = 38 AND o.open_items = 2
            FROM public.overdue_rentals(DATE '2026-11-26') AS o
            WHERE o.rental_id = 926);
END;
$$;
\echo 'OK: zgodność z generatorem i przykładowym raportem Q4'

INSERT INTO public.customers (
    customer_id, first_name, last_name, address, phone_number, email, registration_date
) VALUES (
    -900001, 'Anna', 'Testowa', 'Adres testowy 1', '123456789',
    'functions-test@example.invalid', DATE '2024-11-26'
);

-- Kolejność jak w prawdziwej obsłudze: wypożyczenie, zwroty i anulowania, potem
-- zmiana cennika i statusów. Dzięki temu dane są poprawne z triggerami i bez nich.
INSERT INTO public.equipment (
    equipment_id, name, category, manufacturer, serial_number,
    daily_rate, deposit, status, purchase_date
) VALUES
    (-900001, 'Test 1', '__functions_test__', 'Test', 'FUNCTIONS-TEST-1', 100, 300, 'available', '2024-01-01'),
    (-900002, 'Test 2', '__functions_test__', 'Test', 'FUNCTIONS-TEST-2', 50, 0, 'available', '2024-01-01'),
    (-900003, 'Test 3', '__functions_test__', 'Test', 'FUNCTIONS-TEST-3', 999, 9999, 'available', '2024-01-01'),
    (-900004, 'Test 4', '__functions_test__', 'Test', 'FUNCTIONS-TEST-4', 100, 1000, 'available', '2024-01-01'),
    (-900005, 'Test 5', '__functions_test__', 'Test', 'FUNCTIONS-TEST-5', 25, 0, 'available', '2024-01-01');

INSERT INTO public.rentals (rental_id, customer_id, rental_date, due_date)
VALUES
    (-900001, -900001, '2026-12-10 10:00', '2026-12-13'),
    (-900002, -900001, '2026-12-10 10:00', '2026-12-13'),
    (-900003, -900001, '2026-12-10 10:00', '2026-12-13'),
    (-900004, -900001, '2026-12-10 10:00', '2026-12-11');

INSERT INTO public.rental_items (rental_item_id, rental_id, equipment_id, daily_rate, deposit)
VALUES
    (-900001, -900001, -900001, 100, 300),
    (-900002, -900001, -900002, 50, 0),
    (-900003, -900001, -900003, 999, 9999),
    (-900004, -900002, -900004, 100, 1000),
    (-900005, -900004, -900005, 25, 0);

UPDATE public.rental_items SET return_date = '2026-12-14 12:00', penalty = 150
WHERE rental_item_id = -900001;
UPDATE public.rental_items SET return_date = '2026-12-11 18:00', penalty = 0
WHERE rental_item_id = -900005;
UPDATE public.rental_items SET is_cancelled = true
WHERE rental_item_id IN (-900003, -900004);
UPDATE public.rentals SET is_cancelled = true WHERE rental_id = -900002;

-- Aktualny cennik różni się od stawek zapisanych w pozycjach wypożyczenia.
UPDATE public.equipment AS e
SET daily_rate = v.daily_rate, deposit = v.deposit, status = v.status::equipment_status
FROM (VALUES
    (-900001, 900, 9000, 'available'),
    (-900002, 800, 5000, 'rented'),
    (-900003, 999, 9999, 'maintenance'),
    (-900004, 500, 5000, 'retired'),
    (-900005, 99, 0, 'available')
) AS v (equipment_id, daily_rate, deposit, status)
WHERE e.equipment_id = v.equipment_id;

-- Kilka wpłat i zwrotów tego samego typu nie może zwielokrotnić sum pozycji.
INSERT INTO public.payments (payment_id, rental_id, payment_date, amount, method, type)
VALUES
    (-900001, -900001, '2026-12-10 10:00', 200, 'card', 'rental_fee'),
    (-900002, -900001, '2026-12-10 10:00', 250, 'card', 'rental_fee'),
    (-900003, -900001, '2026-12-10 10:00', 300, 'card', 'deposit'),
    (-900004, -900001, '2026-12-14 12:00', 100, 'card', 'deposit_refund'),
    (-900005, -900001, '2026-12-14 12:00', 200, 'card', 'deposit_refund'),
    (-900006, -900001, '2026-12-14 12:00', 50, 'cash', 'penalty'),
    (-900007, -900001, '2026-12-14 12:00', 100, 'cash', 'penalty');

DO $$
DECLARE
    v_summary record;
BEGIN
    SELECT * INTO v_summary FROM public.rental_summary(-900001);
    ASSERT v_summary.rental_id = -900001 AND NOT v_summary.is_cancelled;
    ASSERT v_summary.active_items = 2 AND v_summary.open_items = 1;
    ASSERT v_summary.rental_fee = 450 AND v_summary.deposit = 300 AND v_summary.penalty = 150;
    ASSERT v_summary.rental_fee_paid = 450 AND v_summary.deposit_paid = 300;
    ASSERT v_summary.deposit_refunded = 300 AND v_summary.penalty_paid = 150;
    ASSERT public.rental_fee(-900001) = 450;
    ASSERT public.rental_deposit(-900001) = 300;

    SELECT * INTO v_summary FROM public.rental_summary(-900002);
    ASSERT v_summary.is_cancelled AND v_summary.active_items = 0 AND v_summary.open_items = 0;
    ASSERT public.rental_fee(-900002) = 0 AND public.rental_deposit(-900002) = 0;
    ASSERT v_summary.penalty = 0 AND v_summary.rental_fee_paid = 0;
    ASSERT v_summary.deposit_paid = 0 AND v_summary.deposit_refunded = 0 AND v_summary.penalty_paid = 0;

    SELECT * INTO v_summary FROM public.rental_summary(-900003);
    ASSERT v_summary.active_items = 0 AND v_summary.open_items = 0;
    ASSERT public.rental_fee(-900003) = 0 AND public.rental_deposit(-900003) = 0;

    SELECT * INTO v_summary FROM public.rental_summary(-900004);
    ASSERT v_summary.active_items = 1 AND v_summary.open_items = 0;
    ASSERT v_summary.rental_fee = 25 AND v_summary.deposit = 0 AND v_summary.penalty = 0;
    ASSERT v_summary.rental_fee_paid = 0 AND v_summary.deposit_paid = 0;
    ASSERT v_summary.deposit_refunded = 0 AND v_summary.penalty_paid = 0;

    ASSERT (SELECT array_agg(e.equipment_id ORDER BY e.equipment_id)
            FROM public.available_equipment('__functions_test__') AS e)
        = ARRAY[-900005, -900001];
    ASSERT (SELECT count(*) FROM public.available_equipment('__missing_category__')) = 0;
    ASSERT (SELECT array_agg(e.equipment_id ORDER BY e.equipment_id)
            FROM public.available_equipment() AS e)
        = (SELECT array_agg(e.equipment_id ORDER BY e.equipment_id)
           FROM public.available_equipment(NULL) AS e);

    ASSERT (SELECT o.open_items = 1 AND o.days_overdue = 3
                   AND o.customer_name = 'Anna Testowa' AND o.phone_number = '123456789'
            FROM public.overdue_rentals(DATE '2026-12-16') AS o
            WHERE o.rental_id = -900001);
    ASSERT NOT EXISTS (
        SELECT 1 FROM public.overdue_rentals(DATE '2026-12-13') AS o
        WHERE o.rental_id = -900001
    ), 'Termin przypadający dzisiaj nie oznacza jeszcze spóźnienia.';
    ASSERT NOT EXISTS (
        SELECT 1 FROM public.overdue_rentals(DATE '2026-12-16') AS o
        WHERE o.rental_id IN (-900002, -900003, -900004)
    ), 'Raport pominie anulowane, puste i całkowicie zwrócone wypożyczenia.';
    ASSERT (SELECT count(*) FROM public.overdue_rentals(DATE '1900-01-01')) = 0;
    ASSERT (SELECT array_agg(to_jsonb(o) ORDER BY o.rental_id) FROM public.overdue_rentals() AS o)
        = (SELECT array_agg(to_jsonb(o) ORDER BY o.rental_id)
           FROM public.overdue_rentals(CURRENT_DATE) AS o);
END;
$$;
\echo 'OK: częściowy zwrot, anulowanie, brak pozycji i płatności, dostępność sprzętu'

DO $$
DECLARE
    v_function text;
BEGIN
    FOREACH v_function IN ARRAY ARRAY['rental_summary', 'rental_fee', 'rental_deposit'] LOOP
        BEGIN
            EXECUTE format('SELECT * FROM public.%I($1)', v_function) USING 2147483647;
            RAISE EXCEPTION '% powinna zgłosić nieistniejące ID.', v_function;
        EXCEPTION WHEN no_data_found THEN NULL;
        END;
        BEGIN
            EXECUTE format('SELECT * FROM public.%I($1)', v_function) USING NULL::integer;
            RAISE EXCEPTION '% powinna zgłosić brak ID.', v_function;
        EXCEPTION WHEN no_data_found THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM public.overdue_rentals(NULL);
        RAISE EXCEPTION 'Brak daty raportu powinien wywołać błąd.';
    EXCEPTION WHEN null_value_not_allowed THEN NULL;
    END;
    BEGIN
        PERFORM public.overdue_rentals('infinity'::date);
        RAISE EXCEPTION 'Nieskończona data raportu powinna wywołać błąd.';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
END;
$$;
\echo 'OK: brak wypożyczenia i błędne daty raportu'

ROLLBACK;
\echo 'Testy funkcji zakończone. Rekordy testowe zostały wycofane.'
