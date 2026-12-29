-- Triggery wypożyczalni: reguły, które wymagają kilku tabel.
-- Wczytaj po sql/01_schema.sql, sql/02_data.sql i sql/03_functions.sql.
-- sql/02_data.sql zawiera gotowe statusy, zwroty i kary, więc wczytuje się go przed triggerami.
-- Opis reguł: docs/TRIGGERS.md. Naruszenie reguły zgłasza błąd 23514 (check_violation).

BEGIN;

-- ===== Funkcje pomocnicze =====

-- Ten sam egzemplarz nie może być w dwóch pozycjach jednocześnie.
-- Przykładowo, aby ktoś nie zapisał wypożyczenia którego data nachodzi na istniejące wypożyczenie
CREATE OR REPLACE FUNCTION public.check_equipment_period(
    p_equipment_id integer,
    p_rental_item_id integer,
    p_start timestamp,
    p_end timestamp
) RETURNS void
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
AS $$
DECLARE
    v_rental_id integer;
BEGIN
    SELECT ri.rental_id INTO v_rental_id
    FROM public.rental_items AS ri
    JOIN public.rentals AS r ON r.rental_id = ri.rental_id
    WHERE ri.equipment_id = p_equipment_id
      AND ri.rental_item_id IS DISTINCT FROM p_rental_item_id
      AND NOT ri.is_cancelled
      AND tsrange(r.rental_date, coalesce(ri.return_date, 'infinity'), '[)')
          && tsrange(p_start, coalesce(p_end, 'infinity'), '[)')
    LIMIT 1;

    IF FOUND THEN
        RAISE EXCEPTION 'Egzemplarz % jest w tym czasie w wypożyczeniu %.', p_equipment_id, v_rental_id
            USING ERRCODE = '23514';
    END IF;
END;
$$;

COMMENT ON FUNCTION public.check_equipment_period(integer, integer, timestamp, timestamp) IS
    'Błąd, jeśli inna nieanulowana pozycja tego egzemplarza nakłada się na podany okres (NULL końca = bez końca).';


-- ===== rentals =====

CREATE OR REPLACE FUNCTION public.trg_rentals_check()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    v_item record;
BEGIN
    -- Klient musi być zarejestrowany najpóźniej w dniu wypożyczenia.
    IF TG_OP = 'INSERT'
       OR NEW.customer_id IS DISTINCT FROM OLD.customer_id
       OR NEW.rental_date IS DISTINCT FROM OLD.rental_date THEN
        IF EXISTS (SELECT 1 FROM public.customers AS c
                   WHERE c.customer_id = NEW.customer_id
                     AND c.registration_date > NEW.rental_date::date) THEN
            RAISE EXCEPTION 'Klient % nie był zarejestrowany w dniu wypożyczenia %.',
                NEW.customer_id, NEW.rental_date::date
                USING ERRCODE = '23514';
        END IF;
    END IF;

    IF TG_OP = 'INSERT' THEN
        RETURN NEW;
    END IF;

    IF OLD.is_cancelled AND NOT NEW.is_cancelled THEN
        RAISE EXCEPTION 'Anulowania wypożyczenia % nie można cofnąć.', NEW.rental_id
            USING ERRCODE = '23514';
    END IF;

    IF NEW.is_cancelled AND NOT OLD.is_cancelled
       AND EXISTS (SELECT 1 FROM public.rental_items AS ri
                   WHERE ri.rental_id = NEW.rental_id AND ri.return_date IS NOT NULL) THEN
        RAISE EXCEPTION 'Wypożyczenia % nie można anulować: część sprzętu została już zwrócona.', NEW.rental_id
            USING ERRCODE = '23514';
    END IF;

    -- Nowa data wypożyczenia musi pasować do każdej nieanulowanej pozycji.
    IF NEW.rental_date IS DISTINCT FROM OLD.rental_date THEN
        FOR v_item IN
            SELECT ri.rental_item_id, ri.equipment_id, ri.return_date, e.purchase_date
            FROM public.rental_items AS ri
            JOIN public.equipment AS e ON e.equipment_id = ri.equipment_id
            WHERE ri.rental_id = NEW.rental_id AND NOT ri.is_cancelled
        LOOP
            IF v_item.purchase_date >= NEW.rental_date::date THEN
                RAISE EXCEPTION 'Egzemplarz % został kupiony %, więc nie może być wypożyczony %.',
                    v_item.equipment_id, v_item.purchase_date, NEW.rental_date::date
                    USING ERRCODE = '23514';
            END IF;
            IF v_item.return_date < NEW.rental_date THEN
                RAISE EXCEPTION 'Data zwrotu pozycji % jest wcześniejsza niż data wypożyczenia.',
                    v_item.rental_item_id
                    USING ERRCODE = '23514';
            END IF;
            PERFORM public.check_equipment_period(
                v_item.equipment_id, v_item.rental_item_id, NEW.rental_date, v_item.return_date);
        END LOOP;
    END IF;

    RETURN NEW;
