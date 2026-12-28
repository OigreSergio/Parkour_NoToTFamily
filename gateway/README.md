# Gateway

Sta fra il browser e Supabase. Il browser riceve solo un cookie `HttpOnly`; chiavi e
token restano qui. Gira su Cloudflare Workers (piano gratuito), senza librerie a runtime.

```
browser ──cookie──▶ gateway ──token dell'utente──▶ Supabase (decidono le RLS)
                       └─────chiave segreta──────▶ solo funzioni gw_*, Auth, file
```

| Richiesta | Dove |
| --- | --- |
| Password solo come hash | Supabase Auth (bcrypt). Il gateway non le salva né le scrive nei log |
| 5 errori → email «sei tu?» | `gw_login_begin`, `gw_login_failed`, `auth.ts` |
| «No» → fuori chi attacca | `gw_alert_answer`: chiude tutte le sessioni, blocca dispositivo (1 anno) e indirizzo (24 ore); se era entrato, annulla la password |
| Link di reset | 30 minuti, una volta sola, vale solo l'ultimo |
| Cookie | `__Host-`, `Secure`, `HttpOnly`, `SameSite=Lax` |
| CSRF | `Origin`, `Sec-Fetch-Site` e token legato a sessione e dispositivo |
| XSS | `html.ts` codifica tutto; pagine senza JavaScript e CSP che lo vieta |
| Ognuno vede solo il suo | policy RESTRICTIVE in `0012_accesso_sicuro.sql` |
| Admin | ruolo riletto a ogni richiesta, 404 agli altri, sessione di 12 ore |
| File | tipo dai byte, 5 MB, 10.000 px, metadati rimossi, bucket privato |
| Prezzi | dal database; un prezzo nella richiesta la fa rifiutare |
| Limiti | `gw_rate_hit`: accesso, iscrizione, reset, commenti, file, ordini, tabelle |
| Configurazione sbagliata | `config.ts` rifiuta di partire (debug, http, chiavi scambiate) |
| File privati nel sito | `scripts/check_public.ts` blocca la pubblicazione |

## API per l'app

Stesso dominio, quindi il cookie parte da solo. `GET /api/session` restituisce utente e
token CSRF, da rimandare in `X-CSRF-Token` nelle richieste che modificano.
`/api/db/<tabella>` accetta la sintassi di PostgREST. Per accedere, l'app apre `/accedi`.
Non è previsto il realtime (WebSocket): la chat deve rileggere a intervalli.

## L'app

`npm run deploy` compila `mobile/` con `scripts/build_app.sh` e la mette in `public/`.
Senza account l'app non riceve nessun dato. La mappa si apre dopo la presa d'atto
sulla sicurezza, che è salvata nel database.

`npm run e2e` usa l'app compilata in un browser vero, dall'accesso al profilo.

## Prove

`npm test` avvia il Worker in `workerd` e usa un PostgreSQL vero. Supabase Auth, PostgREST
e lo storage sono sostituiti da `test/harness.ts`: il collaudo su un progetto Supabase di
prova resta da fare.
