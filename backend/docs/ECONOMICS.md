# Production economics

```
User pays pack price
        │
        ▼
Paystack charges card / transfer
        │
        ▼
Money settles in YOUR Paystack merchant account (full amount)
        │
        ▼
Backend verifies transaction (status=success, amount match)
        │
        ▼
Backend allocates Decart operating budget
   decart_budget_usd = revenue_usd × (1 − PLATFORM_MARGIN_RATIO)
   (internal prepaid allowance; real Decart usage bills DECART_API_KEY)
        │
        ▼
Backend credits user platform tokens (pack.credits)
        │
        ▼
User starts morph → backend proxies Decart WS with YOUR API key
        │
        ▼
Each generation second:
  • debit user tokens @ CREDITS_PER_SECOND
  • debit platform Decart budget @ DECART_USD_PER_SECOND
        │
        ▼
User tokens OR Decart budget hit 0 → session force-closed
```

Desktop never settles money or holds Decart keys.

Keep the Decart platform account funded (pay-as-you-go on platform.decart.ai).
The internal wallet prevents selling more morph time than collected revenue supports after margin.

## Catalog invariant and production fail-closed gate

For every token pack, annual activation plan, credit plan, and the starter pack:

```text
funded_seconds = actual_revenue_usd × (1 − PLATFORM_MARGIN_RATIO)
                 ÷ DECART_USD_PER_SECOND
sold_seconds   = pack_credits ÷ CREDITS_PER_SECOND

REQUIRED: sold_seconds <= funded_seconds
```

Token packs have both a USD list price and a fixed NGN kobo charge. Startup uses
the lower of those two actual revenues (NGN converted with `USD_NGN_RATE`) so a
currency choice cannot bypass the invariant. Other plan-order NGN charges are
calculated from the same configured rate at order creation.

`Config::validate()` rejects every underfunded production configuration before
MongoDB is contacted, and the startup boundary repeats that guard. The error
lists each offending catalog entry with its funded and sold seconds. Production
therefore has no warn-only outcome. Development retains warnings so local
pricing experiments remain visible; setting `RUST_ENV=development` is not an
allowed production workaround.

## Valid shipped example

The following values are valid for the complete catalog shipped in this tree:

```dotenv
CREDITS_PER_SECOND=6.0
DECART_USD_PER_SECOND=0.02
PLATFORM_MARGIN_RATIO=0.35
USD_NGN_RATE=1600
```

The limiting Stage token pack grants 8,000 credits, so it sells 1,333.33
standard-tier seconds. Its USD price funds 1,462.50 seconds. Its fixed NGN price
is the lower-revenue case at the example FX rate and funds 1,371.09 seconds,
still above the sold amount. All other shipped entries also pass the same check.

Do not copy `CREDITS_PER_SECOND=2.0` from older configurations: it underfunds
multiple packs and production now refuses it. Changing upstream cost, margin,
FX, catalog credits, or pricing requires rerunning the production config gate:

```bash
cd backend
ENV_FILE=.env.production bash scripts/check-config.sh release
```

The static duration labels in the Secondary plan catalog reflect the shipped
6 credits/second default. Clients should use the runtime
`settings/credit-burn-rate` value for exact current-balance estimates; HD also
applies `HD_CREDIT_MULTIPLIER` and therefore has a shorter credit-funded duration.
