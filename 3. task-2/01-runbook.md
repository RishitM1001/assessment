# Runbook — Delayed Delivery Queue (SQS → Lambda → Partner API)

**Trigger:** 14:00 UTC concurrency rollout (20 → 100) on the delivery-notification Lambda.
**SLA breached:** oldest message should stay < 120 s.

---

## 1. Impact & backlog trend

**Observations (from the data, not inferred):**

| UTC | In/s | Sent/s | Oldest(s) | Partner 429/s | DLQ total |
|---|---|---|---|---|---|
| 13:55 | 30 | 30 | 8 | 0 | 0 |
| 14:05 | 80 | 48 | 146 | 31 | 4 |
| 14:15 | 35 | 22 | 410 | 65 | 39 |
| 14:20 | 35 | 21 | 530 | 68 | 61 |

- Oldest-message age breached the 120 s SLA between 13:55 and 14:05, and by 14:20 is **530 s — 4.4× the target**.
- Sent/s *fell* from 48 to 21 while In/s stayed flat (~35), i.e. effective throughput roughly halved mid-incident despite unchanged inbound volume.
- Attempted partner calls (Sent/s + 429/s) ≈ 89/s at 14:20 against a published 50/s limit — ~78% over cap, consistent with 100 concurrent workers each attempting ~1 call/s.
- DLQ accumulation is *accelerating*: +4 in the first 10 min, +57 in the next 10 min.
- Lambda errors ≈ 0; logs show repeated attempts on the same message within seconds; the handler catches HTTP 429, sends a duplicate copy of the message back to SQS, and returns success (acking/deleting the original).

**Leading hypothesis (not yet confirmed):** raising concurrency to 100 pushed call volume past the partner's 50 req/s limit; the handler's "catch 429 → requeue a copy → return success" pattern then amplifies the backlog, because each throttled message is replaced by a *new* message rather than being retried in place — so the queue is partly self-feeding, not just backlogged by raw volume.

**Two checks that could disprove this (do before committing to a fix):**
1. **Log query** — count partner-call attempts per business key (e.g. order/delivery ID) in the window:
   ```
   fields @timestamp, order_id
   | filter event_type = "partner_call_attempt"
   | stats count(*) as attempts by order_id
   | sort attempts desc | limit 20
   ```
   If most `order_id`s show ~1 attempt, duplication isn't the real driver and this is a plain rate/backpressure problem — not a requeue-amplification problem.
2. **SQS metrics check** — compare `NumberOfMessagesSent` (total messages entering the queue, including requeues) against the upstream In/s for the same window. If `NumberOfMessagesSent` is well above In/s, the queue is self-feeding via requeues (confirms the hypothesis); if they're roughly equal, the requeue path isn't adding volume and the fix should focus purely on throughput, not dedup.

## 2. First 15 minutes

- **Page:** the on-call engineer for this service, plus the engineer who shipped the 14:00 concurrency change (needed to approve/execute the revert). Do not page the partner — this is self-inflicted load, not a partner outage.
- **Needs approval:** nothing for the immediate mitigation below — reverting a same-day config change is a standard rollback. Purging/deleting any queue or DLQ messages *does* need approval (data-loss risk) and should wait until after investigation (see §3).
- **Reversible mitigation (do first):** reduce Lambda reserved concurrency back toward a level under the partner's 50 req/s cap (e.g. ~40–45, not all the way to 100). This is a config change, instantly reversible, and requires no deploy.
- **Would reverting to 20 workers drain the queue?** Not by itself. At concurrency 20 (~1 req/s/worker), throughput is ~20–30/s — close to the current 35/s inbound rate, so it stops the 429 storm and new duplication, but doesn't give enough *spare* throughput to work down the existing backlog (530 s oldest, 61 in DLQ) in any reasonable time, and if any 429s still slip through, the handler's requeue-and-ack bug keeps regenerating copies. Recommend reverting to a value just under the partner's limit (~40–45) **and** disabling the requeue-on-429 behavior (even a quick feature-flag/config disable) so the backlog can actually shrink rather than just stop growing.

## 3. Safe retries, dedup, and DLQ before replay

- **Stop manual requeue-on-429.** Let 429s raise/fail instead of being caught-and-requeued-as-success; rely on SQS's own visibility timeout + backoff + `maxReceiveCount` for retries, so retry counting and eventual DLQ routing happen through the standard path instead of being bypassed.
- **Cap outbound rate** below 50 req/s regardless of Lambda concurrency (e.g. a token-bucket/rate limiter in front of the partner call, or a conservative reserved-concurrency ceiling), so throughput can never again exceed the partner's limit.
- **Prevent duplicates** by keying each message on a stable business ID (order/delivery ID) and checking it against an idempotency store (e.g. DynamoDB conditional write) before calling the partner; use the same key as an idempotency header to the partner API if it supports one.
- **Before replaying the DLQ (61 and growing):** sample messages, group by business key to find duplicates, and check whether some already reached the partner successfully before the handler's own logic marked them as failed — don't blindly replay all 61, replay only the de-duplicated, confirmed-not-delivered set, at a rate safely under 50/s.

**Dashboard:** SQS `ApproximateAgeOfOldestMessage`, `ApproximateNumberOfMessagesVisible` (backlog depth), Lambda concurrent executions vs. configured limit, partner 429 rate, DLQ depth — one view, one time axis.

**Two actionable alerts:**
1. `ApproximateAgeOfOldestMessage` > 120 s for 2 min → page on-call with a link to this runbook.
2. Partner 429 rate > 5% of calls over 5 min → page on-call *before* the backlog balloons (would have fired well before 14:05 today).

**Measurable recovery criteria:** oldest-message age back under 120 s for 15 continuous minutes, partner 429/s at ~0 for 15 minutes, backlog depth trending back to pre-incident baseline, and DLQ growth stopped with every existing DLQ message triaged (replayed or confirmed-duplicate/dismissed).
