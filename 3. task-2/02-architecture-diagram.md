# Task 2 — Architecture Flow Diagram

```mermaid
flowchart TD
    SQS[(Main SQS queue)] --> L[Lambda handler<br/>concurrency: 100 as of 14:00 rollout]
    L -->|HTTP call, 1 per message| P[Partner API<br/>limit: 50 req/s]

    P -->|200 OK| SUCCESS[Notification delivered<br/>message deleted from queue]
    P -->|HTTP 429| CUR1[CURRENT: handler catches 429]

    subgraph CURRENT_LOOP[Current retry loop — believed to be the bug]
        CUR1 --> CUR2[Send a NEW duplicate message to the same SQS queue]
        CUR2 --> CUR3[Return success to SQS<br/>original message is ack'd/deleted]
        CUR3 -.feeds back into.-> SQS
    end

    SQS -->|same path, new copy| L

    classDef assumption fill:#fff3cd,stroke:#997404,color:#664d03;
    class CUR1,CUR2,CUR3 assumption;
```

**Note:** the loop above is the *current, believed-faulty* behavior — it bypasses SQS's own retry/visibility-timeout mechanism entirely, since the handler acks the original message instead of letting it fail. This is a hypothesis pending the two checks in the runbook (§1), marked as an **assumption** (yellow) until confirmed by the log/metric checks.

```mermaid
flowchart TD
    SQS2[(Main SQS queue)] --> L2[Lambda handler<br/>reserved concurrency capped below 50 req/s]
    L2 -->|HTTP call, rate-limited| P2[Partner API<br/>limit: 50 req/s]

    P2 -->|200 OK| S2[Notification delivered<br/>message deleted from queue]
    P2 -->|HTTP 429 or error| F2[PROPOSED: handler raises failure<br/>no manual requeue, no ack]

    F2 --> VT[Message becomes visible again<br/>after visibility timeout + backoff]
    VT --> SQS2

    F2 --> RC{Receive count ><br/>maxReceiveCount?}
    RC -->|No| VT
    RC -->|Yes, assumption: redrive policy threshold TBD| DLQ[(Dead-letter queue)]

    DLQ --> INV[Manual investigation:<br/>dedupe by business key,<br/>check partner-side success,<br/>confirm idempotency key support — assumption]
    INV --> REPLAY[Controlled replay<br/>rate-limited below 50 req/s]
    REPLAY --> SQS2

    SQS2 -. CloudWatch Alarm: oldest age > 120s .-> SNS[SNS topic]
    P2 -. CloudWatch Alarm: 429 rate > 5% .-> SNS
    DLQ -. CloudWatch Alarm: DLQ depth increasing .-> SNS
    SNS --> PD[PagerDuty / Opsgenie]
    PD --> ONCALL[On-call engineer]

    classDef assumption fill:#fff3cd,stroke:#997404,color:#664d03;
    class RC,INV assumption;
```

**Assumptions marked above (unverified in this exercise):**
- The exact `maxReceiveCount` / redrive-policy threshold for the main queue is not given in the incident data; a value needs to be confirmed or set.
- Whether the partner API supports an idempotency key for safe de-duplicated replay is unverified — assumed not yet confirmed.
- Whether the queue is standard or FIFO SQS is unverified; the proposed path assumes standard SQS with visibility-timeout-based retry (a FIFO queue with message-group ordering would need the same logic adapted per group).
