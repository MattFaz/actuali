# AI feature evals

Cases with known answers for each AI feature, read by real models, with a
report of how each model did. For checking a feature's model still works, and
for comparing a candidate with it before switching.

Cloud evaluation calls the providers with your own keys, so it costs a little (cents on
Anthropic, a fraction of a cent on OpenRouter) and never runs in CI.

## Running

```bash
# Keyless, on a simulator with Apple Intelligence available. On iOS 27,
# compare native images with the Vision text path used on iOS 26.
dev/scripts/ai-eval.sh appleIntelligence:system appleIntelligence:ocr

export ANTHROPIC_API_KEY=sk-ant-...
export OPENROUTER_API_KEY=sk-or-...

# The models the feature ships with, for each provider you gave a key for
dev/scripts/ai-eval.sh

# Compare models: any number of provider:model pairs
dev/scripts/ai-eval.sh openrouter:openai/gpt-6-luna anthropic:claude-opus-5-5
```

Each case is read three times, because a model can be right once and wrong
the next (`AI_EVAL_RUNS=5` to change that). The report is printed and saved to
`reports/<feature>.md`:

| Provider | Model | Case | Passed | Avg time | Avg cost |
|---|---|---|---|---|---|
| OpenRouter | openai/gpt-6-luna | mixed-five | 3/3 | 5.6 s | $0.0007 |
| OpenRouter | openai/gpt-6-luna | **All cases** | **3/3 (100%)** | 5.6 s | $0.0007 |

A failed reading is listed underneath with what it got wrong. Cost is `n/a`
for an Anthropic model whose price isn't in `LLMProvider.prices(for:)`.

To switch a feature to a model that did better, change
`AIFeature.model(for:)` and its reference cost.

## Cases

One folder per feature, named as in `AIFeature`, with a folder per case.

### receiptImport

A case is its photos and a `case.json`:

- `images`: the photo files, in the order they are sent.
- `categories`: the budget categories offered to the model.
- `orders`: what a correct reading finds. For each: a word the `payee` must
  contain, the `date` as `YYYYMMDD` (or null), the `total` in cents, the `tip`
  in cents when the receipt shows one (left out, it isn't checked), which
  `images` show it (positions in the list above, from 0), and each item's
  price in `cents` with the `category` it should get.

A receipt that lists no items, such as a card slip, is expected to come back
as one item priced at the amount before the tip.

Grouping, photos, totals, tips, dates and item prices must be exact. Categories
pass at 80% or better, since some items fit more than one.

Real receipts are private: put cases made from your own photos in a `local`
folder inside the feature's, which git ignores. They run with the rest.

## Adding a feature's eval

Add its folder here and a test beside `ReceiptImportEvalTests` that decodes
its cases and scores a reply. `AIEval` supplies the rest: which models to run,
the keys, the case folders and the report.

AskActualiEvalTests checks month comparisons, merchant spending, purchase amounts and rejection of write requests. It also checks a year-to-date merchant lookup and an answer grounded in synthetic financial data.

MonthlyReviewEvalTests checks synthetic surplus and deficit summaries with qualitative trends alone and checks the exact amount in a detailed synthetic review.

RecurringEvalTests checks whether the model separates fixed recurring payments worth scheduling from everyday shopping that repeats, using synthetic payee names.

UnusualSpendingEvalTests checks which everyday reason the model picks for synthetic purchase and category alerts.

SmartInboxEvalTests checks which review task the model prioritizes using synthetic suggestion counts.

RuleSuggestionEvalTests checks whether the model flags broad merchants and recognizes specialist payees using synthetic names and categories.

PayeeCleanupEvalTests checks abbreviated merchant labels, store numbers and unknown merchants against synthetic payees.
