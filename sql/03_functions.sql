-- Funkcje wypożyczalni: obliczenia i raporty.
-- Wczytaj po sql/01_schema.sql. Przykłady i opis: docs/FUNCTIONS.md.
-- Funkcje odczytują dane; zapis kar, płatności i statusów obsługują osobne operacje.

BEGIN;

CREATE OR REPLACE FUNCTION public.calculate_penalty(
    p_daily_rate numeric,
    p_due_date date,
    p_return_date timestamp
) RETURNS numeric
LANGUAGE plpgsql
IMMUTABLE
SECURITY INVOKER
AS $$
BEGIN
    IF p_daily_rate IS NULL OR p_due_date IS NULL THEN
        RAISE EXCEPTION 'Stawka dzienna i termin zwrotu są wymagane.'
            USING ERRCODE = '22004';
    END IF;
    IF p_daily_rate <= 0
       OR p_daily_rate IN ('NaN'::numeric, 'Infinity'::numeric, '-Infinity'::numeric) THEN
        RAISE EXCEPTION 'Stawka dzienna musi być dodatnią, skończoną liczbą.'
            USING ERRCODE = '22023';
    END IF;
    IF NOT isfinite(p_due_date)
       OR (p_return_date IS NOT NULL AND NOT isfinite(p_return_date)) THEN
        RAISE EXCEPTION 'Termin i data zwrotu muszą być skończonymi datami.'
            USING ERRCODE = '22023';
    END IF;
    IF p_return_date IS NULL THEN
        RETURN NULL;
    END IF;

    RETURN round(greatest(0, p_return_date::date - p_due_date) * p_daily_rate * 1.5, 2);
END;
$$;

COMMENT ON FUNCTION public.calculate_penalty(numeric, date, timestamp) IS
    'Kara za pozycję: dni opóźnienia × stawka × 1,5; NULL bez zwrotu, 0 przy zwrocie w terminie.';


CREATE OR REPLACE FUNCTION public.rental_summary(p_rental_id integer)
RETURNS TABLE (
    rental_id integer,
    is_cancelled boolean,
    active_items bigint,
    open_items bigint,
    rental_fee numeric,
    deposit numeric,
    penalty numeric,
    rental_fee_paid numeric,
    deposit_paid numeric,
    deposit_refunded numeric,
    penalty_paid numeric
)
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
AS $$
DECLARE
    v_rental public.rentals%ROWTYPE;
BEGIN
    SELECT r.* INTO v_rental
    FROM public.rentals AS r
    WHERE r.rental_id = p_rental_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Nie istnieje wypożyczenie o ID %.', p_rental_id
            USING ERRCODE = 'P0002';
    END IF;

    -- Osobne sumowanie pozycji i płatności zapobiega mnożeniu kwot przy JOIN.
    RETURN QUERY
    WITH item_totals AS (
        SELECT count(*) AS active_items,
               count(*) FILTER (WHERE ri.return_date IS NULL) AS open_items,
               coalesce(sum(ri.daily_rate * (v_rental.due_date - v_rental.rental_date::date)), 0) AS rental_fee,
               coalesce(sum(ri.deposit), 0) AS deposit,
               coalesce(sum(ri.penalty), 0) AS penalty
        FROM public.rental_items AS ri
        WHERE ri.rental_id = p_rental_id
          AND NOT ri.is_cancelled
          AND NOT v_rental.is_cancelled
    ), payment_totals AS (
        SELECT coalesce(sum(p.amount) FILTER (WHERE p.type = 'rental_fee'), 0) AS rental_fee_paid,
               coalesce(sum(p.amount) FILTER (WHERE p.type = 'deposit'), 0) AS deposit_paid,
               coalesce(sum(p.amount) FILTER (WHERE p.type = 'deposit_refund'), 0) AS deposit_refunded,
               coalesce(sum(p.amount) FILTER (WHERE p.type = 'penalty'), 0) AS penalty_paid
        FROM public.payments AS p
        WHERE p.rental_id = p_rental_id
    )
    SELECT v_rental.rental_id, v_rental.is_cancelled,
           i.active_items, i.open_items,
           round(i.rental_fee, 2), round(i.deposit, 2), round(i.penalty, 2),
           round(p.rental_fee_paid, 2), round(p.deposit_paid, 2),
           round(p.deposit_refunded, 2), round(p.penalty_paid, 2)
    FROM item_totals AS i CROSS JOIN payment_totals AS p;
