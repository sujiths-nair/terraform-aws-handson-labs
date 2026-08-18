# Day 3 — State File Deep Dive: Locking, Drift, Surgery, and Workspaces
**Time budget:** ~75–90 min | **Goal:** Be able to confidently fix a broken/mismatched state file live in an interview scenario question — this is where senior candidates separate from mid-level.

---

## 1. Why this matters

"Someone manually deleted a resource in the console, now Terraform wants to recreate it" or "we need to split one giant state file into two" are **the** classic senior/lead scenario questions. You need muscle memory on the state subcommands, not just theory.

---

## 2. Concept: Anatomy of a State File

Run `terraform show -json | jq` on any state to explore. Key structure:

```json
{
  "version": 4,
  "terraform_version": "1.9.0",
  "serial": 14,
  "lineage": "a1b2c3d4-...",
  "resources": [
    {
      "mode": "managed",
      "type": "aws_vpc",
      "name": "this",
      "provider": "provider[\"registry.terraform.io/hashicorp/aws\"]",
      "instances": [
        {
          "schema_version": 1,
          "attributes": { "id": "vpc-0abc123...", "cidr_block": "10.0.0.0/16", "...": "..." }
        }
      ]
    }
  ]
}
```

- **`serial`**: increments on every state write — used to detect if two people are working from stale state
- **`lineage`**: a UUID identifying "this state's history" — if lineages mismatch, Terraform refuses to operate (protects against accidentally pointing two unrelated state files/histories at each other)
- **`instances`**: the actual attribute values Terraform believes are true right now

**Interview trap**: "What's the difference between `serial` and `lineage`?" → `lineage` never changes for a given state's lifetime (identity); `serial` increments every write (version counter within that identity).

---

## 3. Concept: Locking Internals (deeper than Day 1)

When you run any state-modifying command, Terraform:
1. Attempts to write a lock record (in DynamoDB: an item with `LockID = "<bucket>/<key>-md5"`, containing who/when/operation)
2. If a lock already exists → immediately fails with `Error acquiring the state lock` and shows you who holds it (`Info.Who`, `Info.Created`)
3. On completion (or on `Ctrl+C` handled gracefully), releases the lock

