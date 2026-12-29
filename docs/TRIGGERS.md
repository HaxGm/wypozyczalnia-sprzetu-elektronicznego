# Triggery

## Uruchomienie

```bash
psql -d wypozyczalnia -v ON_ERROR_STOP=1 -f sql/04_triggers.sql
psql -d wypozyczalnia -v ON_ERROR_STOP=1 -f tests/sql/test_triggers.sql
```

Triggery wczytuje się po `sql/02_data.sql` i `sql/03_functions.sql`. Po ponownym uruchomieniu
`sql/01_schema.sql` trzeba je wczytać jeszcze raz. Gdy trigger odrzuca polecenie, zgłasza
błąd `23514` z opisem po polsku i nic nie zostaje zapisane.

## Lista triggerów

### `rental_items_check` (`rental_items`)

**Cel:** żeby do wypożyczenia trafił tylko wolny sprzęt, z poprawną stawką i karą.

**Działanie:** przy dodawaniu pozycji sprawdza, że:
- sprzęt ma status `available`,
- sprzęt został kupiony przed dniem wypożyczenia,
- wypożyczenie nie jest anulowane,
- egzemplarz nie jest w tym czasie w innym wypożyczeniu.

Potem kopiuje do pozycji stawkę i kaucję z `equipment`. Przy zmianie pozycji nie pozwala:
- zmienić sprzętu ani stawki,
- cofnąć zwrotu ani anulowania,
- zwrócić anulowanej pozycji ani anulować zwróconej,
- wpisać daty zwrotu sprzed daty wypożyczenia.

Za każdym razem liczy karę przez `calculate_penalty`.

### `rental_items_equipment_status` (`rental_items`)

**Cel:** żeby status sprzętu zawsze odpowiadał temu, czy sprzęt jest u klienta.

**Działanie:** po dodaniu pozycji ustawia sprzętowi status `rented`. Po zwrocie, anulowaniu
albo usunięciu pozycji przywraca `available`. Zmienia tylko sprzęt z tej jednej pozycji,
więc przy częściowym zwrocie reszta zostaje `rented`.

### `rentals_check` (`rentals`)

**Cel:** żeby wypożyczenie było zgodne z klientem i pozycjami.

**Działanie:** nie pozwala:
- utworzyć wypożyczenia przed datą rejestracji klienta,
- cofnąć anulowania,
- anulować wypożyczenia, z którego coś już wróciło.

Przy zmianie daty wypożyczenia sprawdza, czy nowa data pasuje do dat zakupu i zwrotu sprzętu.

### `rentals_propagate` (`rentals`)

**Cel:** żeby zmiana całego wypożyczenia przeszła na jego pozycje.

**Działanie:** po anulowaniu wypożyczenia anuluje wszystkie jego pozycje, co przez
`rental_items_equipment_status` zwalnia sprzęt. Po zmianie `due_date` przelicza kary
pozycji już zwróconych.

### `equipment_check` (`equipment`)

**Cel:** żeby nie dało się ręcznie zepsuć statusu sprzętu.

**Działanie:** nie pozwala:
- ręcznie ustawić `rented`,
- zmienić statusu sprzętu, który jest u klienta,
- przywrócić do obiegu sprzętu `retired`,
- przesunąć daty zakupu na dzień wypożyczenia egzemplarza albo później.

### `payments_check` (`payments`)

**Cel:** żeby płatność dotyczyła prawdziwego, nieanulowanego wypożyczenia.

**Działanie:** odrzuca płatność z datą wcześniejszą niż wypożyczenie oraz płatność za anulowane
wypożyczenie. Wyjątkiem jest zwrot kaucji (`deposit_refund`), bo kaucję wpłaconą przed anulowaniem
trzeba oddać klientowi. Anulować wypożyczenie, które ma już płatności, wolno; płatności zostają w bazie.
