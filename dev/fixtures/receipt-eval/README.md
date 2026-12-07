# Receipt reading eval

Photos with known answers, for checking that an AI provider's model still
reads orders correctly: before changing a model, or when one is retired.

It calls the real providers with your own keys, so it costs a little (a few
cents on Anthropic, a fraction of a cent on OpenRouter) and never runs in CI.

```bash
TEST_RUNNER_RECEIPT_EVAL_ANTHROPIC_KEY=sk-ant-... \
TEST_RUNNER_RECEIPT_EVAL_OPENROUTER_KEY=sk-or-... \
dev/scripts/sim-test.sh any -only-testing:ActualiTests/ReceiptEvalTests
```

Give one key to check one provider. Each case is read three times, because a
model can be right once and wrong the next; set `TEST_RUNNER_RECEIPT_EVAL_RUNS`
to change that. The test log has a line per reading with its time and cost.

## Cases

A case is a folder with its photos and a `case.json`:

- `images`: the photo files, in the order they are sent.
- `categories`: the budget categories offered to the model.
- `orders`: what a correct reading finds. For each: a word the `payee` must
  contain, the `date` as `YYYYMMDD` (or null), the `total` in cents, which
  `images` show it (positions in the list above, from 0), and each item's
  price in `cents` with the `category` it should get.

Grouping, photos, totals, dates and item prices must be exact. Categories
pass at 80% or better, since some items fit more than one.

Real receipts are private: put cases made from your own photos in `local/`,
which git ignores. They run with the rest.