END;
$$;

-- Zmiany wypożyczenia przenoszone na pozycje: anulowanie i nowy termin zwrotu.
CREATE OR REPLACE FUNCTION public.trg_rentals_propagate()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    IF NEW.is_cancelled AND NOT OLD.is_cancelled THEN
        UPDATE public.rental_items
        SET is_cancelled = true
        WHERE rental_id = NEW.rental_id AND NOT is_cancelled;
    END IF;

    IF NEW.due_date IS DISTINCT FROM OLD.due_date THEN
        UPDATE public.rental_items
        SET penalty = public.calculate_penalty(daily_rate, NEW.due_date, return_date)
        WHERE rental_id = NEW.rental_id AND return_date IS NOT NULL;
    END IF;

    RETURN NULL;
END;
$$;

CREATE OR REPLACE TRIGGER rentals_check
    BEFORE INSERT OR UPDATE OF customer_id, rental_date, is_cancelled ON public.rentals
    FOR EACH ROW EXECUTE FUNCTION public.trg_rentals_check();

CREATE OR REPLACE TRIGGER rentals_propagate
    AFTER UPDATE OF is_cancelled, due_date ON public.rentals
    FOR EACH ROW EXECUTE FUNCTION public.trg_rentals_propagate();


-- ===== rental_items =====

CREATE OR REPLACE FUNCTION public.trg_rental_items_check()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    v_rental public.rentals%ROWTYPE;
    v_equipment public.equipment%ROWTYPE;