**Force-unlock (dangerous, know when it's actually safe):**
```bash
terraform force-unlock <LOCK_ID>
```
Only safe when you're **certain** no other process is actually running — e.g., a CI runner crashed mid-apply and the lock was never released. Never force-unlock just because a colleague's plan is "taking a while."

---

## 4. Concept: Drift Detection & Reconciliation

**Drift** = real infrastructure attributes no longer match state (someone changed something via console/CLI/another tool).

```bash
# Detect drift without changing anything
terraform plan -refresh-only

# Accept the drifted reality into state without changing real infra
terraform apply -refresh-only
```

Large enterprises typically run a **scheduled drift-detection job** (nightly, via CI cron) that runs `plan -detailed-exitcode` and alerts (Slack/Jira) if exit code `2` (changes detected) rather than silently auto-correcting — because auto-applying drift can be destructive if the drift was intentional (e.g., an emergency console fix during an incident).

`terraform plan -detailed-exitcode` exit codes:
- `0` = no changes
- `1` = error
- `2` = changes present (this is what your drift-detection pipeline checks for)

---

## 5. Hands-On Lab: State Surgery Commands

### `terraform state list` — inventory what's in state
```bash
terraform state list
# aws_vpc.this
# module.vpc.aws_subnet.private[0]
```

### `terraform import` — bring an existing (manually created) resource under Terraform management
```bash
# Syntax: terraform import <resource_address> <cloud_resource_id>
terraform import aws_s3_bucket.this tf-import-test-bucket-ssn

# You must ALSO write the matching HCL block yourself first — import only
# populates state, it does NOT generate HCL for you (pre-1.5).
# Terraform 1.5+ can generate config with `import` blocks + `terraform plan -generate-config-out=generated.tf`
```

```hcl
# Terraform 1.5+ declarative import (preferred modern approach)
resource "aws_s3_bucket" "this" {
    bucket = "tf-import-test-bucket-ssn"
  }

  import {
    to = aws_s3_bucket.this
    id = "tf-import-test-bucket-ssn"
  }
```
```bash
terraform plan -generate-config-out=generated_vpc.tf
# Review generated_vpc.tf, clean it up, then apply
```

### `terraform state mv` — rename/relocate a resource address WITHOUT destroying/recreating it
```bash
# Scenario: you refactored a bare resource into a module — the underlying
# cloud resource is identical, only its Terraform "address" changed.
terraform state mv aws_vpc.this module.vpc.aws_vpc.this
```
This is the #1 tool for **refactoring without downtime**. Without `state mv`, Terraform would see the old address disappear and the new one appear → plan a destroy + create, which for a VPC would be catastrophic.

### `terraform state rm` — remove a resource from state WITHOUT destroying it in the cloud
```bash
# Scenario: this resource is being "handed off" to another team's Terraform
# state, or managed manually going forward. You want Terraform to forget it,
# but NOT delete the real AWS resource.
terraform state rm aws_iam_role.legacy
```

### `terraform state show` — inspect one resource's full current attributes
```bash
terraform state show aws_vpc.this
```

---

## 6. Concept: Workspaces — What They're Actually For (and their limits)

```bash
terraform workspace new dev
terraform workspace new staging
terraform workspace select dev
terraform workspace list
```

Workspaces give you **one state file per workspace, same backend key + a suffix** (`env:/dev/...`). Reference the current one in HCL via `terraform.workspace`.

### 6a. Hands-on: standalone workspace-demo root module

The rest of this repo (`day-1-lab/`, `day-2-lab/`, `day-3-lab/environments/dev/storage/`) uses the **folder-per-environment** pattern — a separate root module + separate backend `key` per env (`dev/networking/terraform.tfstate`, `dev/storage/terraform.tfstate`, etc.). Workspaces are the *other* approach, so practicing them properly means a **single root module reused across workspaces**, not another `environments/{dev,test,prod}/` split. Create this as a sibling to `day-3-lab/environments/`:

```
day-3-lab/
└── workspace-demo/
    ├── backend.tf
    ├── versions.tf
    └── main.tf
```

`versions.tf` — reuse the same pin used everywhere else in this repo:
```hcl
terraform {
  required_version = ">= 1.7.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0, < 6.0"
    }
  }
}
```

`backend.tf` — note there is **no per-env `key` here**, unlike `day-3-lab/environments/dev/storage/backend.tf`. One key, and Terraform appends the workspace name automatically (`env:/<workspace>/...`):
```hcl
terraform {
  backend "s3" {
    bucket       = "myorg-handson-tfstate"
    key          = "workspace-demo/terraform.tfstate"
    region       = "ap-south-1"
    use_lockfile = true
    encrypt      = true
  }
}
```

`main.tf` — a cheap, safe resource that visibly encodes `terraform.workspace` into its name, so you can *see* the isolation working:
```hcl
resource "aws_s3_bucket" "demo" {
  bucket = "tf-workspace-demo-${terraform.workspace}-ssn"

  tags = {
    Workspace = terraform.workspace
    Purpose   = "workspace-practice"
  }
}

output "bucket_name" {
  value = aws_s3_bucket.demo.bucket
}

output "current_workspace" {
  value = terraform.workspace
}
```

**Practice sequence:**
```bash
cd day-3-lab/workspace-demo
terraform init

# default workspace always exists — confirm you start there
terraform workspace show          # -> default

terraform workspace new dev
terraform workspace new staging
terraform workspace list          # -> default, dev, staging (current marked with *)

terraform workspace select dev
terraform apply                   # creates tf-workspace-demo-dev-ssn

terraform workspace select staging
terraform apply                   # creates tf-workspace-demo-staging-ssn — a DIFFERENT bucket, DIFFERENT state file

terraform workspace select dev
terraform plan                    # -> no changes; dev's state only knows about its own bucket
```

**Confirm the state isolation directly in S3** (this is the part that makes it click — same bucket, different keys per workspace):
```bash
aws s3 ls s3://myorg-handson-tfstate/env:/dev/dev/workspace-demo/
aws s3 ls s3://myorg-handson-tfstate/env:/staging/dev/workspace-demo/
```
Both objects exist independently under the same base `key = "workspace-demo/terraform.tfstate"` — the `env:/<workspace>/` prefix is inserted automatically. Compare this to `dev/storage/terraform.tfstate` and `dev/networking/terraform.tfstate` from the folder-per-env labs, which are fully separate keys with no shared prefix at all.

**Cleanup (important — do this before moving on, real buckets get created):**
```bash
terraform workspace select dev
terraform destroy

terraform workspace select staging
terraform destroy

terraform workspace select default
terraform workspace delete dev
terraform workspace delete staging
```
Note `terraform workspace delete` refuses to delete a workspace that still has resources in its state — you must `destroy` first, which is a deliberate safety rail worth remembering for the interview question below.

**Interview trap — this is heavily tested**: *"Should you use workspaces for dev/staging/prod?"*
Honest senior answer: **Generally no, for a full environment split.** Workspaces are best for **short-lived, structurally-identical variations** (e.g., ephemeral PR preview environments, per-feature-branch sandboxes). For dev/staging/prod, most large enterprises prefer **separate root modules / separate backend state keys per environment** (as we set up on Day 1: `dev/vpc/terraform.tfstate` vs `prod/vpc/terraform.tfstate`), because:
- Environments often need genuinely different configuration, not just a variable swap (prod might have DR, extra subnets, different instance sizes)
- Workspaces share the same backend/provider config — harder to give prod stricter access controls (e.g., a completely different AWS account/IAM role) than a workspace can express
- Accidentally running `apply` in the wrong workspace (`terraform workspace select prod` typo) is a much easier mistake to make than accidentally pointing at the wrong root module directory

---

## 7. Hands-On Exercise (do today)

1. In yesterday's throwaway root module (with the S3 backend from Day 1), create a simple `aws_iam_role`. Apply it.
2. Manually rename the role's tag in the AWS Console (simulate drift). Run `terraform plan -refresh-only` and observe the drift Terraform reports.
3. Practice `terraform state mv`: wrap the same resource into a trivial local module and use `state mv` to relocate its address without destroy/recreate. Confirm with `plan` that it shows **no changes**.
4. Practice `terraform import`: manually create an S3 bucket via CLI (`aws s3 mb s3://your-test-bucket-xyz`), then write the matching `aws_s3_bucket` block and `terraform import` it in. Confirm `plan` shows no diff.
5. Try `terraform state rm` on that same bucket, confirm the bucket still exists in AWS afterward, then manually delete it via CLI to clean up.

---

## 8. Best Practices Checklist (Day 3)

- [ ] Never hand-edit the `.tfstate` JSON directly — always use `terraform state` subcommands
- [ ] Run scheduled drift detection (`plan -refresh-only` / `-detailed-exitcode`) rather than discovering drift during a real change
- [ ] Use `state mv` for every refactor that changes a resource's address — never let Terraform destroy/recreate stateful resources due to a rename
- [ ] Reserve `force-unlock` for confirmed-dead processes only, and always tell the team when you do it
- [ ] Prefer separate state files/root modules over workspaces for dev/staging/prod isolation
- [ ] Back up state (versioned S3) before any risky `state` surgery command

---

## 9. Interview Questions — Day 3

1. **Q: A resource was deleted manually from the AWS console. What does Terraform do on the next plan, and how do you handle it?**
   *Model answer:* Terraform's refresh detects the resource no longer exists; `plan` shows it as "to be created" (Terraform thinks it needs to recreate what state says should exist). Decide: recreate it (if the manual deletion was a mistake) or `terraform state rm` it if it's genuinely meant to be gone, then remove the HCL block too.

2. **Q: How do you safely rename a resource in your HCL (e.g., `aws_instance.web` → `aws_instance.app_server`) without Terraform destroying and recreating it?**
   *Model answer:* `terraform state mv aws_instance.web aws_instance.app_server`, then update the HCL to match. Verify with `plan` showing no changes before applying anything else.

3. **Q: What's the difference between `terraform state rm` and `terraform destroy -target`?**
   *Model answer:* `state rm` removes Terraform's *knowledge* of the resource but leaves the real cloud resource untouched. `destroy -target` actually deletes the real resource and removes it from state. Very different blast radius — confusing them is a classic costly mistake.

4. **Q: Would you use Terraform workspaces to manage dev/staging/prod? Why or why not?**
   *Model answer:* Generally not for full environment separation — prefer separate state files/root modules for stronger isolation, per-environment IAM boundaries, and to avoid the "wrong workspace selected" human-error risk. Workspaces suit short-lived, structurally-identical variants like PR preview environments.

5. **Q: Explain what happens if two engineers run `terraform apply` at the same moment against the same state.**
   *Model answer:* Whoever's process acquires the DynamoDB (or S3-native) lock first proceeds; the second gets an immediate "lock already held" error with who/when info, and must wait or investigate. Prevents concurrent writes corrupting the state's `serial`/attributes.

6. **Q: How do you migrate an existing, manually-created AWS resource into Terraform management?**
   *Model answer:* Write the matching HCL resource block (or use `import` blocks + `-generate-config-out` on 1.5+), run `terraform import <address> <id>`, then run `plan` and iterate on the HCL until the diff is empty — confirming state now accurately reflects reality.

7. **Q: What's `lineage` vs `serial` in a state file, and why does Terraform care?**
   *Model answer:* `lineage` is a UUID identifying the state's identity/history — protects against pointing unrelated states at each other. `serial` increments on every write — a version counter Terraform uses to detect stale/conflicting writes within the same lineage.

---

## 10. One-liners you can use verbatim

> *"When we refactor Terraform code — say moving a resource into a module — we always use `terraform state mv` first and verify a zero-diff plan before touching the HCL further, so a naming refactor never turns into an accidental destroy-and-recreate of production infrastructure."*

> *"We run drift detection as a nightly scheduled job using `plan -detailed-exitcode`, and alert the owning team rather than auto-applying — because sometimes drift is an intentional emergency fix, and blindly reverting it during an incident would make things worse."*

---

**Tomorrow (Day 4):** Credential management & security — IAM roles, OIDC federation for CI/CD, secrets handling, and sensitive variable practices.
