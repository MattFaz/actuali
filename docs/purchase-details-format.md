# Purchase details in transaction notes

Append one four-line block after the user's text, separated by LF. Keep the block within 4,000 UTF-8 bytes and the 🛒 summary within 120 characters. Omit personal and payment details.

```text
Gift for Sam
🛒 Desk lamp
--- purchase-details:v1 ---
{"v":1,"merchant":"Example","charge_minor":-4200,"orders":[{"url":"https://shop.example/orders/1","items":[{"title":"Desk lamp","qty":1,"total_minor":4000}],"tax_minor":200}]}
--- end purchase-details ---
```

- Supply `v`, `orders`, each order's `items` and each item's `title` (100 characters). List up to 25 items across all orders. Count omitted items in `more_items`. Quantities start at 1.
- Use integer minor units in the budget currency. `charge_minor` defaults to the transaction amount (negative for purchases). Item and order `total_minor`, `tax_minor`, `shipping_minor` and `discount_minor` are positive amounts. Order `id` is a string. Order URLs require HTTPS without credentials.
- Set `allocation` to `order_context_only` or `unknown` for partial matches. Only `verified` (the default) shows a combined charge.
- Readers preserve unknown keys and text on either side. Invalid or unsupported payloads show only the summary. Missing or duplicate markers leave the whole note editable.