BEGIN
    SELECT r.* INTO v_rental FROM public.rentals AS r WHERE r.rental_id = NEW.rental_id;
    IF NOT FOUND THEN
        RETURN NEW;  -- brak wypożyczenia zgłosi klucz obcy
    END IF;

    IF TG_OP = 'INSERT' THEN
        IF v_rental.is_cancelled THEN
            RAISE EXCEPTION 'Do anulowanego wypożyczenia % nie można dodać pozycji.', NEW.rental_id
                USING ERRCODE = '23514';
        END IF;
        IF NEW.is_cancelled OR NEW.return_date IS NOT NULL THEN
            RAISE EXCEPTION 'Nowa pozycja nie może być od razu anulowana ani zwrócona.'
                USING ERRCODE = '23514';
        END IF;

        -- Blokada wiersza: dwie równoległe transakcje nie wypożyczą tego samego egzemplarza.
        SELECT e.* INTO v_equipment
        FROM public.equipment AS e
        WHERE e.equipment_id = NEW.equipment_id
        FOR UPDATE;
        IF NOT FOUND THEN
            RETURN NEW;  -- brak sprzętu zgłosi klucz obcy
        END IF;

        IF v_equipment.status <> 'available' THEN
            RAISE EXCEPTION 'Egzemplarz % jest niedostępny (status %).', NEW.equipment_id, v_equipment.status
                USING ERRCODE = '23514';
        END IF;
        IF v_equipment.purchase_date >= v_rental.rental_date::date THEN
            RAISE EXCEPTION 'Egzemplarz % został kupiony %, więc nie może być wypożyczony %.',
                NEW.equipment_id, v_equipment.purchase_date, v_rental.rental_date::date
                USING ERRCODE = '23514';
        END IF;
        PERFORM public.check_equipment_period(
            NEW.equipment_id, NEW.rental_item_id, v_rental.rental_date, NULL);

        -- Stawka i kaucja zawsze pochodzą z aktualnego cennika.
        NEW.daily_rate := v_equipment.daily_rate;
        NEW.deposit := v_equipment.deposit;
    ELSE
        IF NEW.rental_id <> OLD.rental_id OR NEW.equipment_id <> OLD.equipment_id
           OR NEW.daily_rate <> OLD.daily_rate OR NEW.deposit <> OLD.deposit THEN
            RAISE EXCEPTION 'Nie można zmienić wypożyczenia, sprzętu, stawki ani kaucji pozycji %.', NEW.rental_item_id
                USING ERRCODE = '23514';
        END IF;
        IF OLD.is_cancelled AND NOT NEW.is_cancelled THEN
            RAISE EXCEPTION 'Anulowania pozycji % nie można cofnąć.', NEW.rental_item_id
                USING ERRCODE = '23514';
        END IF;
        IF OLD.is_cancelled AND NEW.return_date IS NOT NULL THEN
            RAISE EXCEPTION 'Pozycja % jest anulowana, więc nie można jej zwrócić.', NEW.rental_item_id
                USING ERRCODE = '23514';
        END IF;
        IF NEW.is_cancelled AND NEW.return_date IS NOT NULL THEN
            RAISE EXCEPTION 'Pozycja % jest zwrócona, więc nie można jej anulować.', NEW.rental_item_id
                USING ERRCODE = '23514';
        END IF;
        IF OLD.return_date IS NOT NULL AND NEW.return_date IS NULL THEN
            RAISE EXCEPTION 'Zwrotu pozycji % nie można cofnąć.', NEW.rental_item_id
                USING ERRCODE = '23514';
        END IF;
        IF NEW.return_date IS DISTINCT FROM OLD.return_date THEN
            IF NEW.return_date < v_rental.rental_date THEN
                RAISE EXCEPTION 'Data zwrotu pozycji % jest wcześniejsza niż data wypożyczenia.', NEW.rental_item_id
                    USING ERRCODE = '23514';
            END IF;
            PERFORM public.check_equipment_period(
                NEW.equipment_id, NEW.rental_item_id, v_rental.rental_date, NEW.return_date);
        END IF;
    END IF;

    -- Kara zawsze wynika z terminu i daty zwrotu; ręcznie wpisana wartość jest nadpisywana.
    NEW.penalty := public.calculate_penalty(NEW.daily_rate, v_rental.due_date, NEW.return_date);
    RETURN NEW;
END;
$$;

-- Status sprzętu: rented od dodania pozycji do jej zwrotu, anulowania lub usunięcia.
CREATE OR REPLACE FUNCTION public.trg_rental_items_equipment_status()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        UPDATE public.equipment SET status = 'rented'
        WHERE equipment_id = NEW.equipment_id;
    ELSIF NOT OLD.is_cancelled AND OLD.return_date IS NULL
          AND (TG_OP = 'DELETE' OR NEW.is_cancelled OR NEW.return_date IS NOT NULL) THEN
        UPDATE public.equipment SET status = 'available'
        WHERE equipment_id = OLD.equipment_id AND status = 'rented';
    END IF;

    RETURN NULL;
END;
$$;

CREATE OR REPLACE TRIGGER rental_items_check
    BEFORE INSERT OR UPDATE ON public.rental_items
    FOR EACH ROW EXECUTE FUNCTION public.trg_rental_items_check();

