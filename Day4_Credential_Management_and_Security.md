# Day 4 — Credential Management & Security
**Time budget:** ~75–90 min | **Goal:** Explain, and demonstrate, how Terraform authenticates to AWS in a way that has zero long-lived secrets — this maps directly onto your existing OIDC/GitHub Actions experience, so lean on that.

---

## 1. Why this matters

You already do OIDC-based GitHub Actions auth for your Bedrock PR-review pipeline. Terraform credential management is the **same pattern applied to `terraform apply`** — this is one of your strongest possible interview stories if you frame it right.

---

## 2. Concept: The AWS Credential Chain (know this cold)

The AWS provider resolves credentials in this order (first match wins):
1. Explicit `provider "aws" { access_key = ... }` (never do this — hardcoded secrets)
2. Environment variables: `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN`
3. Shared credentials file (`~/.aws/credentials`) with `AWS_PROFILE`
4. **`assume_role` block** in the provider config
5. **Web identity token** (OIDC — what CI should use)
6. EC2 instance metadata / ECS task role / EKS IRSA (when running Terraform itself from within AWS compute)

**Golden rule for interviews**: *"We never use long-lived IAM user access keys for Terraform, anywhere — local or CI."*

---

## 3. Concept: OIDC Federation for CI/CD (GitHub Actions → AWS, no stored secrets)

This is the enterprise-standard replacement for storing `AWS_ACCESS_KEY_ID`/`AWS_SECRET_ACCESS_KEY` as GitHub secrets.

### How it works
1. AWS trusts GitHub's OIDC provider (`token.actions.githubusercontent.com`) via an IAM **Identity Provider** resource
2. An IAM role has a **trust policy** that only allows assumption by tokens from a specific repo/branch
3. GitHub Actions requests a short-lived OIDC token, exchanges it for temporary AWS credentials (STS) — no secret ever stored anywhere

```hcl
# OIDC provider trust — created once per AWS account
resource "aws_iam_openid_connect_provider" "github" {
  url             = "https://token.actions.githubusercontent.com"
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = ["6938fd4d98bab03faadb97b34396831e3780aea1"]  # GitHub's OIDC thumbprint
}

data "aws_iam_policy_document" "github_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    # CRITICAL: restrict WHICH repo/branch can assume this role.
    # Without this condition, ANY repo in GitHub could assume your AWS role.
    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:myorg-org/terraform-infra:ref:refs/heads/main"]
    }
  }
}

resource "aws_iam_role" "github_actions_terraform" {
  name               = "github-actions-terraform-apply"
  assume_role_policy = data.aws_iam_policy_document.github_trust.json

  # Short max session duration — least privilege in time, not just scope
  max_session_duration = 3600
}
```

```hcl
# Least-privilege policy — scope down to exactly what this pipeline provisions
resource "aws_iam_role_policy" "terraform_scoped" {
  name = "terraform-vpc-eks-scope"
  role = aws_iam_role.github_actions_terraform.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "ec2:*Vpc*", "ec2:*Subnet*", "ec2:*RouteTable*", "ec2:*NatGateway*",
          "eks:*", "iam:GetRole", "iam:PassRole"
        ]
        Resource = "*"   # In production, scope Resource ARNs further where the API allows it
      }
    ]
  })
}
```

### GitHub Actions workflow side
```yaml
# .github/workflows/terraform-apply.yml
permissions:
  id-token: write   # required to request the OIDC token
  contents: read

jobs:
  terraform:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: aws-actions/configure-aws-credentials@v4
        with:
          role-to-assume: arn:aws:iam::123456789012:role/github-actions-terraform-apply
          aws-region: eu-central-1
          # No access key, no secret key — the role trust policy + OIDC token IS the auth
      - uses: hashicorp/setup-terraform@v3
      - run: terraform init
      - run: terraform plan -out=tfplan
      - run: terraform apply tfplan
```

---

## 4. Concept: Local Developer Credential Management

For local `plan`/`apply` (dev/testing), the pattern is **AssumeRole via named profile**, never static keys:

