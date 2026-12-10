# Wygenerowane dane

Firma rozpoczęła działalność 26.11.2024. Stała data odniesienia generatora to
26.11.2026, więc historia obejmuje dwa lata. Wspólna stała `BUSINESS_START`
w `scripts/common.py` określa najwcześniejszą datę rejestracji klienta i wypożyczenia.
Sprzęt mógł zostać kupiony przed otwarciem firmy, ale może być wypożyczony dopiero
od dnia następującego po zakupie i nie wcześniej niż w dniu rejestracji klienta.

Dane są fikcyjne (biblioteka Faker, lokalizacja `pl_PL`), ale spełniają reguły opisane
w [SCHEMA.md](SCHEMA.md). Ziarno (`SEED = 676767`) i data odniesienia (`TODAY = 26.11.2026`)
są stałymi w `scripts/common.py`.

| Tabela | Liczba wierszy |
| --- | ---: |
| `customers` | 200 |
| `equipment` | 150 |
| `rentals` | 1000 |
| `rental_items` | 1724 |
| `payments` | 3038 |

## Klienci

- Około 20% to klienci biznesowi z poprawnym numerem NIP (z cyfrą kontrolną); pozostali mają `nip = NULL`.
- Telefon ma 9 cyfr; około 30% numerów zapisano z prefiksem `+48`.
- E-mail powstaje z imienia i nazwiska (bez polskich znaków) i jest unikalny. Klienci biznesowi
  mają adres w domenie firmowej, pozostali w darmowej domenie pocztowej.
- Data rejestracji jest losowa z okresu działalności; `customer_id` rośnie razem z datą rejestracji.

## Sprzęt

- Katalog zawiera 15 rzeczywistych modeli, po 3 w kategoriach `laptop`, `camera`, `projector`,
  `console`, `drone`; każdy model ma 10 egzemplarzy. Ceny i numery seryjne są fikcyjne.
- Data zakupu jest losowa z trzech lat przed datą odniesienia.
- Przez całą historię wszystkie egzemplarze są w obiegu. Statusy odpowiadają stanowi na dzień
  odniesienia i są nadawane dopiero po wygenerowaniu wypożyczeń:
  - `rented`: egzemplarze z niezwróconych, nieanulowanych pozycji (`return_date = NULL`),
  - `maintenance` (około 5%) i `retired` (około 3%): losowane spośród pozostałych, więc nie mają
    otwartego wypożyczenia, a ich historia kończy się zwrotem,
  - `available`: reszta.

## Wypożyczenia

- Wypożyczenie zaczyna się w godzinach pracy (9:00–18:59) między otwarciem firmy a dniem
  przed datą odniesienia. Klient musi być już zarejestrowany, a sprzęt kupiony co najmniej dzień wcześniej.
- Planowany czas wypożyczenia to 1–14 dni. Wypożyczenie obejmuje 1–4 egzemplarze, najczęściej jeden.
- Ten sam egzemplarz nie może być w dwóch wypożyczeniach jednocześnie.
- Około 5% wypożyczeń jest anulowanych: wszystkie ich pozycje są anulowane, nie mają daty zwrotu
  ani płatności. W około 8% pozostałych wypożyczeń z co najmniej dwiema pozycjami anulowana jest jedna pozycja.
- Około 20% zwrotów jest spóźnionych o 1–10 dni; pozostałe wracają najpóźniej w dniu `due_date`.
- W około 15% wypożyczeń z co najmniej dwiema nieanulowanymi pozycjami część pozycji (co najmniej
  jedna, ale nie wszystkie) wraca wcześniej niż reszta, najwcześniej dzień po wypożyczeniu.
  Zdarza się to także w wypożyczeniach otwartych: część sprzętu już wróciła, reszta jeszcze nie.
  Egzemplarz zwrócony wcześniej można od razu wypożyczyć ponownie.
- Wypożyczenie jest otwarte (któraś nieanulowana pozycja ma `return_date = NULL`), jeśli planowany zwrot wypada po dacie
  odniesienia. Dodatkowo około 10% wypożyczeń z ostatnich 45 dni nie zostało jeszcze zwróconych,
  część z nich jest przetrzymana po `due_date`.
- Przy około 15% zwróconych pozycji zapisano uwagę o stanie sprzętu (`return_notes`).

## Płatności

Płatności dotyczą tylko nieanulowanych wypożyczeń, a kwoty liczone są z nieanulowanych pozycji.

| Typ | Kwota | Data |
| --- | --- | --- |
| `rental_fee` | suma `daily_rate` pozycji × planowana liczba dni (`due_date` − dzień wypożyczenia) | przy wypożyczeniu |
| `deposit` | suma kaucji pozycji | przy wypożyczeniu |
| `deposit_refund` | suma kaucji zwracanych pozycji | przy zwrocie pozycji |
| `penalty` | suma kar zwracanych pozycji, tylko gdy jest większa od zera | przy zwrocie pozycji |

- Pozycje zwrócone w tej samej chwili rozliczane są jedną płatnością `deposit_refund` i jedną `penalty`.
  Gdy pozycje wracają w różnym czasie, wypożyczenie ma kilka takich płatności.
- Opłata obejmuje cały planowany okres; wcześniejszy zwrot, także pojedynczej pozycji, nie obniża ceny.
- Kaucja jest zwracana w całości, także gdy przy zwrocie zapisano uwagę o uszkodzeniu (uproszczenie).
- Kara wynosi dni opóźnienia × `daily_rate` × 1,5. Opłata `rental_fee` obejmuje tylko planowany
  okres, więc bez mnożnika dzień spóźnienia kosztowałby tyle samo co zwykły dzień wypożyczenia
  i nie byłby żadną karą. Mnożnik 1,5 to zwykła stawka plus 50% narzutu.
- Sposób płatności jest losowany: karta 45%, BLIK 25%, gotówka 15%, przelew 15%. Zwrot kaucji
  odbywa się tym samym sposobem co wpłata, a sposób zapłaty kary losowany jest osobno.