CREATE OR REPLACE TRIGGER rental_items_equipment_status
    AFTER INSERT OR UPDATE OR DELETE ON public.rental_items
    FOR EACH ROW EXECUTE FUNCTION public.trg_rental_items_equipment_status();


-- ===== equipment =====

-- Status rented ma dokładnie sprzęt z otwartą pozycją (nieanulowaną i niezwróconą).
CREATE OR REPLACE FUNCTION public.trg_equipment_check()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    v_open_rental_id integer;
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF NEW.status = 'rented' THEN
            RAISE EXCEPTION 'Status rented nadawany jest przy dodaniu pozycji wypożyczenia.'
                USING ERRCODE = '23514';
        END IF;
        RETURN NEW;
    END IF;

    IF NEW.status IS DISTINCT FROM OLD.status THEN
        IF OLD.status = 'retired' THEN
            RAISE EXCEPTION 'Wycofanego egzemplarza % nie można przywrócić do obiegu.', NEW.equipment_id
                USING ERRCODE = '23514';
        END IF;

        SELECT ri.rental_id INTO v_open_rental_id
        FROM public.rental_items AS ri
        WHERE ri.equipment_id = NEW.equipment_id
          AND NOT ri.is_cancelled AND ri.return_date IS NULL
        LIMIT 1;

        IF NEW.status = 'rented' AND v_open_rental_id IS NULL THEN
            RAISE EXCEPTION 'Status rented nadawany jest przy dodaniu pozycji wypożyczenia.'
                USING ERRCODE = '23514';
        END IF;
        IF NEW.status <> 'rented' AND v_open_rental_id IS NOT NULL THEN
            RAISE EXCEPTION 'Egzemplarz % jest w otwartym wypożyczeniu %; status zmieni się po zwrocie lub anulowaniu.',
                NEW.equipment_id, v_open_rental_id
                USING ERRCODE = '23514';
        END IF;
    END IF;

    IF NEW.purchase_date IS DISTINCT FROM OLD.purchase_date
       AND EXISTS (SELECT 1
                   FROM public.rental_items AS ri
                   JOIN public.rentals AS r ON r.rental_id = ri.rental_id
                   WHERE ri.equipment_id = NEW.equipment_id
                     AND NOT ri.is_cancelled
                     AND r.rental_date::date <= NEW.purchase_date) THEN
        RAISE EXCEPTION 'Egzemplarz % był wypożyczany w dniu % lub wcześniej.', NEW.equipment_id, NEW.purchase_date
            USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER equipment_check
    BEFORE INSERT OR UPDATE OF status, purchase_date ON public.equipment
    FOR EACH ROW EXECUTE FUNCTION public.trg_equipment_check();


-- ===== payments =====

CREATE OR REPLACE FUNCTION public.trg_payments_check()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    v_rental public.rentals%ROWTYPE;
BEGIN
    SELECT r.* INTO v_rental FROM public.rentals AS r WHERE r.rental_id = NEW.rental_id;
    IF NOT FOUND THEN
        RETURN NEW;  -- brak wypożyczenia zgłosi klucz obcy
    END IF;

    -- Po anulowaniu wolno jeszcze oddać klientowi wpłaconą kaucję.
    IF v_rental.is_cancelled AND NEW.type <> 'deposit_refund' THEN
        RAISE EXCEPTION 'Płatność nie może dotyczyć anulowanego wypożyczenia %.', NEW.rental_id
            USING ERRCODE = '23514';
    END IF;
    IF NEW.payment_date < v_rental.rental_date THEN
        RAISE EXCEPTION 'Płatność nie może być wcześniejsza niż wypożyczenie % (%).',
            NEW.rental_id, v_rental.rental_date
            USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER payments_check
    BEFORE INSERT OR UPDATE OF rental_id, payment_date, type ON public.payments
    FOR EACH ROW EXECUTE FUNCTION public.trg_payments_check();

COMMIT;