```ini
# ~/.aws/config
[profile myorg-dev]
role_arn       = arn:aws:iam::111111111111:role/TerraformDeveloperRole
source_profile = myorg-sso
region         = eu-central-1

[profile myorg-sso]
sso_start_url  = https://myorg.awsapps.com/start
sso_region     = eu-central-1
sso_account_id = 111111111111
sso_role_name  = DeveloperAccess
```
```bash
aws sso login --profile myorg-sso
export AWS_PROFILE=myorg-dev
terraform plan
```
This gives you **short-lived, MFA-backed, auditable-in-CloudTrail** credentials — zero static secrets on your laptop.

Or, entirely in Terraform HCL:
```hcl
provider "aws" {
  region = "eu-central-1"

  assume_role {
    role_arn     = "arn:aws:iam::111111111111:role/TerraformDeveloperRole"
    session_name = "terraform-local-plan"
  }
}
```

---

## 5. Concept: Handling Secrets THAT LIVE INSIDE Terraform config (DB passwords, API keys, etc.)

Never do this:
```hcl
# NEVER — plaintext secret in HCL, gets written into state in plaintext too
resource "aws_db_instance" "bad_example" {
  password = "SuperSecret123!"
}
```

### Option A — Pull from AWS Secrets Manager / SSM Parameter Store (most common enterprise pattern)
```hcl
data "aws_secretsmanager_secret_version" "db_password" {
  secret_id = "prod/rds/app-db-password"
}

resource "aws_db_instance" "app" {
  # ...
  password = data.aws_secretsmanager_secret_version.db_password.secret_string
}
```
**Caveat you should say out loud in an interview**: the value is still written into the Terraform **state file** in plaintext (state is not encrypted at the field level — only your backend transport/storage encryption protects it). This is exactly why S3 state bucket encryption + strict IAM access to the state bucket (Day 1) is a *security control*, not just hygiene.

### Option B — HashiCorp Vault provider (dynamic, short-lived secrets — best practice at scale)
```hcl
provider "vault" {
  address = "https://vault.myorg.internal:8200"
}

data "vault_generic_secret" "db_creds" {
  path = "secret/data/prod/rds"
}

resource "aws_db_instance" "app" {
  username = data.vault_generic_secret.db_creds.data["username"]
  password = data.vault_generic_secret.db_creds.data["password"]
}
```
Vault can also issue **dynamic, auto-expiring** AWS IAM credentials on demand (`vault_aws_access_credentials`) — the gold standard, since even the credential Terraform uses to run is short-lived and unique per run.

### Marking variables sensitive (hides from CLI output — NOT from state)
```hcl
variable "db_password" {
  type      = string
  sensitive = true
}

output "connection_string" {
  value     = "postgres://user:${var.db_password}@${aws_db_instance.app.endpoint}"
  sensitive = true   # required, or Terraform errors: derived value contains a sensitive value
}
```
**Interview trap**: *"Does `sensitive = true` encrypt the value?"* → **No.** It only redacts it from `plan`/`apply` console output and logs. The value is still stored in cleartext inside the state file. State encryption at rest (backend) is the real protection.

---

## 6. Hands-On Exercise (do today)

1. Create the OIDC provider + IAM role + scoped policy above in your sandbox account
2. Set up a tiny GitHub Actions workflow (even in a throwaway repo) using `aws-actions/configure-aws-credentials` with `role-to-assume` — confirm `aws sts get-caller-identity` inside the job shows the assumed role, with **zero secrets in the repo**
3. Create a secret in AWS Secrets Manager (`aws secretsmanager create-secret --name test/tf-secret --secret-string "hello"`), then read it via `data "aws_secretsmanager_secret_version"` in a plan and confirm it resolves
4. Mark a variable `sensitive = true`, run `terraform apply`, confirm it's redacted in console output, then run `terraform show` and observe it's plaintext in state — see this gap yourself

---

## 7. Best Practices Checklist (Day 4)

