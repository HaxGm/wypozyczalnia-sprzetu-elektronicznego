BEGIN;

DO $$
DECLARE
    v_role text;
BEGIN
    FOREACH v_role IN ARRAY ARRAY['rental_manager', 'rental_employee', 'rental_analyst'] LOOP
        IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = v_role) THEN
            EXECUTE format('CREATE ROLE %I NOLOGIN', v_role);
        END IF;
    END LOOP;
END;
$$;

-- Czysty start; domyślnie każdy (PUBLIC) może wywołać każdą funkcję
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM rental_manager, rental_employee, rental_analyst;
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA public
    FROM PUBLIC, rental_manager, rental_employee, rental_analyst;
GRANT USAGE ON SCHEMA public TO rental_manager, rental_employee, rental_analyst;

-- Kierownik
GRANT SELECT, INSERT, UPDATE, DELETE ON customers, equipment, rentals, rental_items, payments
    TO rental_manager;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO rental_manager;

-- Pracownik
GRANT SELECT ON customers, equipment, rentals, rental_items, payments TO rental_employee;
GRANT INSERT ON customers, rentals, rental_items, payments TO rental_employee;
GRANT UPDATE (first_name, last_name, address, phone_number, email, nip) ON customers TO rental_employee;
GRANT UPDATE (due_date, is_cancelled) ON rentals TO rental_employee;
-- penalty i status zmieniają triggery, które działają z prawami pracownika
GRANT UPDATE (return_date, return_notes, is_cancelled, penalty) ON rental_items TO rental_employee;
GRANT UPDATE (status) ON equipment TO rental_employee;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO rental_employee;

-- Analityk
GRANT SELECT ON equipment, rentals, rental_items, payments TO rental_analyst;
GRANT SELECT (customer_id, registration_date) ON customers TO rental_analyst;
GRANT EXECUTE ON FUNCTION
    calculate_penalty(numeric, date, timestamp), rental_summary(integer),
    rental_fee(integer), rental_deposit(integer), available_equipment(text)
    TO rental_analyst;

COMMIT;