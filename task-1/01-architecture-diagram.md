# Task 1 — Deployment Architecture

## Flow diagram

```mermaid
flowchart TB
    U[Student browser] -->|HTTPS 443| R53[Route 53<br/>DNS: portal.college.edu]
    R53 --> ALB[Application Load Balancer<br/>public subnets AZ-a + AZ-b<br/>SG: allow 443 from 0.0.0.0/0]

    subgraph AZ_A[Availability Zone A]
        direction TB
        PUBA[Public subnet A] --- ALB
        PRIVA[Private subnet A]
        APP_A[ECS Fargate tasks<br/>SG: allow app-port from ALB-SG only]
        NAT_A[NAT Gateway A]
        PRIVA --> APP_A
        PRIVA --> NAT_A
    end

    subgraph AZ_B[Availability Zone B]
        direction TB
        PUBB[Public subnet B] --- ALB
        PRIVB[Private subnet B]
        APP_B[ECS Fargate tasks<br/>SG: allow app-port from ALB-SG only]
        NAT_B[NAT Gateway B]
        PRIVB --> APP_B
        PRIVB --> NAT_B
    end

    ALB -->|target group, health check /healthz| APP_A
    ALB -->|target group, health check /healthz| APP_B

    APP_A -->|5432, SG: allow from App-SG only| RDS_P[(RDS PostgreSQL<br/>Primary — AZ-a)]
    APP_B -->|5432, SG: allow from App-SG only| RDS_P
    RDS_P -.sync replication.-> RDS_S[(RDS PostgreSQL<br/>Standby — AZ-b<br/>Multi-AZ)]

    APP_A --> SM[Secrets Manager<br/>DB credentials]
    APP_B --> SM
    NAT_A --> IGW[Internet Gateway]
    NAT_B --> IGW
```

**Routes / ports / sources**
- Internet → ALB: 443 only, source `0.0.0.0/0`.
- ALB → ECS tasks: app port (e.g. 8080) only, source = ALB security group (not the internet).
- ECS tasks → RDS: 5432 only, source = App security group. RDS has no public route; it sits in private DB subnets with no NAT/IGW route at all.
- ECS tasks → internet (for pulling images, calling Secrets Manager, etc.): via NAT Gateway in the *same* AZ as the task, so a single NAT/AZ failure doesn't take down the other AZ's egress.
- Public subnets hold only the ALB and NAT Gateways; application and database subnets are private with no direct internet route.

## Scaling

- **Scheduled scaling**: since the 200 req/s burst is known in advance (09:00, 30 min), set a scheduled scaling action to raise the ECS service's minimum task count shortly before 09:00, rather than relying only on reactive scaling that would lag behind a 10x step change.
- **Target-tracking scaling**: layered on top, tracking ALB `RequestCountPerTarget` (or CPU) to absorb any variance above the scheduled baseline and to scale back down after the window closes.
- Tasks are split evenly across both AZs behind one ALB target group, so capacity (and the burst) is shared across zones rather than one zone being forced to carry the whole spike.

## IAM

- **ECS task execution role**: only `ecr:GetDownloadUrlForLayer`/`BatchGetImage` (pull the app image) and `logs:CreateLogStream`/`PutLogEvents` (ship logs) — nothing else.
- **ECS task role** (used by the running app): scoped to `secretsmanager:GetSecretValue` for exactly the one DB-credentials secret ARN, plus write access to the one CloudWatch log group/X-Ray. No `*` resource, no IAM/EC2 permissions.
- **CI/CD deploy role**: permission to push to one ECR repo and update one ECS service/task definition family — not account-wide deploy rights.
- No human or service role gets long-lived AWS access keys; CI/CD assumes a role via OIDC.

## Cost trade-off

Fargate (serverless containers) is chosen over a self-managed EC2 Auto Scaling group: Fargate costs more per vCPU-hour, but since the 10x spike is a single 30-minute daily window, Fargate lets the service scale the *exact* burst capacity up and back down again without paying for idle EC2 instances sized for peak the other 23.5 hours a day. The trade-off is less control over the underlying host and slightly higher steady-state unit cost — acceptable here because steady-state traffic (20 req/s) is low and the expensive part of the day is short-lived.