- [ ] Zero long-lived IAM access keys anywhere — local devs use SSO+AssumeRole, CI uses OIDC
- [ ] OIDC trust policy scoped to specific repo/branch (`sub` condition) — never wide open
- [ ] IAM roles for Terraform scoped to least privilege per pipeline/component, short `max_session_duration`
- [ ] Never hardcode secrets in HCL — pull from Secrets Manager/SSM/Vault
- [ ] Understand & communicate that `sensitive = true` ≠ encryption — state bucket encryption is the real control
- [ ] Restrict IAM access to the state bucket/DynamoDB table itself (it contains all your secrets in plaintext)
- [ ] Consider Vault dynamic secrets for the highest-sensitivity workloads (DB creds, API keys)

---

## 8. Interview Questions — Day 4

1. **Q: How does your CI pipeline authenticate to AWS to run `terraform apply`, and why not just use an IAM user's access keys stored as a GitHub secret?**
   *Model answer:* OIDC federation — GitHub's OIDC provider is trusted by an IAM role via a scoped trust policy (repo/branch condition), and `aws-actions/configure-aws-credentials` exchanges the workflow's OIDC token for short-lived STS credentials. No static secret exists to leak, rotate, or accidentally commit.

2. **Q: If someone hardcodes a database password directly in HCL, what are ALL the places that secret now lives?**
   *Model answer:* The `.tf` file itself (if committed — huge exposure), the state file (in plaintext, regardless of `sensitive`), and potentially CI logs if not marked sensitive. Correct approach: pull from Secrets Manager/Vault at apply time, mark any derived output `sensitive = true`, and ensure the state backend itself is encrypted and access-restricted.

3. **Q: Does marking a Terraform variable `sensitive = true` protect it in the state file?**
   *Model answer:* No — it only suppresses the value from CLI/plan output and logs. The real value is still stored in plaintext within the state file's JSON. Protection comes from encrypting the backend (e.g., S3 SSE-KMS) and tightly scoping IAM access to that bucket.

4. **Q: Explain the trust policy condition that restricts which GitHub repo/branch can assume your Terraform IAM role via OIDC.**
   *Model answer:* A `StringLike` condition on `token.actions.githubusercontent.com:sub` matching `repo:org/repo:ref:refs/heads/main` (or similar) — ensures only workflows running from that exact repo and branch can exchange their OIDC token for this role's credentials, preventing any other GitHub repo/org from assuming it even though the OIDC provider trust exists at the account level.

5. **Q: What's the difference between using Secrets Manager as a data source vs. using Vault's dynamic secrets engine for AWS credentials?**
   *Model answer:* Secrets Manager gives you a **static** secret you fetch and use (e.g., a DB password someone set) — it doesn't expire automatically. Vault's dynamic secrets engine can generate a **brand-new, auto-expiring** credential (IAM user/STS token, DB user) per Terraform run — nothing long-lived exists at all, and Vault can auto-revoke on lease expiry.

6. **Q: How do you scope IAM permissions for a Terraform CI pipeline that provisions EKS + VPC, following least privilege?**
   *Model answer:* Separate IAM roles per pipeline/component where feasible (network pipeline vs EKS pipeline), scoped to only the actions/resources that component provisions, short session duration, and ideally resource-level ARN conditions or tagging conditions (`aws:ResourceTag`) rather than blanket `Resource = "*"`.

---

## 9. One-liners you can use verbatim

> *"We use the exact same OIDC federation pattern for Terraform CI that I already built for our Bedrock PR-review pipeline — GitHub Actions exchanges a short-lived OIDC token for a scoped IAM role via STS, so there's no static AWS access key anywhere in our repos or secrets store."*

> *"Marking a variable `sensitive` only hides it from console output — it's still plaintext in state — so the real security boundary is encrypting the state bucket with KMS and tightly restricting who can read it."*

---

**Tomorrow (Day 5):** Full hands-on build — a production-grade, multi-AZ VPC module with NAT, route tables, and security groups, provisioned end-to-end in your AWS account.