END;
$$;

COMMENT ON FUNCTION public.rental_summary(integer) IS
    'Należności z nieanulowanych pozycji oraz faktycznie zapisane wpłaty i zwroty, osobno według typu.';


CREATE OR REPLACE FUNCTION public.rental_fee(p_rental_id integer)
RETURNS numeric
LANGUAGE sql
STABLE
SECURITY INVOKER
AS $$
    SELECT s.rental_fee FROM public.rental_summary(p_rental_id) AS s;
$$;

COMMENT ON FUNCTION public.rental_fee(integer) IS
    'Opłata za cały planowany okres według stawek pozycji; wcześniejszy zwrot nie obniża ceny.';


CREATE OR REPLACE FUNCTION public.rental_deposit(p_rental_id integer)
RETURNS numeric
LANGUAGE sql
STABLE
SECURITY INVOKER
AS $$
    SELECT s.deposit FROM public.rental_summary(p_rental_id) AS s;
$$;

COMMENT ON FUNCTION public.rental_deposit(integer) IS
    'Suma kaucji nieanulowanych pozycji wypożyczenia, przed odjęciem zwróconych kaucji.';


CREATE OR REPLACE FUNCTION public.available_equipment(p_category text DEFAULT NULL)
RETURNS TABLE (
    equipment_id integer,
    name varchar,
    category varchar,
    manufacturer varchar,
    serial_number varchar,
    daily_rate numeric,
    deposit numeric
)
LANGUAGE sql
STABLE
SECURITY INVOKER
AS $$
    SELECT e.equipment_id, e.name, e.category, e.manufacturer,
           e.serial_number, e.daily_rate, e.deposit
    FROM public.equipment AS e
    WHERE e.status = 'available'
      AND (p_category IS NULL OR e.category = p_category)
    ORDER BY e.category, e.manufacturer, e.name, e.equipment_id;
$$;

COMMENT ON FUNCTION public.available_equipment(text) IS
    'Egzemplarze ze statusem available; NULL kategorii oznacza wszystkie kategorie.';


CREATE OR REPLACE FUNCTION public.overdue_rentals(p_as_of date DEFAULT CURRENT_DATE)
RETURNS TABLE (
    rental_id integer,
    customer_id integer,
    customer_name text,
    phone_number varchar,
    due_date date,
    days_overdue integer,
    open_items bigint
)
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
AS $$
BEGIN
    IF p_as_of IS NULL THEN
        RAISE EXCEPTION 'Data obliczenia opóźnienia jest wymagana.'
            USING ERRCODE = '22004';
    END IF;
    IF NOT isfinite(p_as_of) THEN
        RAISE EXCEPTION 'Data obliczenia opóźnienia musi być skończoną datą.'
            USING ERRCODE = '22023';
    END IF;

    RETURN QUERY
    SELECT r.rental_id, c.customer_id,
           c.first_name || ' ' || c.last_name,
           c.phone_number, r.due_date,
           p_as_of - r.due_date, count(*)
    FROM public.rentals AS r
    JOIN public.customers AS c ON c.customer_id = r.customer_id
    JOIN public.rental_items AS ri ON ri.rental_id = r.rental_id
    WHERE NOT r.is_cancelled
      AND NOT ri.is_cancelled
      AND ri.return_date IS NULL
      AND r.due_date < p_as_of
    GROUP BY r.rental_id, c.customer_id
    ORDER BY p_as_of - r.due_date DESC, r.rental_id;
END;
$$;

COMMENT ON FUNCTION public.overdue_rentals(date) IS
    'Aktualnie niezwrócone wypożyczenia po terminie; parametr daty służy obliczeniu opóźnienia.';

COMMIT;
