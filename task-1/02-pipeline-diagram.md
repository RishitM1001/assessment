# Task 1 — CI/CD Pipeline Flow

```mermaid
flowchart TD
    A[Commit to main] --> B[CI: run unit + integration tests]
    B -->|tests fail| B_FAIL[Pipeline stops<br/>notify author]
    B -->|tests pass| C[Build container image]
    C --> D[Push image to ECR, tag = commit SHA]
    D --> E[Deploy to Staging ECS service]
    E --> F[Run smoke tests against Staging]
    F -->|smoke tests fail| B_FAIL
    F -->|smoke tests pass| G[Deploy to Production<br/>rolling update, new task definition revision]
    G --> H{ALB health check<br/>on new tasks}
    H -->|Healthy: 2/2 checks pass| I[Shift 100% traffic to new tasks<br/>mark deploy successful]
    H -->|Unhealthy: health check fails| J[Automatic rollback:<br/>redeploy previous task definition revision]
    J --> K[ALB re-points to last-known-good tasks]
    K --> L[Alert on-call: deploy rolled back]
    I --> M[Daily release complete]

    classDef untested fill:#fff3cd,stroke:#997404,color:#664d03;
    class F,J,K untested;
```

**Successful release path:** A → B → C → D → E → F → G → H → I → M.

**Rollback path:** A → B → C → D → E → F → G → H → J → K → L.

**Labelled as pseudocode / untested in this design** (no live deployment was built, so these are specified but not exercised):
- `F` — the smoke-test suite against Staging (endpoints and expected responses are pseudocode only).
- `J`/`K` — the automatic-rollback trigger and traffic re-pointing logic (described at the design level; not run against a real ECS service here).
